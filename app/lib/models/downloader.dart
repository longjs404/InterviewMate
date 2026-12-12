import 'dart:async';
import 'dart:io';

import 'catalog.dart';

class DownloadProgress {
  DownloadProgress(this.done, this.total, this.file, this.speed);

  final int done;
  final int total;
  final String file;

  /// 字节/秒
  final double speed;

  double get fraction => total > 0 ? (done / total).clamp(0, 1) : 0;

  String get text {
    String mb(num b) => (b / 1048576).toStringAsFixed(b > 100 * 1048576 ? 0 : 1);
    final sp = speed > 0 ? '，${mb(speed)} MB/s' : '';
    return total > 0 ? '${mb(done)} / ${mb(total)} MB（${(fraction * 100).toStringAsFixed(0)}%$sp）' : '${mb(done)} MB$sp';
  }
}

class DownloadCancelled implements Exception {
  @override
  String toString() => '已取消下载';
}

/// 一个正在下载的模型：后来的请求跟着等，进度一起显示。
class _Inflight {
  final listeners = <void Function(DownloadProgress)>[];
  final done = Completer<void>();
  DownloadProgress? last;
}

/// 下载模型文件：断点续传（.part），镜像失败自动换下一个地址。
///
/// 同一个模型同时只下一份：表达助手自动下载、“模型”页点下载、启动时补下载撞在一起时，
/// 后来的请求等先开始的那份下完（以前第二份会去删第一份正在写的 .part，Windows 上报“文件被占用”，
/// 手机上两份写进同一个文件，下出来是坏的）。
class ModelDownloader {
  ModelDownloader(this.store, {List<String>? mirrors}) : mirrors = mirrors ?? const ['https://hf-mirror.com', 'https://huggingface.co'];

  final ModelStore store;
  final List<String> mirrors;
  bool _cancelled = false;
  HttpClient? _client;
  Completer<void>? _cancelWait;

  static final Map<String, _Inflight> _inflight = {};

  static String _key(ModelStore store, ModelSpec m) {
    final d = File(store.dir(m)).absolute.path;
    return Platform.isWindows ? d.toLowerCase() : d;
  }

  /// 这个模型正在下载（不管是哪里发起的）。
  static bool busy(ModelStore store, ModelSpec m) => _inflight.containsKey(_key(store, m));

  /// 取消：自己在下就停下；跟着别处等的只是不等了，那边接着下。
  void cancel() {
    _cancelled = true;
    _client?.close(force: true);
    final w = _cancelWait;
    if (w != null && !w.isCompleted) w.complete();
  }

  Future<void> download(ModelSpec m, void Function(DownloadProgress) onProgress) async {
    _cancelled = false;
    final key = _key(store, m);
    final cur = _inflight[key];
    if (cur != null) {
      cur.listeners.add(onProgress);
      final last = cur.last;
      if (last != null) onProgress(last);
      final wait = _cancelWait = Completer<void>();
      try {
        await Future.any([cur.done.future, wait.future]);
      } finally {
        cur.listeners.remove(onProgress);
        _cancelWait = null;
      }
      if (_cancelled) throw DownloadCancelled();
      return;
    }
    final me = _Inflight()..listeners.add(onProgress);
    me.done.future.ignore();
    _inflight[key] = me;
    try {
      await _download(m, (p) {
        me.last = p;
        for (final l in [...me.listeners]) {
          l(p);
        }
      });
      me.done.complete();
    } catch (e, st) {
      me.done.completeError(e, st);
      rethrow;
    } finally {
      _inflight.remove(key);
    }
  }

  static List<String> mirrorList(String preferred) {
    final out = <String>[];
    for (final m in [preferred, 'https://hf-mirror.com', 'https://huggingface.co']) {
      final t = m.trim().replaceAll(RegExp(r'/+$'), '');
      if (t.isNotEmpty && !out.contains(t)) out.add(t);
    }
    return out;
  }

  Future<void> _download(ModelSpec m, void Function(DownloadProgress) onProgress) async {
    await Directory(store.dir(m)).create(recursive: true);
    // 以前下坏了的文件（不完整、错误网页）先删掉
    store.removeBad(m);
    final estTotal = m.files.fold<int>(0, (a, f) => a + (store.expectedBytes(m, f) > 0 ? store.expectedBytes(m, f) : (f.mb * 1e6).round()));
    var doneBefore = 0;
    for (final f in m.files) {
      final dest = File(store.file(m, f.name));
      if (await dest.exists() && store.fileProblem(m, f).isEmpty) {
        doneBefore += await dest.length();
        continue;
      }
      Object? lastError;
      var ok = false;
      // 每个地址最多试两轮：网络中断时第二轮接着 .part 续传
      for (var round = 0; round < 2 && !ok; round++) {
        for (final base in mirrors) {
          if (_cancelled) throw DownloadCancelled();
          final url = Uri.parse('$base/${m.repo}/resolve/main/${f.name}');
          try {
            await _fetch(url, dest, m, f, (got) => onProgress(DownloadProgress(doneBefore + got, estTotal, f.name, _speed(got))));
            ok = true;
            break;
          } on DownloadCancelled {
            rethrow;
          } catch (e) {
            lastError = e;
          }
        }
        if (!ok && round == 0) await Future<void>.delayed(const Duration(seconds: 2));
      }
      if (!ok) throw Exception('下载 ${f.name} 失败：$lastError');
      doneBefore += await dest.length();
    }
    onProgress(DownloadProgress(doneBefore, doneBefore, '', 0));
  }

  final _sw = Stopwatch();
  int _swBytes = 0;
  double _lastSpeed = 0;

  double _speed(int got) {
    if (!_sw.isRunning) {
      _sw.start();
      _swBytes = got;
    }
    final ms = _sw.elapsedMilliseconds;
    if (ms > 1500) {
      _lastSpeed = (got - _swBytes) / (ms / 1000);
      _swBytes = got;
      _sw.reset();
    }
    return _lastSpeed;
  }

  Future<void> _fetch(Uri url, File dest, ModelSpec m, ModelFile f, void Function(int got) progress) async {
    final part = File('${dest.path}.part');
    var have = await part.exists() ? await part.length() : 0;
    final expected = store.expectedBytes(m, f);
    if (expected > 0 && have > expected) {
      await part.delete();
      have = 0;
    }
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 20)
      ..findProxy = HttpClient.findProxyFromEnvironment
      ..userAgent = 'InterviewMate/2.0';
    _client = client;
    try {
      final req = await client.getUrl(url);
      if (have > 0) req.headers.set(HttpHeaders.rangeHeader, 'bytes=$have-');
      final resp = await req.close();
      if (resp.statusCode == 416) {
        // 服务器说已经下完了：长度对得上才算数，否则重新下载
        await resp.drain<void>();
        if (expected > 0 && have == expected) {
          await _finish(part, dest, m, f, have);
          return;
        }
        if (await part.exists()) await part.delete();
        throw HttpException('续传位置不对，已清除重新下载', uri: url);
      }
      if (resp.statusCode != 200 && resp.statusCode != 206) {
        await resp.drain<void>().catchError((_) {});
        throw HttpException('HTTP ${resp.statusCode}', uri: url);
      }
      final type = resp.headers.contentType?.mimeType ?? '';
      if (type == 'text/html' || type == 'application/json') {
        // 镜像站限流、要求登录或出错时会返回网页
        await resp.drain<void>().catchError((_) {});
        throw HttpException('服务器返回的是网页（$type），不是模型文件', uri: url);
      }
      if (resp.statusCode == 206) {
        final range = resp.headers.value(HttpHeaders.contentRangeHeader) ?? '';
        final start = int.tryParse(RegExp(r'bytes\s+(\d+)-').firstMatch(range)?.group(1) ?? '');
        if (start != null && start != have) {
          await resp.drain<void>().catchError((_) {});
          if (await part.exists()) await part.delete();
          throw HttpException('续传位置不对（$start ≠ $have），已清除重新下载', uri: url);
        }
      }
      if (resp.statusCode == 200) have = 0; // 服务器不支持续传：从头下载
      final total = resp.contentLength >= 0 ? have + resp.contentLength : -1;
      if (expected > 0 && total > 0 && total != expected) {
        await resp.drain<void>().catchError((_) {});
        throw HttpException('文件大小和预期不同（$total ≠ $expected）', uri: url);
      }
      final sink = part.openWrite(mode: have > 0 ? FileMode.append : FileMode.write);
      var got = have;
      var lastReport = DateTime.now();
      try {
        await for (final chunk in resp.timeout(const Duration(seconds: 60))) {
          if (_cancelled) throw DownloadCancelled();
          sink.add(chunk);
          got += chunk.length;
          final now = DateTime.now();
          if (now.difference(lastReport).inMilliseconds > 200) {
            lastReport = now;
            progress(got);
          }
        }
      } finally {
        await sink.flush();
        await sink.close();
      }
      if (total > 0 && got < total) throw HttpException('下载不完整（$got / $total）', uri: url);
      progress(got);
      await _finish(part, dest, m, f, total > 0 ? total : 0);
    } finally {
      client.close(force: true);
      _client = null;
    }
  }

  /// 下完后检查（长度、文件头、是不是网页），没问题才改成正式文件名。
  Future<void> _finish(File part, File dest, ModelSpec m, ModelFile f, int total) async {
    final len = await part.length();
    final expected = total > 0 ? total : store.expectedBytes(m, f);
    final problem = checkModelFile(part.path, len, expected, f.mb, name: f.name);
    if (problem.isNotEmpty) {
      await part.delete();
      throw Exception(problem);
    }
    if (total > 0) store.recordSize(m, f.name, total);
    if (await dest.exists()) await dest.delete();
    await part.rename(dest.path);
  }
}
