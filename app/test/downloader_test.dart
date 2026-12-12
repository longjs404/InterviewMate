// 同一个模型同时只下一份：表达助手自动下载和“模型”页点下载撞在一起时，后来的跟着等，文件完好，只请求一次。
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:interviewmate/core/settings.dart';
import 'package:interviewmate/app/model_jobs.dart';
import 'package:interviewmate/models/catalog.dart';
import 'package:interviewmate/models/downloader.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory tmp;
  late HttpServer server;
  late String base;
  var requests = 0;
  // 2 MB 的“GGUF”：文件头 GGUF，慢慢发（每 20 毫秒 64 KB）
  final body = Uint8List(2 * 1024 * 1024);
  body.setAll(0, 'GGUF'.codeUnits);
  for (var i = 4; i < body.length; i++) {
    body[i] = i % 251;
  }

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('im_dl_');
    requests = 0;
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    base = 'http://127.0.0.1:${server.port}';
    server.listen((req) async {
      requests++;
      final res = req.response;
      res.headers.contentType = ContentType.binary;
      res.contentLength = body.length;
      for (var i = 0; i < body.length; i += 65536) {
        res.add(body.sublist(i, i + 65536 > body.length ? body.length : i + 65536));
        await res.flush();
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      await res.close();
    });
  });

  tearDown(() async {
    await server.close(force: true);
    tmp.deleteSync(recursive: true);
  });

  const spec = ModelSpec(id: 'tiny-llm', kind: 'llm', label: 'tiny', repo: 'x/tiny', files: [ModelFile('tiny.gguf', 2.097152, bytes: 2097152)], note: '');

  test('两处同时下载同一个模型：只下一份，两边都等到下完，文件完好', () async {
    final store = ModelStore(tmp.path);
    final a = ModelDownloader(store, mirrors: [base]);
    final b = ModelDownloader(store, mirrors: [base]);
    final progA = <double>[], progB = <double>[];
    final fa = a.download(spec, (x) => progA.add(x.fraction));
    await Future<void>.delayed(const Duration(milliseconds: 150));
    expect(ModelDownloader.busy(store, spec), isTrue);
    final fb = b.download(spec, (x) => progB.add(x.fraction));
    await Future.wait([fa, fb]);
    expect(requests, 1);
    expect(store.installed(spec), isTrue, reason: store.problems(spec).join('；'));
    expect(File(store.file(spec, 'tiny.gguf')).readAsBytesSync(), body);
    expect(File('${store.file(spec, 'tiny.gguf')}.part').existsSync(), isFalse);
    expect(progB, isNotEmpty, reason: '跟着等的一方也能看到进度');
    expect(progB.last, 1.0);
    expect(ModelDownloader.busy(store, spec), isFalse);
  });

  test('跟着等的一方取消：只是不等了，那边接着下完', () async {
    final store = ModelStore(tmp.path);
    final a = ModelDownloader(store, mirrors: [base]);
    final b = ModelDownloader(store, mirrors: [base]);
    final fa = a.download(spec, (_) {});
    await Future<void>.delayed(const Duration(milliseconds: 100));
    final fb = b.download(spec, (_) {});
    await Future<void>.delayed(const Duration(milliseconds: 100));
    b.cancel();
    await expectLater(fb, throwsA(isA<DownloadCancelled>()));
    await fa;
    expect(store.installed(spec), isTrue);
    expect(requests, 1);
  });

  test('“模型”页重复点下载：等同一个任务', () async {
    final s = Settings.memory()..set('models.mirror', base);
    final jobs = ModelJobs(s, () => tmp.path);
    final f1 = jobs.download(spec);
    final f2 = jobs.download(spec);
    expect(jobs.running(spec.id), isTrue);
    await Future.wait([f1, f2]);
    expect(jobs.installed(spec), isTrue);
    expect(jobs.jobs[spec.id]!.done, isTrue);
    expect(requests, 1);
    expect(p.basename(jobs.store.dir(spec)), 'tiny-llm');
  });
}
