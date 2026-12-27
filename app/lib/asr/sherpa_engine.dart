import 'dart:async';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'dart:io';

import 'package:sherpa_onnx/sherpa_onnx.dart' as so;

import '../core/util.dart';
import '../win/native_log.dart';
import 'asr.dart';

/// 本地识别（sherpa-onnx）：在单独的 isolate 里跑 Silero VAD 分句 + 离线模型识别。
/// 说话过程中每隔 partialInterval 秒把这句话从头重新识别一次作为临时结果，句子结束时出最终结果。
/// 两路音频共用一个模型；对方的声音优先，处理不过来时跳过过时的临时结果。
class SherpaConfig {
  SherpaConfig({
    required this.type,
    required this.files,
    required this.vadModel,
    this.threads = 4,
    this.partialInterval = 0.6,
    this.silenceEnd = 0.6,
    this.maxSegment = 15,
    this.minSpeech = 0.25,
    this.vadThreshold = 0.5,
    this.language = 'auto',
    this.libPath,
    this.nativeLog,
  });

  /// transducer | sensevoice
  final String type;

  /// encoder / decoder / joiner / tokens 或 model / tokens 的完整路径。
  final Map<String, String> files;
  final String vadModel;
  final int threads;
  final double partialInterval;
  final double silenceEnd;
  final double maxSegment;
  final double minSpeech;
  final double vadThreshold;
  final String language;

  /// sherpa-onnx 动态库目录（测试时用；应用里留空自动找）。
  final String? libPath;

  /// Windows 上原生组件的 stderr 接到的文件（出错时从里面取原因）。
  final String? nativeLog;

  Map<String, dynamic> toMap() => {
    'type': type,
    'files': files,
    'vad': vadModel,
    'threads': threads,
    'partial': partialInterval,
    'silence': silenceEnd,
    'maxseg': maxSegment,
    'minspeech': minSpeech,
    'vadth': vadThreshold,
    'lang': language,
    'lib': libPath,
    'nlog': nativeLog,
  };

  String get key => toMap().toString();
}

class SherpaEngine extends AsrEngine {
  SherpaEngine(this.config, {this.label = '本地识别'});

  final SherpaConfig config;
  final String label;
  Isolate? _isolate;
  SendPort? _send;
  ReceivePort? _recv;
  AsrSink? _sink;
  Completer<void>? _ready;
  Completer<void>? _flushed;

  @override
  String get name => label;

  @override
  String get device => 'cpu';

  bool get loaded => _send != null;

  @override
  Future<void> prepare(void Function(String) status) async {
    if (_send != null) return;
    status('正在加载本地识别模型（$label）…');
    final recv = ReceivePort();
    _recv = recv;
    final ready = Completer<void>();
    _ready = ready;
    recv.listen(_onMessage);
    _isolate = await Isolate.spawn(_workerMain, [recv.sendPort, config.toMap()], debugName: 'sherpa-asr');
    try {
      await ready.future.timeout(const Duration(minutes: 3));
    } catch (e) {
      await dispose();
      rethrow;
    }
    status('本地识别模型已就绪（$label）');
  }

  void _onMessage(dynamic msg) {
    if (msg is SendPort) {
      _send = msg;
      return;
    }
    if (msg is! Map) return;
    final type = msg['type'];
    switch (type) {
      case 'ready':
        _ready?.complete();
      case 'fatal':
        final e = AsrLoadError(
          '${msg['stage'] ?? 'recognizer'}',
          '${msg['msg']}',
          native: '${msg['native'] ?? ''}',
          files: [for (final f in (msg['files'] as List? ?? const [])) '$f'],
        );
        if (_ready != null && !_ready!.isCompleted) {
          _ready!.completeError(e);
        } else {
          _sink?.asrError('', '本地识别出错：${msg['msg']}');
        }
      case 'partial':
        _sink?.asrPartial(msg['ch'] as String, msg['text'] as String);
      case 'final':
        _sink?.asrFinal(msg['ch'] as String, msg['text'] as String, (msg['t0'] as num).toDouble(), (msg['t1'] as num).toDouble());
      case 'error':
        _sink?.asrError(msg['ch'] as String? ?? '', msg['msg'] as String);
      case 'flushed':
        _flushed?.complete();
    }
  }

  @override
  Future<void> start(List<String> channels, AsrSink sink) async {
    _sink = sink;
    _send?.send({'cmd': 'start', 'channels': channels});
  }

  @override
  void feed(String ch, Float32List samples) {
    final s = _send;
    if (s == null || samples.isEmpty) return;
    s.send({
      'cmd': 'audio',
      'ch': ch,
      'data': TransferableTypedData.fromList([samples]),
      'sent': DateTime.now().millisecondsSinceEpoch,
    });
  }

  @override
  Future<void> stop() async {
    final s = _send;
    if (s == null) return;
    final c = Completer<void>();
    _flushed = c;
    s.send({'cmd': 'flush'});
    try {
      await c.future.timeout(const Duration(seconds: 20));
    } catch (_) {}
    _sink = null;
  }

  @override
  Future<void> dispose() async {
    _send?.send({'cmd': 'exit'});
    await Future<void>.delayed(const Duration(milliseconds: 50));
    _isolate?.kill(priority: Isolate.beforeNextEvent);
    _isolate = null;
    _send = null;
    _recv?.close();
    _recv = null;
  }
}

// ======================================================================== worker isolate

class _Chunk {
  _Chunk(this.start, this.data);

  final int start;
  final Float32List data;
}

class _Channel {
  _Channel(this.vad);

  final so.VoiceActivityDetector vad;

  // Silero processes one 32 ms window at a time. Input callbacks have
  // variable lengths, so carry the remainder across callbacks.
  static const window = 512;
  final _frame = Float32List(window);
  int _used = 0;
  int lastFinalEnd = 0;

  void accept(Float32List samples) {
    var offset = 0;
    while (offset < samples.length) {
      final count = min(window - _used, samples.length - offset);
      _frame.setRange(_used, _used + count, samples, offset);
      _used += count;
      offset += count;
      if (_used == window) {
        vad.acceptWaveform(_frame);
        _used = 0;
      }
    }
  }

  void flush() {
    if (_used > 0) {
      _frame.fillRange(_used, window, 0.0);
      vad.acceptWaveform(_frame);
      _used = 0;
    }
    vad.flush();
  }
  final List<_Chunk> chunks = [];
  int total = 0;
  bool inSpeech = false;
  int speechStart = 0;
  int lastPartialMs = 0;
  String lastText = '';

  void add(Float32List x) {
    chunks.add(_Chunk(total, x));
    total += x.length;
    // 只保留最近 40 秒
    while (chunks.isNotEmpty && chunks.first.start + chunks.first.data.length < total - 40 * 16000) {
      chunks.removeAt(0);
    }
  }

  Float32List slice(int from, int to) {
    from = max(from, chunks.isEmpty ? to : chunks.first.start);
    final out = Float32List(max(0, to - from));
    for (final c in chunks) {
      final a = max(from, c.start), b = min(to, c.start + c.data.length);
      if (b <= a) continue;
      out.setRange(a - from, b - from, c.data, a - c.start);
    }
    return out;
  }
}

Future<void> _workerMain(List<dynamic> args) async {
  final main = args[0] as SendPort;
  final cfg = Map<String, dynamic>.from(args[1] as Map);
  final port = ReceivePort();
  main.send(port.sendPort);

  so.OfflineRecognizer? recognizer;
  final channels = <String, _Channel>{};
  final nlog = cfg['nlog'] as String?;
  final files = Map<String, String>.from(cfg['files'] as Map);
  var stage = 'library';
  final mark = NativeLog.mark(nlog);
  try {
    final lib = cfg['lib'] as String?;
    so.initBindings(lib);
    stage = 'recognizer';
    final threads = cfg['threads'] as int;
    final so.OfflineModelConfig model;
    if (cfg['type'] == 'sensevoice') {
      final lang = cfg['lang'] as String;
      model = so.OfflineModelConfig(
        senseVoice: so.OfflineSenseVoiceModelConfig(
          model: files['model']!,
          language: const ['zh', 'en', 'ja', 'ko', 'yue'].contains(lang) ? lang : 'auto',
          useInverseTextNormalization: true,
        ),
        tokens: files['tokens']!,
        numThreads: threads,
        debug: false,
      );
    } else {
      model = so.OfflineModelConfig(
        transducer: so.OfflineTransducerModelConfig(encoder: files['encoder']!, decoder: files['decoder']!, joiner: files['joiner']!),
        tokens: files['tokens']!,
        numThreads: threads,
        debug: false,
      );
    }
    recognizer = so.OfflineRecognizer(so.OfflineRecognizerConfig(model: model));
    // 预热，第一次识别不再卡顿
    stage = 'decode';
    _decode(recognizer, Float32List(16000));
    main.send({'type': 'ready'});
  } catch (e) {
    await Future<void>.delayed(const Duration(milliseconds: 100));
    main.send({
      'type': 'fatal',
      'stage': stage,
      'msg': switch (stage) {
        'library' => '识别运行库加载失败：${errText(e)}',
        'decode' => '识别模型试运行失败：${errText(e)}',
        _ => '识别模型加载失败',
      },
      'native': NativeLog.since(nlog, mark),
      'files': _fileReport({...files, 'vad': cfg['vad'] as String}),
    });
    port.close();
    return;
  }

  final rec = recognizer;
  final partialMs = ((cfg['partial'] as num) * 1000).round();
  final minSpeech = (cfg['minspeech'] as num).toDouble();

  so.VoiceActivityDetector newVad() => so.VoiceActivityDetector(
    config: so.VadModelConfig(
      sileroVad: so.SileroVadModelConfig(
        model: cfg['vad'] as String,
        threshold: (cfg['vadth'] as num).toDouble(),
        minSilenceDuration: (cfg['silence'] as num).toDouble(),
        minSpeechDuration: minSpeech,
        maxSpeechDuration: (cfg['maxseg'] as num).toDouble(),
        windowSize: _Channel.window,
      ),
      numThreads: 1,
      debug: false,
    ),
    bufferSizeInSeconds: 60,
  );

  void finals(String ch, _Channel c) {
    while (!c.vad.isEmpty()) {
      final seg = c.vad.front();
      c.vad.pop();
      final t0 = seg.start / 16000, t1 = (seg.start + seg.samples.length) / 16000;
      String text;
      try {
        // Recover quiet onsets without decoding any previous utterance twice.
        // Keep the timestamps tied to the detector, not the extra context.
        if (cfg['type'] == 'sensevoice') {
          const pre = 4 * _Channel.window; // 128 ms at 16 kHz
          final lead = c.slice(max(c.lastFinalEnd, seg.start - pre), seg.start);
          final samples = Float32List(pre + seg.samples.length)
            ..setRange(pre - lead.length, pre, lead)
            ..setRange(pre, pre + seg.samples.length, seg.samples);
          text = _decode(rec, samples);
        } else {
          text = _decode(rec, seg.samples);
        }
      } catch (e) {
        main.send({'type': 'error', 'ch': ch, 'msg': '$e'});
        text = '';
      }
      c.speechStart = seg.start + seg.samples.length;
      c.lastFinalEnd = c.speechStart;
      c.lastText = '';
      c.inSpeech = false;
      main.send({'type': 'final', 'ch': ch, 'text': text, 't0': t0, 't1': t1});
    }
  }

  await for (final msg in port) {
    if (msg is! Map) continue;
    final cmd = msg['cmd'];
    if (cmd == 'start') {
      for (final c in channels.values) {
        c.vad.free();
      }
      channels.clear();
      try {
        for (final ch in (msg['channels'] as List).cast<String>()) {
          channels[ch] = _Channel(newVad());
        }
      } catch (e) {
        main.send({'type': 'error', 'ch': '', 'msg': '说话检测模型（silero_vad.onnx）加载失败：${errText(e)}。请重新安装或在模型页检查。'});
      }
    } else if (cmd == 'audio') {
      final ch = msg['ch'] as String;
      final c = channels[ch];
      if (c == null) continue;
      final x = (msg['data'] as TransferableTypedData).materialize().asFloat32List();
      c.accept(x);
      c.add(x);
      finals(ch, c);
      if (c.vad.isDetected()) {
        if (!c.inSpeech) {
          c.inSpeech = true;
          c.speechStart = max(c.speechStart, c.total - x.length - ((minSpeech + 0.1) * 16000).round());
          c.lastPartialMs = 0;
          c.lastText = '';
        }
        final now = DateTime.now().millisecondsSinceEpoch;
        final stale = now - (msg['sent'] as int) > 800;
        // “我”这一路的临时结果频率减半，把算力留给对方
        final interval = ch == 'me' ? partialMs * 2 : partialMs;
        if (!stale && now - c.lastPartialMs >= interval && c.total - c.speechStart >= 8000) {
          c.lastPartialMs = now;
          try {
            final text = _decode(rec, c.slice(c.speechStart, c.total));
            if (text.isNotEmpty && text != c.lastText) {
              c.lastText = text;
              main.send({'type': 'partial', 'ch': ch, 'text': text});
            }
          } catch (e) {
            main.send({'type': 'error', 'ch': ch, 'msg': '$e'});
          }
        }
      } else if (c.inSpeech) {
        c.inSpeech = false;
      }
    } else if (cmd == 'flush') {
      for (final e in channels.entries) {
        e.value.flush();
        finals(e.key, e.value);
      }
      main.send({'type': 'flushed'});
    } else if (cmd == 'exit') {
      for (final c in channels.values) {
        c.vad.free();
      }
      channels.clear();
      rec.free();
      port.close();
      break;
    }
  }
}

/// 每个文件：路径、在不在、多大（出错时给用户和日志看）。
List<String> _fileReport(Map<String, String> files) => [
  for (final e in files.entries)
    () {
      final f = File(e.value);
      final ok = f.existsSync();
      return '${e.key}: ${e.value}（${ok ? '${f.lengthSync()} 字节' : '不存在'}）';
    }(),
];

String _decode(so.OfflineRecognizer rec, Float32List samples) {
  if (samples.length < 1600) return '';
  final s = rec.createStream();
  try {
    s.acceptWaveform(samples: samples, sampleRate: 16000);
    rec.decode(s);
    return cleanAsrText(rec.getResult(s).text);
  } finally {
    s.free();
  }
}

/// 去掉识别结果里多余的空白和模型特殊标记；SenseVoice 的英文结果是全大写或全小写，改成正常大小写。
String cleanAsrText(String t) {
  var s = t.replaceAll(RegExp(r'<\|[^|]*\|>'), '').replaceAll(RegExp(r'\s+'), ' ').trim();
  final hasLower = RegExp('[a-z]').hasMatch(s), hasUpper = RegExp('[A-Z]').hasMatch(s);
  if (hasUpper && !hasLower && RegExp('[A-Z]{2}').hasMatch(s)) {
    s = s.toLowerCase();
  } else if (hasUpper || !hasLower) {
    return s;
  }
  // 句首字母大写，单独的 i 改成 I
  s = s.replaceAllMapped(RegExp(r'(^|[.!?。！？]\s*)([a-z])'), (m) => '${m[1]}${m[2]!.toUpperCase()}');
  return s.replaceAllMapped(RegExp(r"(^|[^A-Za-z'])i(?=$|[^A-Za-z])"), (m) => '${m[1]}I');
}
