import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../audio/vad.dart';
import '../audio/wav.dart';
import '../core/util.dart';
import 'asr.dart';

/// 阿里云百炼实时语音识别（Paraformer / Fun-ASR 实时版，WebSocket 双工协议）。每一路音频一个连接。
class DashScopeEngine extends AsrEngine {
  DashScopeEngine({
    required this.apiKey,
    required this.model,
    this.url = 'wss://dashscope.aliyuncs.com/api-ws/v1/inference',
    this.languageHints = const ['en'],
    this.vocabularyId = '',
    this.maxSentenceSilenceMs = 800,
  });

  final String apiKey;
  final String model;
  final String url;
  final List<String> languageHints;
  final String vocabularyId;
  final int maxSentenceSilenceMs;
  final Map<String, _DsConn> _conns = {};
  AsrSink? _sink;

  @override
  String get name => '阿里云 $model';

  @override
  String get device => '云端';

  @override
  Future<void> prepare(void Function(String) status) async {
    if (apiKey.trim().isEmpty) throw Exception('阿里云百炼识别未填写 API Key，请在 设置 → 语音识别 里填写');
  }

  @override
  Future<void> start(List<String> channels, AsrSink sink) async {
    _sink = sink;
    for (final ch in channels) {
      final c = _DsConn(this, ch, sink);
      _conns[ch] = c;
      unawaited(c.open());
    }
  }

  @override
  void feed(String ch, Float32List samples) => _conns[ch]?.feed(samples);

  @override
  Future<void> stop() async {
    await Future.wait(_conns.values.map((c) => c.finish()));
    _conns.clear();
    _sink = null;
  }

  @override
  Future<void> dispose() async {
    for (final c in _conns.values) {
      c.close();
    }
    _conns.clear();
  }

  Map<String, dynamic> runTask(String taskId) => {
    'header': {'action': 'run-task', 'task_id': taskId, 'streaming': 'duplex'},
    'payload': {
      'task_group': 'audio',
      'task': 'asr',
      'function': 'recognition',
      'model': model,
      'parameters': {
        'format': 'pcm',
        'sample_rate': sampleRate,
        if (languageHints.isNotEmpty) 'language_hints': languageHints,
        if (vocabularyId.isNotEmpty) 'vocabulary_id': vocabularyId,
        'max_sentence_silence': maxSentenceSilenceMs,
        'heartbeat': true,
      },
      'input': <String, dynamic>{},
    },
  };

  AsrSink? get sink => _sink;
}

class _DsConn {
  _DsConn(this.engine, this.ch, this.sink);

  final DashScopeEngine engine;
  final String ch;
  final AsrSink sink;
  WebSocket? _ws;
  final String _taskId = randomHex(32);
  bool _started = false;
  bool _closed = false;
  final List<Uint8List> _pending = [];
  final BytesBuilder _buf = BytesBuilder();
  Completer<void>? _finished;
  int _retries = 0;

  Future<void> open() async {
    try {
      final ws = await WebSocket.connect(engine.url, headers: {'Authorization': 'bearer ${engine.apiKey}'})
          .timeout(const Duration(seconds: 10));
      _ws = ws;
      ws.listen(_onData, onDone: _onDone, onError: (e) => sink.asrError(ch, '阿里云识别连接出错：$e'));
      ws.add(jsonEncode(engine.runTask(_taskId)));
    } catch (e) {
      sink.asrError(ch, '阿里云识别连不上：$e');
      _retry();
    }
  }

  void _retry() {
    if (_closed || _retries >= 5) return;
    _retries++;
    Future<void>.delayed(Duration(seconds: 2 * _retries), () {
      if (_closed) return;
      _started = false;
      open();
    });
  }

  void _onData(dynamic data) {
    if (data is! String) return;
    final m = asMap(jsonDecode(data));
    final header = asMap(m['header']);
    switch (asStr(header['event'])) {
      case 'task-started':
        _started = true;
        _retries = 0;
        for (final p in _pending) {
          _ws?.add(p);
        }
        _pending.clear();
      case 'result-generated':
        final s = asMap(asMap(asMap(m['payload'])['output'])['sentence']);
        if (asBool(s['heartbeat'])) return;
        final text = asStr(s['text']).trim();
        if (asBool(s['sentence_end'])) {
          final t0 = asDouble(s['begin_time']) / 1000, t1 = asDouble(s['end_time'], asDouble(s['begin_time'])) / 1000;
          sink.asrFinal(ch, text, t0, t1);
        } else {
          sink.asrPartial(ch, text);
        }
      case 'task-finished':
        _finished?.complete();
        close();
      case 'task-failed':
        sink.asrError(ch, '阿里云识别失败：${asStr(header['error_code'])} ${asStr(header['error_message'])}');
        _finished?.complete();
        _ws?.close();
        _ws = null;
        if (!_closed && _finished == null) _retry();
    }
  }

  void _onDone() {
    if (!_closed && _finished == null) {
      _ws = null;
      _retry();
    }
    _finished?.complete();
  }

  void feed(Float32List x) {
    _buf.add(floatToPcm16(x));
    // 每 100 毫秒（3200 字节）发一包
    if (_buf.length < 3200) return;
    final bytes = _buf.takeBytes();
    if (_started && _ws != null) {
      _ws!.add(bytes);
    } else {
      _pending.add(bytes);
      if (_pending.length > 100) _pending.removeAt(0);
    }
  }

  Future<void> finish() async {
    if (_ws == null || !_started) {
      close();
      return;
    }
    final c = Completer<void>();
    _finished = c;
    if (_buf.length > 0) _ws!.add(_buf.takeBytes());
    _ws!.add(jsonEncode({
      'header': {'action': 'finish-task', 'task_id': _taskId, 'streaming': 'duplex'},
      'payload': {'input': <String, dynamic>{}},
    }));
    try {
      await c.future.timeout(const Duration(seconds: 8));
    } catch (_) {}
    close();
  }

  void close() {
    _closed = true;
    _ws?.close();
    _ws = null;
  }
}

/// OpenAI 兼容的语音转写接口（硅基流动 SenseVoice、OpenAI、Groq Whisper 等）：本地 VAD 分句，每句上传一次。
/// 说话超过 4 秒时每隔 3 秒上传一次当前内容作为临时结果。
class OpenAiAsrEngine extends AsrEngine {
  OpenAiAsrEngine({
    required this.baseUrl,
    required this.apiKey,
    required this.model,
    this.language = 'en',
    this.prompt = '',
    this.silenceEnd = 0.6,
    this.maxSegment = 12,
    this.partials = true,
    http.Client Function()? clientFactory,
  }) : _clientFactory = clientFactory ?? http.Client.new;

  final String baseUrl;
  final String apiKey;
  final String model;
  final String language;
  final String prompt;
  final double silenceEnd;
  final double maxSegment;
  final bool partials;
  final http.Client Function() _clientFactory;
  final Map<String, EnergySegmenter> _seg = {};
  final Map<String, _ChState> _state = {};
  AsrSink? _sink;
  final List<Future<void>> _inflight = [];

  @override
  String get name => '云端转写 $model';

  @override
  String get device => '云端';

  @override
  Future<void> prepare(void Function(String) status) async {
    if (apiKey.trim().isEmpty) throw Exception('语音转写接口未填写 API Key，请在 设置 → 语音识别 里填写');
  }

  @override
  Future<void> start(List<String> channels, AsrSink sink) async {
    _sink = sink;
    for (final ch in channels) {
      final st = _ChState(ch);
      _state[ch] = st;
      _seg[ch] = EnergySegmenter(_Listener(this, st), silenceEnd: silenceEnd, maxSegment: maxSegment, emitUpdates: partials);
    }
  }

  @override
  void feed(String ch, Float32List samples) => _seg[ch]?.process(samples);

  @override
  Future<void> stop() async {
    for (final s in _seg.values) {
      s.flush();
    }
    await Future.wait(List.of(_inflight)).timeout(const Duration(seconds: 15), onTimeout: () => []);
    _seg.clear();
    _state.clear();
    _sink = null;
  }

  @override
  Future<void> dispose() async {}

  Future<String> transcribe(Float32List audio) async {
    final base = baseUrl.trim().replaceAll(RegExp(r'/+$'), '');
    final req = http.MultipartRequest('POST', Uri.parse('$base/audio/transcriptions'))
      ..headers['Authorization'] = 'Bearer $apiKey'
      ..fields['model'] = model
      ..fields['response_format'] = 'json'
      ..files.add(http.MultipartFile.fromBytes('file', wavBytes(audio), filename: 'speech.wav'));
    if (language.isNotEmpty && language != 'auto') req.fields['language'] = language;
    if (prompt.isNotEmpty) req.fields['prompt'] = prompt;
    final client = _clientFactory();
    try {
      final resp = await client.send(req).timeout(const Duration(seconds: 30));
      final body = await resp.stream.bytesToString();
      if (resp.statusCode != 200) {
        throw Exception('HTTP ${resp.statusCode}：${body.length > 200 ? body.substring(0, 200) : body}');
      }
      final m = asMap(jsonDecode(body));
      return asStr(m['text']).replaceAll(RegExp(r'<\|[^|]*\|>'), '').trim();
    } finally {
      client.close();
    }
  }

  void _onUpdate(_ChState st, Float32List audio, double t0) {
    final secs = audio.length / sampleRate;
    if (secs < 4 || st.busy || secs - st.lastPartialAt < 3) return;
    st.lastPartialAt = secs;
    st.busy = true;
    final seq = st.seq;
    final f = transcribe(audio).then((text) {
      if (seq == st.seq && text.isNotEmpty) _sink?.asrPartial(st.ch, text);
    }).catchError((_) {}).whenComplete(() => st.busy = false);
    _track(f);
  }

  void _onEnd(_ChState st, Float32List audio, double t0, double t1) {
    st.seq++;
    st.lastPartialAt = 0;
    final f = transcribe(audio).then((text) => _sink?.asrFinal(st.ch, text, t0, t1)).catchError((Object e) {
      _sink?.asrError(st.ch, '云端转写失败：$e');
      _sink?.asrFinal(st.ch, '', t0, t1);
    });
    _track(f);
  }

  void _track(Future<void> f) {
    _inflight.add(f);
    f.whenComplete(() => _inflight.remove(f));
  }
}

class _ChState {
  _ChState(this.ch);

  final String ch;
  int seq = 0;
  bool busy = false;
  double lastPartialAt = 0;
}

class _Listener extends SegmentListener {
  _Listener(this.engine, this.st);

  final OpenAiAsrEngine engine;
  final _ChState st;

  @override
  void onActivity(bool active) {}

  @override
  void onSegmentUpdate(Float32List audio, double t0) => engine._onUpdate(st, audio, t0);

  @override
  void onSegmentEnd(Float32List audio, double t0, double t1) => engine._onEnd(st, audio, t0, t1);
}
