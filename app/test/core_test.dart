import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:interviewmate/audio/vad.dart';
import 'package:interviewmate/audio/wav.dart';
import 'package:interviewmate/core/controller.dart';
import 'package:interviewmate/core/glossary.dart';
import 'package:interviewmate/core/knowledge.dart';
import 'package:interviewmate/core/live_state.dart';
import 'package:interviewmate/core/paths.dart';
import 'package:interviewmate/core/prompts.dart';
import 'package:interviewmate/core/session_store.dart';
import 'package:interviewmate/core/settings.dart';
import 'package:interviewmate/core/util.dart';
import 'package:interviewmate/llm/llm.dart';
import 'package:interviewmate/mt/local_mt.dart';

import 'fake_llm.dart';

class _Events extends SegmentListener {
  final List<String> log = [];
  final List<(double, double)> segs = [];

  @override
  void onActivity(bool active) => log.add('act:$active');

  @override
  void onSegmentEnd(Float32List audio, double t0, double t1) => segs.add((t0, t1));
}

Float32List tone(double secs, double amp) {
  final n = (secs * sampleRate).round();
  final r = Random(1);
  return Float32List.fromList([for (var i = 0; i < n; i++) amp * sin(2 * pi * 220 * i / sampleRate) + 0.001 * (r.nextDouble() - 0.5)]);
}

void main() {
  group('文本工具', () {
    test('fixPunct 把中文里的半角标点改成全角', () {
      expect(fixPunct('你好, 世界 ? 是的'), '你好，世界？是的');
      expect(fixPunct('Hello, world'), 'Hello, world');
    });

    test('extractJsonObject 容忍代码块', () {
      expect(extractJsonObject('```json\n{"a": 1}\n```')?['a'], 1);
      expect(extractJsonObject('前面 {"b": [1,2]} 后面')?['b'], [1, 2]);
      expect(extractJsonObject('没有'), isNull);
    });

    test('设置按点号读写并能保存', () async {
      final dir = await Directory.systemTemp.createTemp('im_settings');
      final s = Settings('${dir.path}/settings.json');
      await s.load();
      expect(s.str('lan.token').length, 6);
      s.set('llm.providers.deepseek.api_key', 'k');
      await s.save();
      final s2 = Settings('${dir.path}/settings.json');
      await s2.load();
      expect(s2.str('llm.providers.deepseek.api_key'), 'k');
      expect(s2.integer('lan.port'), 8796);
    });
  });

  group('术语表', () {
    test('读原版 glossary.yaml，最长的术语优先', () {
      final g = Glossary.parse(File('assets/glossary.yaml').readAsStringSync());
      expect(g.terms['permafrost'], '多年冻土');
      final t = g.termsIn('Permafrost thaw changes the active layer thickness quickly.');
      expect(t.containsKey('permafrost'), isTrue);
      expect(t.containsKey('active layer thickness'), isTrue);
      expect(t.containsKey('active layer'), isFalse);
      final sp = g.spans('the active layer and glaciers');
      expect(sp.length, 2);
      expect(Glossary.parse(Glossary.toYaml(g.terms)).terms.length, g.terms.length);
    });
  });

  group('提示词', () {
    test('自动回答要求无问题时输出 [NONE]', () {
      final s = Settings.memory();
      final m = answerMessages(PromptCtx.of(s), 'bg', ['INTERVIEWER: hi'], 'hi', auto: true);
      expect(m.last['content'], contains('[NONE]'));
      expect(m.first['content'], contains('【问题】'));
    });

    test('会议模式用会议的标签', () {
      final s = Settings.memory()..set('general.mode', 'meeting');
      final c = PromptCtx.of(s);
      expect(c.otherLabel, 'SPEAKER');
      final m = answerMessages(c, 'bg', [], 'x', auto: false);
      expect(m.first['content'], contains('meeting assistant'));
      expect(reviewMessages(c, 'bg', 't', mock: false).first['content'], contains('会议概要'));
    });

    test('Hy-MT 提示词带术语和上文', () {
      final p = hyMtPrompt('The active layer thaws.', 'zh', terms: {'active layer': '活动层'}, context: ['Previous line.']);
      expect(p, contains('参考上面的信息'));
      expect(p, contains('active layer 翻译成 活动层'));
      expect(hyMtPrompt('Hello', 'zh'), startsWith('将以下文本翻译为中文'));
      expect(hyMtPrompt('你好', 'en'), contains('英语'));
      expect(hyMtPrompt('Bonjour', 'de'), contains('Translate the following segment into German'));
    });
  });

  group('音频', () {
    test('WAV 读写往返', () async {
      final dir = await Directory.systemTemp.createTemp('im_wav');
      final w = WavWriter('${dir.path}/a.wav');
      final x = tone(0.5, 0.3);
      w.write(x);
      w.close();
      final y = readWav('${dir.path}/a.wav');
      expect(y.length, x.length);
      expect((y[100] - x[100]).abs() < 0.001, isTrue);
    });

    test('能量 VAD 分出一段话', () {
      final ev = _Events();
      final seg = EnergySegmenter(ev);
      for (final part in [tone(1.0, 0.0005), tone(1.5, 0.2), tone(1.5, 0.0005)]) {
        for (var i = 0; i < part.length; i += 1600) {
          seg.process(Float32List.sublistView(part, i, min(i + 1600, part.length)));
        }
      }
      expect(ev.segs.length, 1);
      expect(ev.segs.first.$1, closeTo(0.8, 0.15)); // 含 0.3 秒预录
      expect(ev.segs.first.$2, closeTo(2.7, 0.15));
      expect(ev.log, ['act:true', 'act:false']);
    });
  });

  group('大模型', () {
    late FakeLlm fake;
    setUp(() async {
      fake = FakeLlm();
      await fake.start();
    });
    tearDown(() => fake.close());

    LlmService svc() {
      final s = Settings.memory()
        ..set('llm.answer_provider', 'custom1')
        ..set('llm.translate_provider', 'custom1')
        ..set('llm.providers.custom1', {'api_key': 'x', 'base_url': fake.baseUrl, 'model': 'm'});
      return LlmService(s);
    }

    test('流式回复拼起来完整', () async {
      final r = await svc().complete('answer', [sys('real-time interview coach'), usr('TARGET:\nWhat?\n\nAnswer')]);
      expect(r, contains('【问题】'));
      expect(fake.requests.single['stream'], isTrue);
    });

    test('服务商出错时报中文错误', () async {
      fake.failNext = 1;
      expect(() => svc().complete('answer', [usr('hi')]), throwsA(isA<LlmError>().having((e) => e.message, 'msg', contains('500'))));
    });

    test('取消后安静结束', () async {
      final c = CancelToken();
      final got = <String>[];
      await for (final d in svc().stream('answer', [sys('real-time interview coach'), usr('TARGET:\nWhat?\n\nx')], cancel: c)) {
        got.add(d);
        c.cancel();
      }
      expect(got.length, 1);
    });
  });

  group('本地翻译队列', () {
    test('整句优先，临时结果只保留最新', () async {
      final calls = <String>[];
      final results = <String>[];
      final gate = Completer<void>();
      final q = MtQueue((p, {required live}) async {
        calls.add(p);
        if (calls.length == 1) await gate.future;
        return 'T($p)';
      }, (k, id, t) => results.add('$k:$id:$t'));
      q.submitLive('interviewer', 1, 'a');
      await Future<void>.delayed(Duration.zero);
      q.submitLive('interviewer', 1, 'ab');
      q.submitLive('interviewer', 1, 'abc');
      q.submitFinal(2, 'final2');
      gate.complete();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(calls, ['a', 'final2', 'abc']);
      expect(results.first, 'live:1:T(a)');
    });
  });

  group('知识库与短板', () {
    test('读取 md/txt，合并短板', () async {
      final dir = await Directory.systemTemp.createTemp('im_kb');
      File('${dir.path}/cv.md').writeAsStringSync('I study permafrost.');
      File('${dir.path}/README.txt').writeAsStringSync('ignored');
      final kb = KnowledgeBase(dir.path);
      final t = await kb.text();
      expect(t, contains('permafrost'));
      expect(t, isNot(contains('ignored')));
      final w = WeaknessStore('${dir.path}/w.json');
      w.merge([
        {'key': 'a', 'tip': 't1'},
      ]);
      w.merge([
        {'key': 'a', 'tip': 't2'},
        {'key': 'b', 'tip': 'x'},
      ]);
      expect(w.top().first['key'], 'a');
      expect(w.top().first['count'], 2);
      expect(WeaknessStore('${dir.path}/w.json').items.length, 2);
    });
  });

  group('完整流程（演示脚本 + 假大模型）', () {
    late FakeLlm fake;
    setUp(() async {
      fake = FakeLlm();
      await fake.start();
    });
    tearDown(() => fake.close());

    test('识别、翻译、自动回答、卡壳提示、保存记录、复盘', () async {
      final dir = await Directory.systemTemp.createTemp('im_flow');
      final paths = AppPaths(dir.path)..ensure();
      File(paths.glossary).writeAsStringSync(File('assets/glossary.yaml').readAsStringSync());
      final s = Settings.memory()
        ..set('llm.answer_provider', 'custom1')
        ..set('llm.translate_provider', 'custom1')
        ..set('llm.providers.custom1', {'api_key': 'x', 'base_url': fake.baseUrl, 'model': 'm'})
        ..set('translation.live_engine', 'off')
        ..set('features.turn_gap_s', 0.3)
        ..set('features.long_pause_s', 0.8)
        ..set('features.hint_cooldown_s', 0.5);
      final state = LiveState();
      final ctl = Controller(settings: s, paths: paths, state: state, llm: LlmService(s))..demoSpeed = 4;
      final ok = await ctl.start(demo: true);
      expect(ok, isTrue);
      await Future<void>.delayed(const Duration(seconds: 15));
      final finals = state.entries.where((e) => e.isFinal).toList();
      expect(finals.length, 6);
      final others = finals.where((e) => e.speaker == Speaker.other).toList();
      expect(others.every((e) => e.trans.startsWith('译文')), isTrue, reason: others.map((e) => e.trans).join('|'));
      expect(state.answerText, contains('【问题】'));
      expect(state.hintTitle, startsWith('卡壳提示'));
      await ctl.stop();
      final sessions = SessionStore(paths.sessions).list();
      expect(sessions.length, 1);
      final info = sessions.first;
      expect(info.entries().length, 6);
      expect(info.file('transcript.md').readAsStringSync(), contains('面试官'));
      expect(info.review(), contains('总体评价'));
      expect(ctl.weak.items.first['key'], 'filler_words');
      await ctl.shutdown();
    }, timeout: const Timeout(Duration(seconds: 60)));
  });
}
