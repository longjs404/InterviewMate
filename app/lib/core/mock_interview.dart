import 'dart:async';

import '../llm/llm.dart';
import 'controller.dart';
import 'prompts.dart';
import 'util.dart';

enum MockState { idle, thinking, speaking, waiting, feedback }

/// 模拟面试：AI 面试官提问（语音朗读）→ 我回答 → 即时反馈 → 追问 → 结束后复盘并更新短板。
class MockInterview {
  MockInterview(this.ctl);

  final Controller ctl;
  MockState state = MockState.idle;
  final List<Msg> history = [];
  final List<Map<String, dynamic>> qa = [];
  int qCount = 0;
  String currentQ = '';
  String system = '';
  (String, bool)? _pendingNext;
  Timer? _delay;
  int _answerStartIdx = 0;
  int _gen = 0;

  bool get active => state != MockState.idle;

  void cancelTimers() {
    _delay?.cancel();
    _delay = null;
    _gen++;
    ctl.tts?.stop();
  }

  Future<void> toggle() => active ? stop() : start();

  Future<void> start() async {
    if (ctl.running) await ctl.stop();
    history.clear();
    qa.clear();
    qCount = 0;
    state = MockState.thinking;
    final ok = await ctl.start(mock: true, onReady: _begin);
    if (!ok) state = MockState.idle;
  }

  Future<void> stop() async {
    cancelTimers();
    state = MockState.idle;
    await ctl.stop();
  }

  Future<void> _begin() async {
    system = mockSystem(ctl.settings, await ctl.background());
    ctl.state.setAnswer('AI 面试官正在准备第一个问题…', '模拟面试');
    ctl.flagsChanged();
    await _request(null, false);
  }

  Future<void> _request(String? answer, bool finished) async {
    state = MockState.thinking;
    final gen = ++_gen;
    final msgs = mockTurnMessages(system, history, answer, finished: finished);
    try {
      if (!await ctl.prepareAssistantLlm()) throw LlmError(ctl.noLlmHelp);
      final raw = await ctl.llm.complete('assistant', msgs, temperature: 0.6, maxTokens: 700);
      final data = extractJsonObject(raw) ?? {'feedback': null, 'next_question': raw.trim()};
      if (gen != _gen || !active) return;
      _onTurn(answer, data, finished);
    } on LlmError catch (e) {
      _onFail(e.message);
    } catch (e) {
      _onFail('$e');
    }
  }

  void _onFail(String msg) {
    if (!active) return;
    ctl.state.setAnswer('模拟面试出错：$msg\n按“下一题”重试。', '模拟面试');
    state = MockState.waiting;
  }

  void _onTurn(String? answer, Map<String, dynamic> data, bool finished) {
    final fb = data['feedback'] is Map ? asMap(data['feedback']) : null;
    final q = asStr(data['next_question']).trim();
    if (answer == null) {
      history.add(usr('The interview starts now.'));
    } else {
      qa.add({'question': currentQ, 'answer': answer, 'feedback': fb});
      history.add(usr("Candidate's answer: $answer"));
      ctl.session?.logEvent('mock_feedback', {'question': currentQ, 'answer': answer, 'feedback': fb});
    }
    history.add(asst(q));
    if (fb != null && ctl.settings.flag('mock.feedback_each_turn', true)) {
      ctl.state.setAnswer(formatFeedback(fb), '模拟面试 · 第 $qCount 题反馈');
      state = MockState.feedback;
      _pendingNext = (q, finished);
      _delay?.cancel();
      _delay = Timer(Duration(milliseconds: (ctl.settings.number('mock.next_delay_s', 6) * 1000).round()), _askPending);
    } else {
      _ask(q, finished);
    }
  }

  void _askPending() {
    final p = _pendingNext;
    if (state == MockState.feedback && p != null) {
      _pendingNext = null;
      _ask(p.$1, p.$2);
    }
  }

  Future<void> _speak(String q) async {
    final tts = ctl.tts;
    if (tts == null || !ctl.settings.flag('mock.speak_questions', true)) return;
    try {
      await tts.speak(q, lang: ctl.settings.str('general.source_lang', 'en'), rate: ctl.settings.number('mock.tts_rate', 0.45));
    } catch (_) {}
  }

  Future<void> _ask(String q, bool finished) async {
    if (q.isEmpty) q = 'Could you tell me more about your research?';
    final gen = _gen;
    if (finished) {
      ctl.state.setAnswer('$q\n\n模拟面试结束，正在生成复盘…', '模拟面试');
      await _speak(q);
      if (gen == _gen && active) await stop();
      return;
    }
    qCount++;
    currentQ = q;
    if (ctl.settings.flag('mock.show_question_text', true)) ctl.addMockQuestion(q);
    ctl.meTurnWords = 0;
    ctl.flagsChanged();
    if (ctl.settings.flag('mock.feedback_each_turn', true)) {
      ctl.state.setAnswer('请用英文回答。说完后停顿几秒，或按“下一题”。', '模拟面试 · 第 $qCount 题');
    }
    state = MockState.speaking;
    await _speak(q);
    if (gen != _gen || state != MockState.speaking) return;
    state = MockState.waiting;
    ctl.voiceActivity('me', false);
    _answerStartIdx = ctl.state.entries.length;
  }

  String _myAnswer() => ctl.state.entries
      .skip(_answerStartIdx.clamp(0, ctl.state.entries.length))
      .where((e) => e.speaker == 'me' && e.isFinal)
      .map((e) => e.text)
      .join(' ');

  void tick(double now, bool meBusy) {
    if (state != MockState.waiting) return;
    final ans = _myAnswer();
    final endS = ctl.settings.number('mock.answer_end_silence_s', 3.5);
    final last = ctl.voice['me']?.last ?? 0;
    if (wordCount(ans) >= 5 && !meBusy && now - last >= endS) finishAnswer();
  }

  void next() {
    if (state == MockState.feedback) {
      _delay?.cancel();
      _askPending();
    } else if (state == MockState.waiting) {
      finishAnswer();
    }
  }

  void finishAnswer() {
    if (state != MockState.waiting) return;
    final ans = _myAnswer();
    final finished = qCount >= ctl.settings.integer('mock.num_questions', 8);
    ctl.state.setAnswer('正在评估你的回答…', '模拟面试');
    if (qCount == 0) {
      _request(null, false); // 首题请求失败后重试
    } else {
      _request(ans, finished);
    }
  }
}
