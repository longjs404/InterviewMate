import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:interviewmate/core/controller.dart';
import 'package:interviewmate/core/live_state.dart';
import 'package:interviewmate/core/paths.dart';
import 'package:interviewmate/core/settings.dart';
import 'package:interviewmate/llm/llm.dart';

class _FakeLocal implements LocalChat {
  int calls = 0;

  @override
  bool get ready => true;

  @override
  String get label => '本地 测试';

  @override
  Stream<String> chat(List<Map<String, String>> messages, {double temperature = 0.5, int maxTokens = 400, CancelToken? cancel}) async* {
    calls++;
    yield 'Let me put it ';
    yield 'this way.';
  }
}

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('im_assist_'));
  tearDown(() => tmp.deleteSync(recursive: true));

  Controller make(Settings s, LlmService llm) =>
      Controller(settings: s, paths: AppPaths(tmp.path)..ensure(), state: LiveState(), llm: llm);

  test('没有大模型也没有本地小模型：卡壳提示给通用说法，中译英说明怎么配置', () async {
    final s = Settings.memory();
    final ctl = make(s, LlmService(s));
    await ctl.fireHint('我主动求助', force: true);
    expect(ctl.state.hintText, contains("That's a good question"));
    expect(ctl.state.hintText, contains('本地小模型'));
    await ctl.express('这个方法在高海拔地区更稳健');
    expect(ctl.state.hintTitle, '错误');
    expect(ctl.state.hintText, contains('没有可用的大模型'));
    await ctl.shutdown();
  });

  test('本地小模型：没配置大模型时表达助手用它；AI 回答默认不用', () async {
    final s = Settings.memory();
    final local = _FakeLocal();
    final llm = LlmService(s)..local = local;
    expect(llm.usesLocal('assistant'), isTrue);
    expect(llm.usesLocal('answer'), isFalse);
    expect(llm.usable('answer'), isFalse);
    final ctl = make(s, llm);
    await ctl.fireHint('我主动求助', force: true);
    expect(ctl.state.hintText, 'Let me put it this way.');
    expect(ctl.lastExpression.$1, 'Let me put it this way.');
    await ctl.express('换个说法');
    expect(ctl.state.hintText, 'Let me put it this way.');
    expect(local.calls, 2);
    await ctl.shutdown();
  });

  test('配置了大模型但连不上：本地小模型兜底', () async {
    final s = Settings.memory()
      ..set('llm.assistant_provider', 'deepseek')
      ..set('llm.providers.deepseek', {'api_key': 'sk-test', 'model': 'deepseek-chat'});
    final local = _FakeLocal();
    final llm = LlmService(s)
      ..local = local
      ..clientFactory = () => MockClient((_) async => http.Response('{"error": {"message": "busy"}}', 503));
    expect(llm.ready('assistant'), isTrue);
    expect(llm.usesLocal('assistant'), isFalse);
    final out = await llm.complete('assistant', [
      {'role': 'user', 'content': 'hi'},
    ]);
    expect(out, 'Let me put it this way.');
    // 不允许本地兜底的用途照常报错
    await expectLater(llm.complete('answer', [
      {'role': 'user', 'content': 'hi'},
    ]), throwsA(isA<LlmError>()));
  });
}
