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
import '../llm/local_llm.dart';
import '../models/catalog.dart';
import '../models/downloader.dart';
import '../mt/local_mt.dart';
import '../win/native_log.dart';
import 'face_to_face.dart';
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
    // 面对面翻译朗读译文时送静音，免得把朗读的声音当成有人在说话
    if (ctl.micMuted) x = Float32List(x.length);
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

  /// 本地小模型（没配置大模型时给表达助手、模拟面试用）。
  LocalLlm? assistantLlm;
  String _llmKey = '';
  Future<bool>? _llmLoading;

  /// 中译英（没有大模型时用本地翻译模型）：等待中的请求编号和标题。
  int _exprId = 0;
  String _exprTitle = '';
  String _exprQuery = '';

  /// 最近一次中译英 / 卡壳提示的结果（收藏到 HydroSpeak 用）。
  (String, String) lastExpression = ('', '');

  /// 面对面翻译（手机竖屏）：一路麦克风，按说的语言分出我和对方。打开面对面页面时设置。
  bool faceToFace = false;

  /// auto 按语言自动分 | Speaker.me 我在说 | Speaker.other 对方在说（手动指定）。
  String f2fSpeaker = 'auto';

  /// 面对面翻译：编号小于它的句子属于上一次会话（开始时清掉，停止后打字加的句子保留）。
  int _idleFrom = 1;

  int _f2fGen = 0;

  /// 正在朗读（大于 0 时麦克风送静音）。
  int _muted = 0;
  Future<void> _ttsTail = Future.value();
  final Set<int> _spoken = {};

  bool get micMuted => _muted > 0;

  String get f2fMyLang => settings.str('f2f.my_lang', 'zh');

  String get f2fOtherLang => settings.str('f2f.other_lang', 'en');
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

  /// 下一次会话的名字和要写进记录的内容（ResearchNote 用 interviewmate://start 链接开始时带来）。
  String nextTitle = '';
  Map<String, dynamic> nextMeta = {};

  /// 会话结束、记录保存好（复盘或纪要写完）之后调用（联动用）。
  void Function(SessionInfo info)? onSessionFinished;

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
    if (faceToFace) _f2fAssign(e);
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
    if (faceToFace) {
      _f2fAssign(e);
      session?.logEntry(e);
      translateFinal(e);
      state.touch(e);
      return;
    }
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

  /// 这句话译成什么语言：面对面翻译时我说的译成对方的语言，对方说的译成我的语言。
  String _targetFor(Entry e) => faceToFace ? (e.speaker == Speaker.me ? f2fOtherLang : f2fMyLang) : _target;

  String _sourceFor(Entry e) =>
      faceToFace ? (e.speaker == Speaker.me ? f2fMyLang : f2fOtherLang) : settings.str('general.source_lang', 'en');

  /// 这句话里出现的术语（中译英用中文术语，其他照旧用英文术语）。
  Map<String, String> _termsFor(Entry e) {
    if (!faceToFace) return glossary.termsIn(e.text);
    final to = _targetFor(e);
    if (hasCjk(e.text) && to == 'en') return glossary.zhTermsIn(e.text);
    if (!hasCjk(e.text) && to == 'zh') return glossary.termsIn(e.text);
    return const {};
  }

  void _submitLive(String ch, Entry e) {
    final q = mtQueue;
    if (q == null || !_liveLocal) return;
    if (!faceToFace && ch == Speaker.me && !settings.flag('general.translate_me')) return;
    if (utteranceSize(e.text) < settings.integer('translation.live_min_words', 2)) return;
    q.submitLive(ch, e.id, hyMtPrompt(e.text, _targetFor(e), terms: _termsFor(e)));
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
      q.submitFinal(e.id, hyMtPrompt(e.text, _targetFor(e), terms: _termsFor(e), context: _contextFor(e)), kind: 'final');
      return;
    }
    if (q != null && _liveLocal) {
      q.submitFinal(e.id, hyMtPrompt(e.text, _targetFor(e), terms: _termsFor(e)), kind: 'live');
    }
    translateLlm(e);
  }

  void _onMtResult(String kind, int id, String text) {
    if (kind == 'express') {
      if (id != -_exprId) return;
      _hintError = false;
      final out = '$text\n\n（本地翻译模型给出；配置大模型或下载本地小模型后会给出多种说法和解释）';
      state.setHint(out, _exprTitle);
      lastExpression = (text, _exprQuery);
      session?.logEvent('hint', {'title': _exprTitle, 'text': text});
      return;
    }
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
    final List<Msg> msgs;
    if (faceToFace) {
      final ctx = [
        for (final x in state.entries)
          if (x.isFinal && x.id < e.id && x.text.isNotEmpty) x.text,
      ];
      msgs = f2fTranslateMessages(_sourceFor(e), _targetFor(e), e.text, ctx, _termsFor(e));
    } else {
      msgs = e.speaker == Speaker.me
          ? translateMineMessages(pc, e.text)
          : translateMessages(pc, e.text, context.sublist(context.length > 3 ? context.length - 3 : 0), glossary.terms);
    }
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
      if (faceToFace) {
        _f2fSpeak(e);
      } else if (phone && running && settings.flag('mobile.tts') && e.speaker == Speaker.other && tts != null) {
        unawaited(tts!.speak(e.trans, lang: _target, rate: settings.number('mobile.tts_rate', 0.5)));
      }
    }
    state.touch(e);
  }

  // ------------------------------------------------------------ 面对面翻译
  /// 打开面对面翻译页面时调用：清掉屏幕上的旧内容，按设置决定自动还是手动分说话人。
  void enterFaceToFace() {
    _f2fGen++;
    if (running || starting) return;
    faceToFace = true;
    f2fSpeaker = settings.str('f2f.mode', 'auto') == 'manual' ? Speaker.me : 'auto';
    state.clearAll();
    _idleFrom = _nextId;
  }

  /// 离开面对面翻译页面：结束会话（保存记录），回到普通同传。
  Future<void> leaveFaceToFace() async {
    final gen = _f2fGen;
    await stop();
    await tts?.stop();
    // 离开后马上又打开了面对面页面：保持面对面状态
    if (gen != _f2fGen) return;
    faceToFace = false;
    f2fSpeaker = 'auto';
    state.clearAll();
  }

  /// 手动指定谁在说（Speaker.me / Speaker.other），auto 改回按语言自动分。正在说的这句也跟着改。
  void setF2fSpeaker(String who) {
    f2fSpeaker = who;
    final e = openEntry[Speaker.other];
    if (e != null && !e.isFinal) {
      _f2fAssign(e);
      state.touch(e);
    }
    state.metaChanged();
  }

  /// 我打字或点常用句：当作我说的话，译成对方的语言（没开始收音也可以）。
  Entry? f2fSay(String text) => addTyped(Speaker.me, text);

  /// 这句话是谁说的：手动指定时听指定的，自动时按文字判断；改了说话人就清掉按原来方向翻的译文。
  void _f2fAssign(Entry e) {
    final who = f2fSpeaker == Speaker.me || f2fSpeaker == Speaker.other
        ? f2fSpeaker
        : whoSays(e.text, myLang: f2fMyLang, otherLang: f2fOtherLang, fallback: e.speaker);
    if (who == e.speaker) return;
    e.speaker = who;
    e.trans = '';
    e.transLive = '';
    e.transDone = false;
  }

  void _f2fSpeak(Entry e) {
    if (tts == null || e.trans.isEmpty || e.trans.startsWith('（翻译失败') || !_spoken.add(e.id)) return;
    final mine = e.speaker == Speaker.me;
    if (!settings.flag(mine ? 'f2f.tts_me' : 'f2f.tts_other', mine)) return;
    unawaited(speakMuted(e.trans, _targetFor(e)));
  }

  /// 再读一遍某句的译文（点上半屏的句子）。
  Future<void> respeak(Entry e) => e.trans.isEmpty ? Future.value() : speakMuted(e.trans, _targetFor(e));

  /// 朗读：排队一句一句读；读的时候（和读完后 0.35 秒）麦克风送静音。
  Future<void> speakMuted(String text, String lang) {
    final t = tts;
    if (t == null || text.trim().isEmpty) return Future.value();
    final rate = settings.number('f2f.tts_rate', 0.5);
    final f = _ttsTail.then((_) async {
      _muted++;
      state.metaChanged();
      try {
        // 语音引擎卡住时也要恢复收音
        final limit = Duration(seconds: (5 + text.length / 5).clamp(5, 60).round());
        await t.speak(text, lang: lang, rate: rate).timeout(limit, onTimeout: () {});
      } catch (_) {
      } finally {
        await Future<void>.delayed(const Duration(milliseconds: 350));
        _muted--;
        state.metaChanged();
      }
    });
    _ttsTail = f;
    return f;
  }

  /// 按设置加载本地翻译模型。失败或没下载时只用大模型翻译，不影响其他功能。
  Future<void> ensureMt({bool download = true, bool force = false}) async {
    final need = _liveLocal || _finalLocal || force;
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
      status('本地翻译模型不可用：${errText(e)}。将只使用大模型翻译。');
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
    if (!await prepareAssistantLlm()) {
      // 没有大模型也没有本地小模型：给出通用的过渡说法、问题译文和术语
      state.setHint(_ruleHint(reason), '卡壳提示 · $reason');
      return;
    }
    // 本地小模型：短提示词、不带背景资料（CPU 上读长资料很慢，2B 模型也容易被带偏）
    final msgs = llm.usesLocal('assistant')
        ? stallHintMessagesLocal(pc, latestQuestionText(), myTextSinceQuestion(), reason)
        : stallHintMessages(pc, await background(), latestQuestionText(), myTextSinceQuestion(), reason);
    await _streamHint(msgs, '卡壳提示 · $reason');
  }

  Future<void> express(String query) async {
    query = query.trim();
    if (query.isEmpty) return;
    final title = '中译英 · ${query.length > 20 ? query.substring(0, 20) : query}';
    if (!llm.ready('assistant') && await _expressLocalMt(query, title)) return;
    if (!await prepareAssistantLlm()) {
      _showHintError(noLlmHelp);
      return;
    }
    final msgs = llm.usesLocal('assistant')
        ? expressMessagesLocal(pc, query)
        : expressMessages(pc, await background(), query, latestQuestionText());
    await _streamHint(msgs, title);
  }

  /// 没配置大模型时的说明。
  String get noLlmHelp => '没有可用的大模型。请在 设置 → 大模型 填写 API Key，或在“模型”页下载本地小模型（没有大模型时表达助手自动使用）。';

  /// 没有大模型时用本地翻译模型（Hy-MT3）把中文译成要说的语言，结果显示在表达助手里。
  Future<bool> _expressLocalMt(String query, String title) async {
    final spec = modelById(settings.str('translation.local_model', 'hy-mt3-1.8b-q4'));
    if (mtQueue == null && spec != null && ModelStore(paths.models).installed(spec)) {
      state.setHint('正在加载本地翻译模型…', title);
      await ensureMt(download: false, force: true);
    }
    final q = mtQueue;
    if (q == null) return false;
    _exprTitle = title;
    _exprQuery = query;
    _exprId++;
    state.setHint('…', title);
    final lang = settings.str('general.source_lang', 'en');
    q.submitFinal(-_exprId, hyMtPrompt(query, lang == 'zh' ? 'en' : lang, terms: glossary.zhTermsIn(query)), kind: 'express');
    return true;
  }

  /// 表达助手要用大模型前调用：没配置大模型时加载本地小模型（正在加载就等它）。返回有没有可用的模型。
  Future<bool> prepareAssistantLlm() async {
    if (llm.usable('assistant')) return true;
    if (!llm.localAllowed('assistant')) return false;
    final ok = await ensureLocalLlm(download: false);
    return ok && llm.usable('assistant');
  }

  /// 加载本地小模型（没下载时按 download 决定是否下载）。同时只加载一次，重复调用等同一个结果。
  Future<bool> ensureLocalLlm({bool download = false}) {
    final spec = modelById(settings.str('llm.local_model', 'qwen3.5-2b-q4'));
    if (spec == null || spec.kind != 'llm') return Future.value(false);
    final key = '${spec.id}|${settings.str('llm.local_device', 'auto')}';
    if (assistantLlm != null && key == _llmKey) return Future.value(true);
    final cur = _llmLoading;
    if (cur != null) return cur;
    final f = _loadLocalLlm(spec, key, download);
    _llmLoading = f;
    f.whenComplete(() => _llmLoading = null);
    return f;
  }

  Future<bool> _loadLocalLlm(ModelSpec spec, String key, bool download) async {
    try {
      final store = ModelStore(paths.models);
      if (!store.installed(spec)) {
        if (!download) return false;
        status('没有配置大模型：正在下载本地小模型 ${spec.label}（${spec.sizeText}），下好后表达助手自动改用它…');
        await ModelDownloader(store, mirrors: ModelDownloader.mirrorList(settings.str('models.mirror')))
            .download(spec, (p) => _progress('下载本地小模型', p));
      }
      status('正在加载本地小模型 ${spec.label}…');
      final m = LocalLlm(label: '本地 ${spec.label.split('（').first}');
      await m.load(store.file(spec, spec.files.first.name), gpu: settings.str('llm.local_device', 'auto') != 'cpu');
      await assistantLlm?.dispose();
      assistantLlm = m;
      _llmKey = key;
      llm.local = m;
      status('本地小模型已就绪（${spec.label.split('（').first}，${m.device}）：没有大模型时表达助手用它');
      return true;
    } catch (e) {
      status('本地小模型不可用：${errText(e)}');
      return false;
    }
  }

  /// 没有任何模型时的卡壳提示：通用过渡说法 + 对方问题的译文 + 相关术语。
  String _ruleHint(String reason) {
    final b = StringBuffer();
    b.writeln('先接一句，争取几秒：');
    b.writeln('• That\'s a good question. Let me think about it for a second.');
    b.writeln('• What I mean is ...');
    b.writeln('• The key point here is ...');
    if (reason.contains('一半') || reason.contains('说法')) b.writeln('• In other words, ...');
    final turns = otherTurns();
    if (turns.isNotEmpty) {
      final t = turns.last;
      final zh = t.map((e) => e.trans.isNotEmpty ? e.trans : e.transLive).where((x) => x.isNotEmpty).join(' ');
      if (zh.isNotEmpty) b.writeln('\n${meeting ? '对方在说' : '对方在问'}：${firstLine(zh, max: 120)}');
    }
    final terms = glossary.termsIn('${latestQuestionText()} ${myTextSinceQuestion()}', limit: 6);
    if (terms.isNotEmpty) b.writeln('\n可能用到的术语：${terms.entries.map((e) => '${e.key}（${e.value}）').join('，')}');
    b.write('\n（$noLlmHelp）');
    return b.toString();
  }

  Future<void> _streamHint(List<Msg> msgs, String title) async {
    _hintCancel?.cancel();
    final cancel = CancelToken();
    _hintCancel = cancel;
    final gen = ++_hintGen;
    state.setHint('…', llm.usesLocal('assistant') ? '$title（${assistantLlm?.label ?? '本地小模型'}）' : title);
    final acc = StringBuffer();
    var last = 0.0;
    // 要说的那句排在编号后面（小模型偶尔把译文写在前）
    final cjkSpeech = const {'zh', 'ja', 'ko', 'yue'}.contains(settings.str('general.source_lang', 'en').split('-').first);
    String text() => tidyNumberedPairs(acc.toString(), sentenceIsCjk: cjkSpeech);
    try {
      await for (final d in llm.stream('assistant', msgs, temperature: 0.5, maxTokens: 400, cancel: cancel)) {
        acc.write(d);
        if (gen == _hintGen && now - last > 0.08) {
          last = now;
          state.setHint(text(), title);
        }
      }
    } on LlmError catch (e) {
      if (gen == _hintGen) _showHintError(e.message);
      return;
    }
    if (gen == _hintGen && !cancel.isCancelled) {
      _hintError = false;
      final t = text();
      state.setHint(t, title);
      lastExpression = (t, title);
      session?.logEvent('hint', {'title': title, 'text': t});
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
    faceToFace,
    // 本地识别自动判断语言，换语言不用重新加载；云端识别的语言提示要重新连接
    if (faceToFace && settings.str('asr.backend', 'local') != 'local') [f2fMyLang, f2fOtherLang],
  ]);

  AsrEngine _createEngine(bool demo) {
    if (demo) {
      final script = faceToFace ? demoFaceToFace : (meeting ? demoMeeting : demoInterview);
      return SimulateEngine(script, speed: demoSpeed, clock: () => sessionTime);
    }
    final backend = settings.str('asr.backend', 'local');
    // 面对面翻译：两种语言都要听，识别自动判断语言
    final src = faceToFace ? 'auto' : settings.str('general.source_lang', 'en');
    switch (backend) {
      case 'dashscope':
        return DashScopeEngine(
          apiKey: settings.str('asr.dashscope.api_key'),
          model: settings.str('asr.dashscope.model', 'paraformer-realtime-v2'),
          url: settings.str('asr.dashscope.ws_url', 'wss://dashscope.aliyuncs.com/api-ws/v1/inference'),
          languageHints: faceToFace ? [f2fMyLang, f2fOtherLang] : [src],
          vocabularyId: settings.str('asr.dashscope.vocabulary_id'),
          maxSentenceSilenceMs: (settings.number('vad.silence_end_s', 0.6) * 1000).round().clamp(200, 6000),
        );
      case 'openai_compat':
        return OpenAiAsrEngine(
          baseUrl: settings.str('asr.openai_compat.base_url'),
          apiKey: settings.str('asr.openai_compat.api_key'),
          model: settings.str('asr.openai_compat.model'),
          language: faceToFace ? '' : src,
          prompt: asrPrompt(glossary.terms, me: false, meeting: meeting),
          silenceEnd: settings.number('vad.silence_end_s', 0.6),
          maxSegment: settings.number('vad.max_segment_s', 12),
        );
      default:
        final spec = _asrSpec;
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
            nativeLog: NativeLog.path,
          ),
          label: '本地 ${spec.label.split('（').first}',
        );
    }
  }

  /// 面对面翻译要同时听中文和外语，本地识别固定用 SenseVoice（自动判断中、英、日、韩、粤语）。
  ModelSpec? get _asrSpec =>
      faceToFace ? modelById('sensevoice') : modelById(settings.str('asr.local.model', phone ? 'sensevoice' : 'parakeet-v2'));

  /// 本地识别模型没下载、或文件不完整（没下完、下到了错误网页）时，删掉坏文件重新下载。
  Future<void> _ensureAsrModel() async {
    if (settings.str('asr.backend', 'local') != 'local') return;
    final spec = _asrSpec;
    if (spec == null) return;
    final store = ModelStore(paths.models);
    final bad = store.problems(spec);
    if (bad.isEmpty) return;
    if (store.anyFile(spec) && bad.any((x) => !x.startsWith('缺少'))) {
      status('识别模型文件有问题（${bad.join('；')}），自动重新下载…');
    }
    status('正在下载识别模型 ${spec.label}（${spec.sizeText}）…');
    await ModelDownloader(store, mirrors: ModelDownloader.mirrorList(settings.str('models.mirror')))
        .download(spec, (p) => _progress('下载识别模型', p));
    final after = store.problems(spec);
    if (after.isNotEmpty) throw Exception('识别模型下载后检查不通过：${after.join('；')}');
  }

  /// 加载识别模型；失败时检查模型文件，有坏的就删掉重下再试一次，还不行就给出具体原因和办法。
  Future<AsrEngine> _prepareEngine(bool demo) async {
    final e = _createEngine(demo);
    try {
      await e.prepare(status);
      return e;
    } on AsrLoadError catch (err) {
      await e.dispose();
      final spec = _asrSpec;
      logError('识别模型加载失败', [err.message, if (err.native.isNotEmpty) '底层原因：${err.native}', ...err.files]);
      if (demo || spec == null || err.stage == 'library') throw Exception(_asrLoadHelp(err, spec));
      final store = ModelStore(paths.models);
      final bad = store.problems(spec);
      if (bad.isEmpty) throw Exception(_asrLoadHelp(err, spec));
      status('识别模型文件有问题（${bad.join('；')}），自动删除并重新下载…');
      store.removeBad(spec);
      await _ensureAsrModel();
      final e2 = _createEngine(demo);
      try {
        await e2.prepare(status);
        status('识别模型已重新下载并加载成功');
        return e2;
      } on AsrLoadError catch (err2) {
        await e2.dispose();
        throw Exception(_asrLoadHelp(err2, spec));
      }
    }
  }

  String _asrLoadHelp(AsrLoadError err, ModelSpec? spec) {
    final name = spec?.label.split('（').first ?? '本地识别';
    final why = err.native.isNotEmpty ? '底层原因：${err.native}。' : '';
    if (err.stage == 'library') {
      return '本地识别运行库加载失败：${err.message}。$why请重新安装 InterviewMate（安装包或完整解压便携版），或在 设置 → 语音识别 改用云端识别。';
    }
    final low = err.native.toLowerCase();
    String hint;
    if (low.contains('does not exist') || low.contains('not exist')) {
      hint = '程序读不到模型文件（文件被安全软件拦截、或者模型文件夹路径有问题）。可以在 设置 → 模型 把模型文件夹改到英文路径（例如 D:\\IMModels）再试';
    } else if (low.contains('bad_alloc') || low.contains('memory') || low.contains('allocate')) {
      hint = '内存不够，请关掉其他占内存的程序，或在 设置 → 语音识别 换成更小的 SenseVoice';
    } else {
      hint = '模型文件检查是完整的。可以在“模型”页删除 $name 后重新下载，或在 设置 → 语音识别 换成 SenseVoice（体积小、中英都能识别），也可以改用云端识别';
    }
    return '$name 加载失败。$why$hint。详细情况已写入 logs/interviewmate.log';
  }

  /// 把多行诊断写进运行记录（不显示在状态栏）。
  void logError(String title, List<String> lines) {
    final line = '[${clockText(DateTime.now())}] $title：${lines.join(' | ')}';
    logLines.add(line);
    if (!_logCtl.isClosed) _logCtl.add(line);
  }

  /// 卸载识别模型（下次开始时重新加载）。
  Future<void> unloadEngine() async {
    if (running || starting) return;
    await engine?.dispose();
    engine = null;
    _engineKey = '';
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
        engine = await _prepareEngine(demo);
        _engineKey = demo ? '' : key;
      }
      // 本地翻译模型：已下载就先加载（加载较快）；没下载就在后台下载，不耽误开始
      final spec = modelById(settings.str('translation.local_model', 'hy-mt3-1.8b-q4'));
      final mtReady = ensureMt();
      if (spec != null && ModelStore(paths.models).installed(spec)) {
        await mtReady;
      }
      // 没配置大模型：翻译模型好了之后再在后台准备本地小模型（表达助手、模拟面试用）
      if (!demo && !faceToFace && !llm.ready('assistant') && llm.localAllowed('assistant')) {
        unawaited(mtReady.then((_) => ensureLocalLlm(download: settings.flag('llm.local_auto_download'))));
      }
    } catch (e) {
      await engine?.dispose();
      engine = null;
      starting = false;
      state.starting = false;
      status('启动失败：${errText(e)}');
      return false;
    }
    _startCapture(mock: mock, demo: demo);
    onReady?.call();
    return true;
  }

  void _startCapture({required bool mock, required bool demo}) {
    if (faceToFace) {
      // 上次停止后打字、点常用句加的句子留着，算进这次的记录
      final keep = [for (final e in state.entries) if (e.id >= _idleFrom && e.isFinal) e];
      state.clearAll();
      for (final e in keep) {
        state.putEntry(e);
      }
    } else {
      state.clearAll();
      _nextId = 1;
      _spoken.clear();
    }
    openEntry.clear();
    voice.clear();
    selectedTurn = null;
    pendingTurn = false;
    meTurnWords = 0;
    lastAnswer = ('', '');
    mtQueue?.clear();
    session = SessionWriter(
      paths.sessions,
      mock: mock,
      meeting: meeting,
      phone: phone,
      f2f: faceToFace,
      langs: faceToFace ? '$f2fMyLang<>$f2fOtherLang' : '${settings.str('general.source_lang', 'en')}>$_target',
    );
    for (final e in state.entries) {
      session!.logEntry(e);
    }
    session!.title = nextTitle.isNotEmpty ? nextTitle : (meeting && !mock ? settings.str('meeting.topic').trim() : '');
    session!.extraMeta.addAll(nextMeta);
    nextTitle = '';
    nextMeta = {};
    session!.writeMeta();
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
    session!.logEvent('start', {'mock': mock, 'f2f': faceToFace, 'asr': engine!.name, 'device': engine!.device});
    status('已开始${mock ? '模拟面试' : (faceToFace ? '面对面翻译' : '')}（${engine!.name}），记录保存在 ${session!.folder}');
    _flagsChanged();
    clearErrors();
    final tips = weak.top(3);
    if (tips.isNotEmpty && !mock && !meeting && !phone && !faceToFace) {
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
    _idleFrom = _nextId;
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
    try {
      await _autoReview(s, entries, mockQa);
    } finally {
      try {
        onSessionFinished?.call(SessionInfo(s.folder, s.started, s.meta));
      } catch (e) {
        status('联动出错：${errText(e)}');
      }
    }
  }

  Future<void> _autoReview(SessionWriter s, List<Entry> entries, List<Map<String, dynamic>> mockQa) async {
    final nOther = entries.where((e) => e.isFinal && e.speaker == Speaker.other).length;
    final nMe = entries.where((e) => e.isFinal && e.speaker == Speaker.me).length;
    // 面对面翻译是日常对话，不自动写纪要（记录页可以手动生成）
    if (_quitting || s.f2f || !settings.flag('general.auto_review', true) || nOther < 2) return;
    if (!phone && !meeting && nMe < 1) return;
    if (!llm.ready('answer')) {
      status('没有配置大模型，跳过${meeting || phone ? '纪要' : '复盘'}');
      return;
    }
    try {
      await writeReview(SessionInfo(s.folder, s.started, s.meta), entries: entries, mockQa: mockQa);
    } catch (_) {
      // writeReview 已经在状态栏说明了原因
    }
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
      final msgs = s.f2f || (s.phone && !es.any((e) => e.speaker == Speaker.me))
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

  /// 手动加一句（手机上打字记录、面对面翻译的常用句、测试用）。面对面翻译没开始收音时也可以加。
  Entry? addTyped(String ch, String text) {
    if ((!running && !faceToFace) || text.trim().isEmpty) return null;
    final t = running ? sessionTime : 0.0;
    final e = _newEntry(ch, t, t, text: text.trim(), isFinal: true, source: 'typed');
    session?.logEntry(e);
    if (faceToFace && !running && mtQueue == null && !llm.ready('translate')) {
      // 还没开始：本地翻译模型没加载时先加载（已下载才加载，不自动下载）
      unawaited(ensureMt(download: false, force: true).then((_) => translateFinal(e)));
    } else {
      translateFinal(e);
    }
    state.touch(e);
    return e;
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
    llm.local = null;
    await assistantLlm?.dispose();
    assistantLlm = null;
    await _logCtl.close();
    await flags.close();
  }
}
