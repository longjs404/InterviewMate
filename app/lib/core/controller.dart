import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../asr/asr.dart';
import '../asr/cloud_engines.dart';
import '../asr/sherpa_engine.dart';
import '../asr/simulate_engine.dart';
import '../audio/capture.dart';
import '../audio/vad.dart';
import '../audio/wav.dart';
import '../llm/llm.dart';
import '../models/catalog.dart';
import '../models/downloader.dart';
import '../mt/local_mt.dart';
import 'glossary.dart';
import 'knowledge.dart';
import 'live_state.dart';
import 'mock_interview.dart';
import 'paths.dart';
import 'prompts.dart';
import 'session_store.dart';
import 'settings.dart';
import 'util.dart';

/// 朗读（模拟面试的提问、手机同传的译文）。
abstract class Tts {
  Future<void> speak(String text, {required String lang, double rate = 0.5});

  Future<void> stop();
}

const stuckPhrases = [
  'how to say', 'how do you say', "what's the word", 'what is the word', 'what do you call',
  'how should i put', "i don't know how to say", 'let me think', 'how can i say',
];
const fillers = {'um', 'uh', 'er', 'erm', 'ah', 'hmm', 'uhm', 'umm', 'eh'};
const incompleteEnd = {
  'the', 'a', 'an', 'of', 'to', 'and', 'or', 'but', 'because', 'so', 'with', 'in', 'on', 'for',
  'by', 'that', 'which', 'is', 'are', 'was', 'were', 'we', 'i', 'my', 'our', 'this', 'these',
  'like', 'about', 'from', 'as', 'into', 'than', 'very', 'more', 'most', 'kind', 'sort',
  'basically', 'actually', 'their', 'its', 'can', 'will', 'would', 'should', 'also', 'then',
  ...fillers,
};

class VoiceState {
  bool active = false;
  double last = 0;
}

/// 一路音频：录音 → 说话状态（能量 VAD）→ 识别引擎。
class _Pipeline implements SegmentListener {
  _Pipeline(this.ctl, this.ch, this.recorder, Settings s) {
    seg = EnergySegmenter(
      this,
      thresholdDb: s.number('vad.threshold_db', 9),
      absFloorDb: s.number('vad.abs_floor_db', -52),
      silenceEnd: s.number('vad.silence_end_s', 0.6),
      maxSegment: s.number('vad.max_segment_s', 12),
      minSpeech: s.number('vad.min_speech_s', 0.3),
    );
    feeder = ClockedFeeder(feed);
  }

  final Controller ctl;
  final String ch;
  final WavWriter? recorder;
  late final EnergySegmenter seg;
  late final ClockedFeeder feeder;

  void feed(Float32List x) {
    recorder?.write(x);
    seg.process(x);
    ctl.engine?.feed(ch, x);
  }

  @override
  void onActivity(bool active) => ctl.voiceActivity(ch, active);

  @override
  void onSegmentStart(double t0) {}

  @override
  void onSegmentUpdate(Float32List audio, double t0) {}

  @override
  void onSegmentEnd(Float32List audio, double t0, double t1) {}
}

/// 核心控制：会话、识别结果、翻译、自动回答、卡壳提示、表达助手、模拟面试、复盘。
/// 电脑端两路（对方 = 系统声音，我 = 麦克风）；手机同传一路（麦克风听到的对方）。
class Controller implements AsrSink {
  Controller({
    required this.settings,
    required this.paths,
    required this.state,
    required this.llm,
    this.capture,
    this.phone = false,
    this.tts,
    PdfTextReader? pdfReader,
  }) : kb = KnowledgeBase(paths.knowledge, pdfReader: pdfReader),
       weak = WeaknessStore(paths.weaknesses) {
    mock = MockInterview(this);
    autoAnswer = settings.flag('features.auto_answer', !phone);
    assistantAuto = settings.flag('features.assistant_auto', !phone);
    _tick = Timer.periodic(const Duration(milliseconds: 200), (_) => _onTick());
  }

  final Settings settings;
  final AppPaths paths;
  final LiveState state;
  final LlmService llm;
  final AudioCapture? capture;
  final Tts? tts;

  /// 手机独立同传：只有一路（对方），默认不自动回答、不提示卡壳。
  final bool phone;
  final KnowledgeBase kb;
  final WeaknessStore weak;
  late final MockInterview mock;

  Glossary glossary = Glossary();
  AsrEngine? engine;
  String _engineKey = '';
  LlamaTranslator? mt;
  MtQueue? mtQueue;
  String _mtKey = '';
  bool _mtLoading = false;
  SessionWriter? session;
  bool running = false;
  bool starting = false;
  bool _demo = false;

  /// 是否接收识别结果（停止时要等引擎把最后一句识别完，所以和 running 分开）。
  bool _accepting = false;

  /// 测试用：用 WAV 文件代替真实声音。
  Map<String, String> testWavs = {};

  /// 演示速度（测试时加快）。
  double demoSpeed = 1.0;

  late bool autoAnswer;
  late bool assistantAuto;
  int? selectedTurn;
  bool pendingTurn = false;
  int meTurnWords = 0;
  bool stallFired = false;
  double lastHintTime = -1000;
  (String, String) lastAnswer = ('', '');
  int _nextId = 1;
  int _answerGen = 0;
  int _hintGen = 0;
  CancelToken? _answerCancel;
  CancelToken? _hintCancel;
  bool _answerError = false;
  bool _hintError = false;
  double _lastTrError = -1000;
  final Map<String, Entry?> openEntry = {};
  final Map<String, VoiceState> voice = {};
  final Map<String, _Pipeline> _pipes = {};
  final Stopwatch _clock = Stopwatch();
  final Stopwatch _mono = Stopwatch()..start();
  Timer? _tick;
  Future<void>? _finishing;
  bool _quitting = false;

  /// 状态记录（控制面板的日志框）。
  final List<String> logLines = [];
  final _logCtl = StreamController<String>.broadcast();

  Stream<String> get logStream => _logCtl.stream;

  /// 界面上的开关变化（自动回答等）。
  final flags = StreamController<void>.broadcast();

  List<String> get channels => phone ? [Speaker.other] : [Speaker.other, Speaker.me];

  double get now => _mono.elapsedMicroseconds / 1e6;

  double get sessionTime => _clock.elapsedMicroseconds / 1e6;

  PromptCtx get pc => PromptCtx.of(settings);

  bool get meeting => settings.meetingMode;

  // ------------------------------------------------------------ 状态
  void status(String msg) {
    final line = '[${clockText(DateTime.now())}] $msg';
    logLines.add(line);
    if (logLines.length > 300) logLines.removeRange(0, logLines.length - 300);
    if (!_logCtl.isClosed) _logCtl.add(line);
    state.status = msg;
    state.metaChanged();
  }

  void _flagsChanged() {
    state.info = headerInfo();
    state.selectedIds = selectedIds();
    state.metaChanged();
    if (!flags.isClosed) flags.add(null);
  }

  String headerInfo() {
    final parts = <String>[];
    if (!phone) parts.add('自动回答：${autoAnswer ? '开' : '关'}');
    if (selectedTurn != null) parts.add('回溯：倒数第 ${selectedTurn! + 1} 个${meeting ? '发言' : '问题'}');
    if (mock.active) parts.add('模拟面试 ${mock.qCount}/${settings.integer('mock.num_questions', 8)}');
    return parts.join(' · ');
  }

  Entry _newEntry(String ch, double t0, double t1, {String text = '', bool isFinal = false, String source = 'asr'}) {
    final e = Entry(id: _nextId++, speaker: ch, t0: t0, t1: t1, text: text, isFinal: isFinal, source: source);
    state.entries.add(e);
    return e;
  }

  Future<String> background() async {
    final k = await kb.text(maxChars: settings.integer('interview.knowledge_max_chars', 20000));
    return candidateBackground(settings, k, meeting ? const [] : weak.top());
  }

  /// 对方的发言按轮次分组：我说了 3 个词以上算一轮结束。
  List<List<Entry>> otherTurns() {
    final turns = <List<Entry>>[];
    var cur = <Entry>[];
    for (final e in state.entries) {
      if (!e.isFinal) continue;
      if (e.speaker == Speaker.other) {
        cur.add(e);
      } else if (utteranceSize(e.text) >= 3 && cur.isNotEmpty) {
        turns.add(cur);
        cur = [];
      }
    }
    if (cur.isNotEmpty) turns.add(cur);
    // 手机同传或会议中对方一直在说：每 6 句算一轮，方便回溯
    if (phone) {
      final out = <List<Entry>>[];
      for (final t in turns) {
        for (var i = 0; i < t.length; i += 6) {
          out.add(t.sublist(i, (i + 6).clamp(0, t.length)));
        }
      }
      return out;
    }
    return turns;
  }

  Set<int> selectedIds() {
    if (selectedTurn == null) return {};
    final turns = otherTurns();
    if (turns.isEmpty) return {};
    final k = selectedTurn!.clamp(0, turns.length - 1);
    return {for (final e in turns[turns.length - 1 - k]) e.id};
  }

  String latestQuestionText() {
    final turns = otherTurns();
    if (turns.isEmpty) return '';
    final t = turns.last;
    return t.sublist(t.length > 6 ? t.length - 6 : 0).map((e) => e.text).join(' ');
  }

  String myTextSinceQuestion({int maxWords = 80}) {
    var lastQ = -1;
    for (var i = 0; i < state.entries.length; i++) {
      final e = state.entries[i];
      if (e.speaker == Speaker.other && e.isFinal) lastQ = i;
    }
    final parts = [
      for (final e in state.entries.skip(lastQ + 1))
        if (e.speaker == Speaker.me && e.text.isNotEmpty) e.text,
    ];
    final ws = parts.join(' ').split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
    return ws.sublist(ws.length > maxWords ? ws.length - maxWords : 0).join(' ');
  }

  List<String> conversationLines({int? uptoId, int? n}) {
    n ??= settings.integer('features.context_entries', 14);
    final es = [
      for (final e in state.entries)
        if (e.isFinal && e.text.isNotEmpty && (uptoId == null || e.id <= uptoId)) e,
    ];
    final c = pc;
    return [
      for (final e in es.skip(es.length > n ? es.length - n : 0))
        '${e.speaker == Speaker.other ? c.otherLabel : c.meLabel}: ${e.text}',
    ];
  }

  // ------------------------------------------------------------ 识别结果（AsrSink）
  @override
  void voiceActivity(String ch, bool active) {
    final v = voice.putIfAbsent(ch, VoiceState.new);
    v.active = active;
    v.last = now;
    if (ch == Speaker.me && active) stallFired = false;
  }

  @override
  void asrStatus(String msg) => status(msg);

  @override
  void asrError(String ch, String msg) =>
      status(ch.isEmpty ? msg : '[${ch == Speaker.me ? '麦克风' : (phone ? '麦克风' : '对方')}] $msg');

  @override
  void asrPartial(String ch, String text) {
    if (!_accepting) return;
    var e = openEntry[ch];
    if (text.trim().isEmpty) {
      if (e != null && !e.isFinal) {
        state.removeEntry(e.id);
        openEntry[ch] = null;
      }
      return;
    }
    final t = sessionTime;
    if (e == null) {
      e = _newEntry(ch, t, t);
      openEntry[ch] = e;
    }
    e.text = text.trim();
    e.t1 = t;
    _submitLive(ch, e);
    if (ch == Speaker.me) _checkExplicitStuck(text);
    state.touch(e);
  }

  @override
  void asrFinal(String ch, String text, double t0, double t1) {
    if (!_accepting) return;
    var e = openEntry[ch];
    openEntry[ch] = null;
    text = text.trim();
    if (text.isEmpty) {
      if (e != null && !e.isFinal) state.removeEntry(e.id);
      return;
    }
    e ??= _newEntry(ch, t0, t1);
    e
      ..text = text
      ..t0 = t0
      ..t1 = t1 < t0 ? t0 : t1
      ..isFinal = true;
    session?.logEntry(e);
    if (ch == Speaker.other) {
      pendingTurn = true;
      meTurnWords = 0;
      selectedTurn = null;
      translateFinal(e);
    } else {
      meTurnWords += wordCount(text);
      if (settings.flag('general.translate_me')) translateFinal(e);
      _checkExplicitStuck(text);
      _updatePace();
    }
    state.touch(e);
    _flagsChanged();
  }

  // ------------------------------------------------------------ 翻译
  bool get _liveLocal => settings.str('translation.live_engine', 'local') == 'local';

  bool get _finalLocal => settings.str('translation.final_engine', 'llm') == 'local';

  String get _target => settings.str('general.target_lang', 'zh');

  void _submitLive(String ch, Entry e) {
    final q = mtQueue;
    if (q == null || !_liveLocal) return;
    if (ch == Speaker.me && !settings.flag('general.translate_me')) return;
    if (utteranceSize(e.text) < settings.integer('translation.live_min_words', 2)) return;
    q.submitLive(ch, e.id, hyMtPrompt(e.text, _target, terms: glossary.termsIn(e.text)));
  }

  List<String> _contextFor(Entry e, {int n = 2}) {
    final ctx = [
      for (final x in state.entries)
        if (x.isFinal && x.speaker == e.speaker && x.id < e.id && x.text.isNotEmpty) x.text,
    ];
    return ctx.sublist(ctx.length > n ? ctx.length - n : 0);
  }

  /// 整句翻译：本地模式直接给终译；大模型模式先用本地模型给灰色译文，大模型结果到了再替换。
  void translateFinal(Entry e) {
    final q = mtQueue;
    final llmOk = llm.ready('translate');
    if (q != null && (_finalLocal || !llmOk)) {
      q.submitFinal(e.id, hyMtPrompt(e.text, _target, terms: glossary.termsIn(e.text), context: _contextFor(e)), kind: 'final');
      return;
    }
    if (q != null && _liveLocal) {
      q.submitFinal(e.id, hyMtPrompt(e.text, _target, terms: glossary.termsIn(e.text)), kind: 'live');
    }
    translateLlm(e);
  }

  void _onMtResult(String kind, int id, String text) {
    final e = state.find(id);
    if (e == null || text.isEmpty) return;
    if (kind == 'final') {
      _setTrans(e, text, true);
    } else if (e.trans.isEmpty) {
      e.transLive = text;
      state.touch(e);
    }
  }

  Future<void> translateLlm(Entry e) async {
    final context = [
      for (final x in state.entries)
        if (x.isFinal && x.speaker == Speaker.other && x.id < e.id) x.text,
    ];
    final msgs = e.speaker == Speaker.me
        ? translateMineMessages(pc, e.text)
        : translateMessages(pc, e.text, context.sublist(context.length > 3 ? context.length - 3 : 0), glossary.terms);
    final acc = StringBuffer();
    var lastEmit = 0.0;
    try {
      await for (final d in llm.stream('translate', msgs, temperature: 0.1, maxTokens: 400)) {
        acc.write(d);
        if (now - lastEmit > 0.08) {
          lastEmit = now;
          _setTrans(e, acc.toString(), false);
        }
      }
      _setTrans(e, acc.toString(), true);
    } on LlmError catch (ex) {
      _translateFailed(e, acc.toString(), ex.message);
    } catch (ex) {
      _translateFailed(e, acc.toString(), '$ex');
    }
  }

  void _translateFailed(Entry e, String partial, String msg) {
    // 大模型失败时保留本地模型的译文；错误只在控制面板提示（30 秒内不重复）
    if (partial.isNotEmpty || e.transLive.isNotEmpty) {
      _setTrans(e, partial.isNotEmpty ? partial : e.transLive, true);
    } else if (mtQueue == null) {
      _setTrans(e, '（翻译失败：$msg）', true);
    }
    if (now - _lastTrError > 30) {
      _lastTrError = now;
      status('大模型翻译失败：$msg');
    }
  }

  void _setTrans(Entry e, String text, bool done) {
    e.trans = done ? fixPunct(text.trim()) : text.trim();
    e.transDone = done;
    if (done) {
      session?.logEvent('translation', {'id': e.id, 'trans': e.trans});
      if (phone && running && settings.flag('mobile.tts') && e.speaker == Speaker.other && tts != null) {
        unawaited(tts!.speak(e.trans, lang: _target, rate: settings.number('mobile.tts_rate', 0.5)));
      }
    }
    state.touch(e);
  }

  /// 按设置加载本地翻译模型。失败或没下载时只用大模型翻译，不影响其他功能。
  Future<void> ensureMt({bool download = true}) async {
    final need = _liveLocal || _finalLocal;
    if (!need) return;
    final spec = modelById(settings.str('translation.local_model', 'hy-mt3-1.8b-q4'));
    if (spec == null || spec.kind != 'mt') return;
    final key = '${spec.id}|${settings.str('translation.local_device', 'auto')}';
    if (mt != null && key == _mtKey) return;
    if (_mtLoading) return;
    _mtLoading = true;
    try {
      final store = ModelStore(paths.models);
      if (!store.installed(spec)) {
        if (!download) {
          status('本地翻译模型 ${spec.label} 还没下载，暂时只用大模型翻译。可在“模型”页下载。');
          return;
        }
        status('正在下载本地翻译模型 ${spec.label}（${spec.sizeText}），下载完成前先用大模型翻译…');
        await ModelDownloader(store, mirrors: ModelDownloader.mirrorList(settings.str('models.mirror')))
            .download(spec, (p) => _progress('下载翻译模型', p));
      }
      status('正在加载本地翻译模型 ${spec.label}…');
      final tr = LlamaTranslator();
      await tr.load(store.file(spec, spec.files.first.name), gpu: settings.str('translation.local_device', 'auto') != 'cpu');
      await mt?.dispose();
      mtQueue?.close();
      mt = tr;
      _mtKey = key;
      mtQueue = MtQueue(tr.translate, _onMtResult, onError: (e) => status('本地翻译出错：$e'));
      status('本地翻译模型已就绪（${spec.label}，${tr.device}）');
    } catch (e) {
      status('本地翻译模型不可用：$e。将只使用大模型翻译。');
    } finally {
      _mtLoading = false;
    }
  }

  double _lastProgress = 0;

  void _progress(String what, DownloadProgress p) {
    if (now - _lastProgress < 1 && p.fraction < 1) return;
    _lastProgress = now;
    state.status = '$what ${p.file} ${p.text}';
    state.metaChanged();
  }

  void _updatePace() {
    final mine = [
      for (final e in state.entries)
        if (e.speaker == Speaker.me && e.isFinal && e.text.isNotEmpty) e,
    ];
    final last = mine.sublist(mine.length > 6 ? mine.length - 6 : 0);
    final ws = last.fold<int>(0, (a, e) => a + wordCount(e.text));
    var secs = 0.0;
    for (final e in last) {
      final w = wordCount(e.text);
      secs += [e.t1 - e.t0, 0.25 * w, 0.5].reduce((a, b) => a > b ? a : b);
    }
    if (ws >= 8 && secs > 0) {
      state.paceWpm = (ws / secs * 60).round();
      state.metaChanged();
    }
  }

  // ------------------------------------------------------------ AI 回答
  void answerNow() {
    final turns = otherTurns();
    if (turns.isEmpty) {
      state.setAnswer(meeting ? '还没有识别到其他人的发言。' : '还没有识别到面试官的问题。', '提示');
      return;
    }
    final k = selectedTurn == null ? 0 : selectedTurn!.clamp(0, turns.length - 1);
    final label = k == 0 ? '手动回答' : '回溯回答（倒数第 ${k + 1} 个${meeting ? '发言' : '问题'}）';
    generateAnswer(turns[turns.length - 1 - k], auto: false, label: label);
    selectedTurn = null;
    _flagsChanged();
  }

  void moveSelection(int delta) {
    final turns = otherTurns();
    if (turns.isEmpty) return;
    var k = selectedTurn ?? -1;
    k = (k + delta).clamp(-1, turns.length - 1);
    selectedTurn = k < 0 ? null : k;
    if (selectedTurn != null) {
      final q = turns[turns.length - 1 - k].map((e) => e.text).join(' ');
      state.setAnswer('已选中：$q\n\n按“AI 立即回答”生成回答。', '回溯');
    }
    _flagsChanged();
  }

  void toggleAutoAnswer() {
    autoAnswer = !autoAnswer;
    status('自动回答已${autoAnswer ? '开启' : '关闭'}');
    _flagsChanged();
  }

  void toggleAssistantAuto() {
    assistantAuto = !assistantAuto;
    status('卡壳提示已${assistantAuto ? '开启' : '关闭'}');
    _flagsChanged();
  }

  Future<void> generateAnswer(List<Entry> turn, {required bool auto, String label = '自动生成'}) async {
    _answerCancel?.cancel();
    final cancel = CancelToken();
    _answerCancel = cancel;
    final gen = ++_answerGen;
    final target = turn.sublist(turn.length > 6 ? turn.length - 6 : 0).map((e) => e.text).join(' ');
    final msgs = answerMessages(pc, await background(), conversationLines(uptoId: turn.last.id), target, auto: auto);
    if (gen != _answerGen) return;
    final prev = lastAnswer;
    if (!auto) state.setAnswer('', '$label · 生成中…');
    final acc = StringBuffer();
    var shown = false;
    var lastEmit = 0.0;
    try {
      await for (final d in llm.stream('answer', msgs, temperature: 0.4, maxTokens: 700, cancel: cancel)) {
        acc.write(d);
        final s = acc.toString().trimLeft();
        if (auto && !shown) {
          if (s.startsWith('[NONE]')) {
            cancel.cancel();
            break;
          }
          if (s.length < 8 && '[NONE]'.startsWith(s)) continue;
          shown = true;
        }
        if (gen == _answerGen && now - lastEmit > 0.08) {
          lastEmit = now;
          state.setAnswer(acc.toString(), '$label · 生成中…');
        }
      }
    } on LlmError catch (e) {
      if (gen == _answerGen) _showAnswerError(e.message);
      return;
    }
    if (gen != _answerGen) return;
    final text = acc.toString();
    if (text.trimLeft().startsWith('[NONE]')) {
      if (auto) state.setAnswer(prev.$1, prev.$2);
      return;
    }
    if (text.trim().isEmpty) return;
    lastAnswer = (text, label);
    _answerError = false;
    state.setAnswer(text, label);
    session?.logEvent('answer', {'target': target, 'text': text, 'auto': auto});
  }

  void _showAnswerError(String msg) {
    _answerError = true;
    state.setAnswer('[${clockText(DateTime.now())}] $msg', '错误');
  }

  void _showHintError(String msg) {
    _hintError = true;
    state.setHint('[${clockText(DateTime.now())}] $msg', '错误');
  }

  /// 设置保存后或会话开始时清掉旧的错误提示。
  void clearErrors() {
    if (_answerError) {
      _answerError = false;
      state.setAnswer('', '');
    }
    if (_hintError) {
      _hintError = false;
      state.setHint('', '');
    }
  }

  // ------------------------------------------------------------ 表达助手
  void quickPhrases() => state.setHint(quickPhrasesText(meeting), '应急表达');

  void helpNow() => fireHint('我请求提示', force: true);

  void _checkExplicitStuck(String text) {
    if (!(running && assistantAuto) || phone) return;
    final low = text.toLowerCase();
    final tail = words(low);
    final tailWords = tail.sublist(tail.length > 20 ? tail.length - 20 : 0);
    final end = low.length > 60 ? low.substring(low.length - 60) : low;
    if (stuckPhrases.any(end.contains)) {
      fireHint('我在找合适的说法');
    } else if (tailWords.where(fillers.contains).length >= 4) {
      fireHint('停顿词较多');
    }
  }

  Future<void> fireHint(String reason, {bool force = false}) async {
    if (!force && now - lastHintTime < settings.number('features.hint_cooldown_s', 10)) return;
    lastHintTime = now;
    stallFired = true;
    final msgs = stallHintMessages(pc, await background(), latestQuestionText(), myTextSinceQuestion(), reason);
    await _streamHint(msgs, '卡壳提示 · $reason');
  }

  Future<void> express(String query) async {
    query = query.trim();
    if (query.isEmpty) return;
    final msgs = expressMessages(pc, await background(), query, latestQuestionText());
    await _streamHint(msgs, '中译英 · ${query.length > 20 ? query.substring(0, 20) : query}');
  }

  Future<void> _streamHint(List<Msg> msgs, String title) async {
    _hintCancel?.cancel();
    final cancel = CancelToken();
    _hintCancel = cancel;
    final gen = ++_hintGen;
    state.setHint('…', title);
    final acc = StringBuffer();
    var last = 0.0;
    try {
      await for (final d in llm.stream('assistant', msgs, temperature: 0.5, maxTokens: 400, cancel: cancel)) {
        acc.write(d);
        if (gen == _hintGen && now - last > 0.08) {
          last = now;
          state.setHint(acc.toString(), title);
        }
      }
    } on LlmError catch (e) {
      if (gen == _hintGen) _showHintError(e.message);
      return;
    }
    if (gen == _hintGen && !cancel.isCancelled) {
      _hintError = false;
      state.setHint(acc.toString(), title);
      session?.logEvent('hint', {'title': title, 'text': acc.toString()});
    }
  }

  // ------------------------------------------------------------ 定时检查：轮次结束、卡壳、模拟面试
  void _onTick() {
    if (!running) return;
    final t = now;
    final iv = voice[Speaker.other] ?? VoiceState(), me = voice[Speaker.me] ?? VoiceState();
    final ivBusy = iv.active || openEntry[Speaker.other] != null;
    final meBusy = me.active || openEntry[Speaker.me] != null;
    if (mock.active) {
      pendingTurn = false;
      mock.tick(t, meBusy);
    } else if (pendingTurn && !ivBusy && t - iv.last >= settings.number('features.turn_gap_s', 1.0)) {
      pendingTurn = false;
      final turns = otherTurns();
      if (autoAnswer && turns.isNotEmpty) {
        final text = turns.last.map((e) => e.text).join(' ');
        if (utteranceSize(text) >= settings.integer('features.min_question_words', 4)) {
          generateAnswer(turns.last, auto: true);
        }
      }
    }
    // 卡壳检测
    if (!phone && assistantAuto && !stallFired && meTurnWords > 0 && !meBusy && !ivBusy) {
      final pause = t - me.last;
      final said = myTextSinceQuestion();
      final ws = words(said);
      final incomplete = ws.isNotEmpty && incompleteEnd.contains(ws.last);
      if (incomplete && pause >= settings.number('features.stall_pause_s', 1.6)) {
        fireHint('话说到一半停住了');
      } else if (pause >= settings.number('features.long_pause_s', 3.2) &&
          (ws.length < 12 || (ws.length < 30 && !RegExp(r'[.?!]$').hasMatch(said.trimRight())))) {
        fireHint('回答刚开始就长时间停顿');
      }
    }
  }

  // ------------------------------------------------------------ 会话
  String _engineConfigKey(bool demo) => jsonEncode([
    settings.section('asr'),
    settings.section('vad'),
    settings.str('general.source_lang'),
    demo,
  ]);

  AsrEngine _createEngine(bool demo) {
    if (demo) {
      return SimulateEngine(meeting ? demoMeeting : demoInterview, speed: demoSpeed, clock: () => sessionTime);
    }
    final backend = settings.str('asr.backend', 'local');
    final src = settings.str('general.source_lang', 'en');
    switch (backend) {
      case 'dashscope':
        return DashScopeEngine(
          apiKey: settings.str('asr.dashscope.api_key'),
          model: settings.str('asr.dashscope.model', 'paraformer-realtime-v2'),
          url: settings.str('asr.dashscope.ws_url', 'wss://dashscope.aliyuncs.com/api-ws/v1/inference'),
          languageHints: [src],
          vocabularyId: settings.str('asr.dashscope.vocabulary_id'),
          maxSentenceSilenceMs: (settings.number('vad.silence_end_s', 0.6) * 1000).round().clamp(200, 6000),
        );
      case 'openai_compat':
        return OpenAiAsrEngine(
          baseUrl: settings.str('asr.openai_compat.base_url'),
          apiKey: settings.str('asr.openai_compat.api_key'),
          model: settings.str('asr.openai_compat.model'),
          language: src,
          prompt: asrPrompt(glossary.terms, me: false, meeting: meeting),
          silenceEnd: settings.number('vad.silence_end_s', 0.6),
          maxSegment: settings.number('vad.max_segment_s', 12),
        );
      default:
        final spec = modelById(settings.str('asr.local.model', phone ? 'sensevoice' : 'parakeet-v2'));
        if (spec == null || spec.kind != 'asr') throw Exception('识别模型设置有误，请在 设置 → 语音识别 里重新选择');
        final store = ModelStore(paths.models);
        final files = spec.asrType == 'sensevoice'
            ? {'model': store.file(spec, 'model.int8.onnx'), 'tokens': store.file(spec, 'tokens.txt')}
            : {
                'encoder': store.file(spec, 'encoder.int8.onnx'),
                'decoder': store.file(spec, 'decoder.int8.onnx'),
                'joiner': store.file(spec, 'joiner.int8.onnx'),
                'tokens': store.file(spec, 'tokens.txt'),
              };
        return SherpaEngine(
          SherpaConfig(
            type: spec.asrType,
            files: files,
            vadModel: paths.vadModel,
            threads: settings.integer('asr.local.threads', 4),
            partialInterval: settings.number('asr.local.partial_interval_s', 0.6),
            silenceEnd: settings.number('vad.silence_end_s', 0.6),
            maxSegment: settings.number('vad.max_segment_s', 12) + 3,
            vadThreshold: settings.number('vad.silero_threshold', 0.5),
            language: src,
            libPath: Platform.environment['SHERPA_ONNX_LIB'],
          ),
          label: '本地 ${spec.label.split('（').first}',
        );
    }
  }

  /// 本地识别模型没下载时先下载。
  Future<void> _ensureAsrModel() async {
    if (settings.str('asr.backend', 'local') != 'local') return;
    final spec = modelById(settings.str('asr.local.model', phone ? 'sensevoice' : 'parakeet-v2'));
    if (spec == null) return;
    final store = ModelStore(paths.models);
    if (store.installed(spec)) return;
    status('正在下载识别模型 ${spec.label}（${spec.sizeText}）…');
    await ModelDownloader(store, mirrors: ModelDownloader.mirrorList(settings.str('models.mirror')))
        .download(spec, (p) => _progress('下载识别模型', p));
  }

  Future<void> reloadGlossary() async {
    glossary = await Glossary.load(paths.glossary);
  }

  Future<bool> start({bool mock = false, bool demo = false, void Function()? onReady}) async {
    if (running || starting) return false;
    starting = true;
    state.starting = true;
    _demo = demo;
    status('正在启动…');
    try {
      await reloadGlossary();
      final key = _engineConfigKey(demo);
      if (engine == null || key != _engineKey || demo) {
        await engine?.dispose();
        engine = null;
        if (!demo) await _ensureAsrModel();
        final e = _createEngine(demo);
        await e.prepare(status);
        engine = e;
        _engineKey = demo ? '' : key;
      }
      // 本地翻译模型：已下载就先加载（加载较快）；没下载就在后台下载，不耽误开始
      final spec = modelById(settings.str('translation.local_model', 'hy-mt3-1.8b-q4'));
      if (spec != null && ModelStore(paths.models).installed(spec)) {
        await ensureMt();
      } else {
        unawaited(ensureMt());
      }
    } catch (e) {
      await engine?.dispose();
      engine = null;
      starting = false;
      state.starting = false;
      status('启动失败：$e');
      return false;
    }
    _startCapture(mock: mock, demo: demo);
    onReady?.call();
    return true;
  }

  void _startCapture({required bool mock, required bool demo}) {
    state.clearAll();
    openEntry.clear();
    voice.clear();
    _nextId = 1;
    selectedTurn = null;
    pendingTurn = false;
    meTurnWords = 0;
    lastAnswer = ('', '');
    mtQueue?.clear();
    session = SessionWriter(paths.sessions, mock: mock, meeting: meeting, phone: phone);
    final record = settings.flag('audio.record', !phone) && !demo;
    final chans = mock ? [Speaker.me] : channels;
    _clock
      ..reset()
      ..start();
    for (final ch in chans) {
      final pipe = _Pipeline(this, ch, record ? session!.openRecorder(ch) : null, settings);
      _pipes[ch] = pipe;
    }
    _accepting = true;
    engine!.start(chans, this);
    if (!demo) {
      final cap = testWavs.isNotEmpty ? FileCapture(testWavs) : capture;
      for (final ch in chans) {
        final pipe = _pipes[ch]!;
        pipe.feeder.start();
        if (cap == null) continue;
        final kind = phone ? 'mic' : (ch == Speaker.other ? 'loopback' : 'mic');
        final device = phone
            ? settings.str('audio.mic_device', 'default')
            : settings.str(ch == Speaker.other ? 'audio.interviewer_device' : 'audio.mic_device', 'default');
        cap.start(ch, kind, device, pipe.feeder.add, (m) => status(m)).catchError((Object e) {
          status('${ch == Speaker.other && !phone ? '系统声音' : '麦克风'}启动失败：$e');
        });
      }
    }
    running = true;
    starting = false;
    state
      ..running = true
      ..starting = false
      ..mode = settings.str('general.mode', 'interview')
      ..sourceLang = settings.str('general.source_lang', 'en')
      ..targetLang = _target;
    session!.logEvent('start', {'mock': mock, 'asr': engine!.name, 'device': engine!.device});
    status('已开始${mock ? '模拟面试' : ''}（${engine!.name}），记录保存在 ${session!.folder}');
    _flagsChanged();
    clearErrors();
    final tips = weak.top(3);
    if (tips.isNotEmpty && !mock && !meeting && !phone) {
      state.setHint(tips.map((w) => '• ${asStr(w['tip'])}').join('\n'), '面试提醒');
    } else {
      state.setHint('', '');
    }
  }

  Future<void> stop() async {
    if (!running) return;
    running = false;
    mock.state = MockState.idle;
    mock.cancelTimers();
    _answerCancel?.cancel();
    _hintCancel?.cancel();
    final cap = testWavs.isNotEmpty ? null : capture;
    await cap?.stopAll();
    for (final p in _pipes.values) {
      p.feeder.stop();
      p.seg.flush();
    }
    // 让引擎把最后一句识别完
    try {
      await engine?.stop();
    } catch (_) {}
    _accepting = false;
    _pipes.clear();
    _clock.stop();
    if (_demo) {
      await engine?.dispose();
      engine = null;
    }
    for (final ch in [...openEntry.keys]) {
      final e = openEntry[ch];
      if (e != null && !e.isFinal) state.removeEntry(e.id);
      openEntry[ch] = null;
    }
    final s = session;
    session = null;
    state.running = false;
    _flagsChanged();
    status('已停止，正在保存记录…');
    if (s != null) {
      _finishing = _finishSession(s, [...state.entries], [...mock.qa]);
      await _finishing;
    }
  }

  Future<void> _finishSession(SessionWriter s, List<Entry> entries, List<Map<String, dynamic>> mockQa) async {
    try {
      s.finalize(entries);
      status('记录已保存：${s.folder}');
    } catch (e) {
      status('保存记录出错：$e');
    }
    final nOther = entries.where((e) => e.isFinal && e.speaker == Speaker.other).length;
    final nMe = entries.where((e) => e.isFinal && e.speaker == Speaker.me).length;
    if (_quitting || !settings.flag('general.auto_review', true) || nOther < 2) return;
    if (!phone && !meeting && nMe < 1) return;
    if (!llm.ready('answer')) {
      status('没有配置大模型，跳过${meeting || phone ? '纪要' : '复盘'}');
      return;
    }
    await writeReview(SessionInfo(s.folder, s.started, {'mock': s.mock, 'meeting': s.meeting, 'phone': s.phone}), entries: entries, mockQa: mockQa);
  }

  /// 生成复盘（面试）或纪要（会议、手机同传），写入 review.md。也可以在记录页手动生成。
  Future<String> writeReview(SessionInfo s, {List<Entry>? entries, List<Map<String, dynamic>> mockQa = const []}) async {
    final es = entries ?? s.entries();
    final minutes = s.meeting || s.phone || (meeting && !s.mock);
    status(minutes ? '正在生成会议纪要…' : '正在生成复盘…');
    final c = pc;
    final transcript = transcriptText(es, otherLabel: c.otherLabel, meLabel: c.meLabel);
    try {
      final ctx = PromptCtx(
        meeting: minutes,
        domain: c.domain,
        sourceLang: c.sourceLang,
        targetLang: c.targetLang,
      );
      final msgs = s.phone && !es.any((e) => e.speaker == Speaker.me)
          ? summaryMessages(ctx, transcript)
          : reviewMessages(ctx, await background(), transcript, mock: s.mock);
      var md = await llm.complete('answer', msgs, temperature: 0.4, maxTokens: 3500);
      if (mockQa.isNotEmpty) {
        final b = StringBuffer(md)..write('\n\n## 模拟面试即时反馈\n');
        for (var i = 0; i < mockQa.length; i++) {
          final qa = mockQa[i];
          final fb = asMap(qa['feedback']);
          b.write('\n### Q${i + 1}. ${asStr(qa['question'])}\n\n**我的回答**：${asStr(qa['answer'])}\n\n');
          if (fb.isNotEmpty) {
            b.write('**评分**：${asStr(fb['score'])}/5\n\n');
            for (final x in asList(fb['issues'])) {
              b.write('- ${asStr(x)}\n');
            }
            b.write('\n**更好的说法**：${asStr(fb['better'])}\n');
          }
        }
        md = b.toString();
      }
      final title = minutes ? '纪要' : '复盘';
      final text = '# $title ${dateTimeText(s.started)}${s.mock ? '（模拟面试）' : ''}\n\n$md';
      File('${s.folder}${Platform.pathSeparator}review.md').writeAsStringSync(text);
      if (!minutes && es.any((e) => e.speaker == Speaker.me)) {
        try {
          final data = await llm.completeJson('answer', weaknessMessages(weak.items, transcript), temperature: 0.2, maxTokens: 1200);
          weak.merge(asList(data['weaknesses']));
        } catch (_) {}
      }
      status('$title已生成：${s.folder}');
      return text;
    } catch (e) {
      status('${minutes ? '纪要' : '复盘'}生成失败：$e');
      rethrow;
    }
  }

  Future<void> toggleRunning() async {
    if (running) {
      if (mock.active) {
        await mock.stop();
      } else {
        await stop();
      }
    } else {
      await start();
    }
  }

  /// 手动加一句（手机上打字记录、测试用）。
  void addTyped(String ch, String text) {
    if (!running || text.trim().isEmpty) return;
    final t = sessionTime;
    final e = _newEntry(ch, t, t, text: text.trim(), isFinal: true, source: 'typed');
    session?.logEntry(e);
    translateFinal(e);
    state.touch(e);
  }

  Entry addMockQuestion(String q) {
    final t = sessionTime;
    final e = _newEntry(Speaker.other, t, t, text: q, isFinal: true, source: 'mock');
    session?.logEntry(e);
    translateLlm(e);
    state.touch(e);
    return e;
  }

  void flagsChanged() => _flagsChanged();

  Future<void> shutdown() async {
    _quitting = true;
    _tick?.cancel();
    await stop();
    try {
      await _finishing?.timeout(const Duration(seconds: 15));
    } catch (_) {}
    await engine?.dispose();
    engine = null;
    mtQueue?.close();
    await mt?.dispose();
    mt = null;
    await _logCtl.close();
    await flags.close();
  }
}
