import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:interviewmate/core/controller.dart';
import 'package:interviewmate/core/face_to_face.dart';
import 'package:interviewmate/core/live_state.dart';
import 'package:interviewmate/core/paths.dart';
import 'package:interviewmate/core/session_store.dart';
import 'package:interviewmate/core/settings.dart';
import 'package:interviewmate/llm/llm.dart';

import 'fake_llm.dart';

class _FakeTts implements Tts {
  final List<(String, String)> said = [];
  bool mutedWhileSpeaking = true;
  Controller? ctl;

  @override
  Future<void> speak(String text, {required String lang, double rate = 0.5}) async {
    said.add((text, lang));
    if (!(ctl?.micMuted ?? false)) mutedWhileSpeaking = false;
    await Future<void>.delayed(const Duration(milliseconds: 60));
  }

  @override
  Future<void> stop() async {}
}

void main() {
  group('按说的语言分辨谁在说', () {
    test('中文和英文（夹几个英文词的中文算中文）', () {
      expect(whoSays('往前走两个路口然后右转', myLang: 'zh', otherLang: 'en'), Speaker.me);
      expect(whoSays('Could you tell me the way to the station?', myLang: 'zh', otherLang: 'en'), Speaker.other);
      expect(whoSays('我觉得这个 model 不错', myLang: 'zh', otherLang: 'en'), Speaker.me);
      expect(whoSays('I really like 火锅', myLang: 'zh', otherLang: 'en'), Speaker.other);
      expect(whoSays('123', myLang: 'zh', otherLang: 'en', fallback: Speaker.me), Speaker.me);
      expect(whoSays('', myLang: 'zh', otherLang: 'en'), Speaker.other);
    });

    test('日文、韩文、俄文、法文', () {
      expect(whoSays('駅はどこですか', myLang: 'zh', otherLang: 'ja'), Speaker.other);
      expect(whoSays('火车站在哪里', myLang: 'zh', otherLang: 'ja'), Speaker.me);
      expect(whoSays('역이 어디예요?', myLang: 'zh', otherLang: 'ko'), Speaker.other);
      expect(whoSays('Где вокзал?', myLang: 'zh', otherLang: 'ru'), Speaker.other);
      expect(whoSays('Où est la gare ?', myLang: 'zh', otherLang: 'fr'), Speaker.other);
      expect(whoSays('Hello there', myLang: 'en', otherLang: 'ru'), Speaker.me);
      // 中文和粤语都写汉字，分不出来时按 fallback
      expect(whoSays('你好', myLang: 'zh', otherLang: 'yue', fallback: Speaker.other), Speaker.other);
      expect(scriptFamily('Привет, как дела?'), 'cyrillic');
      expect(scriptFamily('こんにちは東京'), 'kana');
    });
  });

  group('面对面翻译', () {
    late FakeLlm fake;
    late Directory dir;

    setUp(() async {
      fake = FakeLlm();
      await fake.start();
      dir = await Directory.systemTemp.createTemp('im_f2f_');
    });

    tearDown(() async {
      await fake.close();
      dir.deleteSync(recursive: true);
    });

    Settings settings() => Settings.memory(mobile: true)
      ..set('llm.answer_provider', 'custom1')
      ..set('llm.translate_provider', 'custom1')
      ..set('llm.providers.custom1', {'api_key': 'x', 'base_url': fake.baseUrl, 'model': 'm'})
      ..set('translation.live_engine', 'off');

    test('自动分说话人、双向翻译、朗读我的译文时暂停收音、手动指定、保存记录', () async {
      final s = settings();
      final paths = AppPaths(dir.path)..ensure();
      final tts = _FakeTts();
      final ctl = Controller(settings: s, paths: paths, state: LiveState(), llm: LlmService(s), phone: true, tts: tts)..demoSpeed = 4;
      tts.ctl = ctl;
      ctl.enterFaceToFace();
      expect(ctl.faceToFace, isTrue);

      // 没开始收音也能点常用句：当作我说的，译成英文
      final first = ctl.f2fSay('你好，很高兴认识你。');
      expect(first, isNotNull);
      await Future<void>.delayed(const Duration(milliseconds: 800));
      expect(first!.speaker, Speaker.me);
      expect(first.trans, '[English] 你好，很高兴认识你。');

      expect(await ctl.start(demo: true), isTrue);
      await Future<void>.delayed(const Duration(seconds: 7));
      final finals = ctl.state.entries.where((e) => e.isFinal).toList();
      expect(finals.length, 5, reason: finals.map((e) => e.text).join(' | '));
      final mine = finals.where((e) => e.speaker == Speaker.me).toList();
      final others = finals.where((e) => e.speaker == Speaker.other).toList();
      expect(mine.length, 3);
      expect(others.length, 2);
      expect(mine.every((e) => e.trans.startsWith('[English]')), isTrue, reason: mine.map((e) => e.trans).join(' | '));
      expect(others.every((e) => e.trans.startsWith('[Simplified Chinese]')), isTrue, reason: others.map((e) => e.trans).join(' | '));
      // 只朗读我的话的译文（英文），朗读时麦克风送静音，读完恢复
      expect(tts.said.length, 3);
      expect(tts.said.every((x) => x.$2 == 'en'), isTrue);
      expect(tts.mutedWhileSpeaking, isTrue);
      expect(ctl.micMuted, isFalse);

      // 手动指定“对方说”：中文也算对方的
      ctl.setF2fSpeaker(Speaker.other);
      ctl.asrPartial(Speaker.other, '这是对方说的中文');
      ctl.asrFinal(Speaker.other, '这是对方说的中文', 20, 21);
      await Future<void>.delayed(const Duration(milliseconds: 500));
      final manual = ctl.state.entries.last;
      expect(manual.speaker, Speaker.other);
      expect(manual.trans, startsWith('[Simplified Chinese]'));
      ctl.setF2fSpeaker('auto');

      await ctl.stop();
      final sessions = SessionStore(paths.sessions).list();
      expect(sessions.length, 1);
      final info = sessions.first;
      expect(info.f2f, isTrue);
      expect(info.kindText, '面对面翻译');
      expect(info.meta['langs'], 'zh<>en');
      expect(info.entries().length, 6);
      expect(info.file('transcript.md').readAsStringSync(), contains('] 对方**'));
      expect(info.hasReview, isFalse);

      // 再开始一次：上次的句子清掉，停止后点的常用句留着
      ctl.f2fSay('谢谢！');
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(await ctl.start(demo: true), isTrue);
      expect(ctl.state.entries.length, 1);
      expect(ctl.state.entries.first.text, '谢谢！');
      await ctl.leaveFaceToFace();
      expect(ctl.faceToFace, isFalse);
      expect(ctl.state.entries, isEmpty);
      await ctl.shutdown();
    }, timeout: const Timeout(Duration(seconds: 60)));

    test('换语言：对方说日语时日文译成中文、我说的中文译成日语', () async {
      final s = settings()
        ..set('f2f.other_lang', 'ja')
        ..set('f2f.tts_me', false);
      final tts = _FakeTts();
      final ctl = Controller(settings: s, paths: AppPaths(dir.path)..ensure(), state: LiveState(), llm: LlmService(s), phone: true, tts: tts);
      ctl.enterFaceToFace();
      expect(await ctl.start(demo: true), isTrue);
      ctl.asrFinal(Speaker.other, '駅はどこですか', 0.1, 1);
      ctl.asrFinal(Speaker.other, '往前走就到了', 1.2, 2);
      await Future<void>.delayed(const Duration(milliseconds: 800));
      final es = ctl.state.entries.where((e) => e.text == '駅はどこですか' || e.text == '往前走就到了').toList();
      expect(es.length, 2);
      expect(es[0].speaker, Speaker.other);
      expect(es[0].trans, startsWith('[Simplified Chinese]'));
      expect(es[1].speaker, Speaker.me);
      expect(es[1].trans, startsWith('[Japanese]'));
      expect(tts.said, isEmpty);
      await ctl.leaveFaceToFace();
      await ctl.shutdown();
    }, timeout: const Timeout(Duration(seconds: 60)));
  });
}
