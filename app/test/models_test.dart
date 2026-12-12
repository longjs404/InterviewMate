// 真实模型测试：识别（sherpa-onnx）和本地翻译（llama.cpp 跑 Hy-MT3）。
// 只有设置了下面的环境变量才跑（CI 的“模型实测”一步会设置）：
//   IM_MODELS_DIR   模型文件夹，结构和应用里一样：<模型编号>/<文件>
//   IM_TEST_WAVS    测试音频文件夹：en.wav（英语）、zh.wav（普通话）
//   SHERPA_ONNX_LIB Linux 上 sherpa_onnx_linux 包里放 libsherpa-onnx-c-api.so 的文件夹
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:interviewmate/audio/wav.dart';
import 'package:interviewmate/core/controller.dart';
import 'package:interviewmate/core/live_state.dart';
import 'package:interviewmate/core/paths.dart';
import 'package:interviewmate/core/prompts.dart';
import 'package:interviewmate/core/settings.dart';
import 'package:interviewmate/llm/llm.dart';
import 'package:interviewmate/llm/local_llm.dart';
import 'package:interviewmate/models/catalog.dart';
import 'package:path/path.dart' as p;

final _models = Platform.environment['IM_MODELS_DIR'];
final _wavs = Platform.environment['IM_TEST_WAVS'];

bool _has(String id) {
  final dir = _models, m = modelById(id);
  return dir != null && m != null && ModelStore(dir).installed(m);
}

String? _skip(List<String> ids, String wav) {
  final wavs = _wavs;
  if (_models == null || wavs == null) return '没有设置 IM_MODELS_DIR / IM_TEST_WAVS';
  for (final id in ids) {
    if (!_has(id)) return '没有模型 $id';
  }
  if (!File(p.join(wavs, wav)).existsSync()) return '没有测试音频 $wav';
  return null;
}

/// 跑一次会话：WAV 当作对方的声音，返回对方说的整句（含译文）。
Future<(List<Entry>, Controller)> _session({required String asr, required String source, required String target, required String wav, String? mt}) async {
  final dir = await Directory.systemTemp.createTemp('im_models');
  final paths = AppPaths(dir.path, modelsOverride: _models)..ensure();
  File(paths.vadModel).writeAsBytesSync(File('assets/models/silero_vad.onnx').readAsBytesSync());
  final s = Settings.memory()
    ..set('asr.backend', 'local')
    ..set('asr.local.model', asr)
    ..set('general.source_lang', source)
    ..set('general.target_lang', target)
    ..set('translation.live_engine', mt == null ? 'off' : 'local')
    ..set('translation.final_engine', mt == null ? 'llm' : 'local')
    ..set('translation.local_model', mt ?? 'hy-mt3-1.8b-q4')
    ..set('translation.local_device', 'cpu')
    ..set('general.auto_review', false)
    ..set('features.auto_answer', false)
    ..set('features.assistant_auto', false)
    ..set('audio.record', false);
  final state = LiveState();
  final path = p.join(_wavs!, wav);
  final ctl = Controller(settings: s, paths: paths, state: state, llm: LlmService(s))..testWavs = {Speaker.other: path};
  final logs = <String>[];
  final sub = ctl.logStream.listen(logs.add);
  final sw = Stopwatch()..start();
  final started = await ctl.start();
  await Future<void>.delayed(const Duration(milliseconds: 50));
  expect(started, isTrue, reason: logs.join('\n'));
  final startS = sw.elapsedMilliseconds / 1000;
  final secs = readWav(path).length / sampleRate;
  await Future<void>.delayed(Duration(milliseconds: (secs * 1000).round() + 2500));
  bool pending() => state.entries.any((e) => e.speaker == Speaker.other && (!e.isFinal || (mt != null && !e.transDone)));
  final deadline = DateTime.now().add(const Duration(seconds: 120));
  while (DateTime.now().isBefore(deadline) && (state.entries.isEmpty || pending())) {
    await Future<void>.delayed(const Duration(milliseconds: 300));
  }
  final doneS = sw.elapsedMilliseconds / 1000;
  final out = [for (final e in state.entries) if (e.speaker == Speaker.other && e.isFinal) e];
  // ignore: avoid_print
  print('[$asr${mt == null ? '' : ' + $mt'}] 启动 ${startS.toStringAsFixed(1)} s，音频 ${secs.toStringAsFixed(1)} s，'
      '放完后 ${(doneS - startS - secs).toStringAsFixed(1)} s 出完结果；识别 ${ctl.engine?.device}；翻译 ${ctl.mt?.device ?? '-'}');
  for (final e in out) {
    // ignore: avoid_print
    print('  ${e.text}\n  → ${e.trans}${e.transLive.isNotEmpty ? '（即时：${e.transLive}）' : ''}');
  }
  await ctl.stop();
  await sub.cancel();
  return (out, ctl);
}

String _joined(List<Entry> xs) => xs.map((e) => e.text).join(' ');

void main() {
  test('下载好的真实模型文件通过完整性检查（长度、文件头、词表格式）', () {
    for (final id in ['sensevoice', 'parakeet-v2', 'hy-mt3-1.8b-q4']) {
      final m = modelById(id)!;
      final probs = ModelStore(_models!).problems(m);
      expect(probs, isEmpty, reason: '$id: $probs');
    }
  }, skip: _models == null ? '没有设置 IM_MODELS_DIR' : null);

  test('SenseVoice 识别普通话', () async {
    final (out, ctl) = await _session(asr: 'sensevoice', source: 'zh', target: 'en', wav: 'zh.wav');
    expect(_joined(out), contains('开放时间'));
    await ctl.shutdown();
  }, skip: _skip(['sensevoice'], 'zh.wav'), timeout: const Timeout(Duration(minutes: 3)));

  test('SenseVoice 识别英语', () async {
    final (out, ctl) = await _session(asr: 'sensevoice', source: 'en', target: 'zh', wav: 'en.wav');
    // 原句：The tribal chieftain called for the boy and presented him with 50 pieces of gold.
    expect(_joined(out).toLowerCase(), allOf(contains('chief'), contains('boy'), contains('presented')));
    // 全大写的结果要改成正常大小写
    expect(_joined(out), startsWith('The '));
    await ctl.shutdown();
  }, skip: _skip(['sensevoice'], 'en.wav'), timeout: const Timeout(Duration(minutes: 3)));

  test('Parakeet 识别英语 + Hy-MT3 译成中文', () async {
    final (out, ctl) = await _session(asr: 'parakeet-v2', source: 'en', target: 'zh', wav: 'en.wav', mt: 'hy-mt3-1.8b-q4');
    expect(_joined(out).toLowerCase(), allOf(contains('tribal'), contains('boy'), contains('gold')));
    expect(out.map((e) => e.trans).join(), matches(RegExp(r'[一-鿿]')));
    await ctl.shutdown();
  }, skip: _skip(['parakeet-v2', 'hy-mt3-1.8b-q4'], 'en.wav'), timeout: const Timeout(Duration(minutes: 5)));

  test('SenseVoice 识别普通话 + Hy-MT3 译成英语', () async {
    final (out, ctl) = await _session(asr: 'sensevoice', source: 'zh', target: 'en', wav: 'zh.wav', mt: 'hy-mt3-1.8b-q4');
    expect(out.map((e) => e.trans).join(), matches(RegExp('[A-Za-z]{3,}')));
    await ctl.shutdown();
  }, skip: _skip(['sensevoice', 'hy-mt3-1.8b-q4'], 'zh.wav'), timeout: const Timeout(Duration(minutes: 5)));

  test('本地小模型 Qwen3.5 2B（llama.cpp 支持 qwen35 结构）：没有大模型时给出英文提示', () async {
    final m = modelById('qwen3.5-2b-q4')!;
    final llm = LocalLlm();
    final sw = Stopwatch()..start();
    await llm.load(ModelStore(_models!).file(m, m.files.first.name), gpu: false);
    final loadS = sw.elapsedMilliseconds / 1000;
    sw.reset();
    final buf = StringBuffer();
    await for (final d in llm.chat([
      {'role': 'system', 'content': 'You help a non-native speaker in a job interview. Reply in English only, at most two short sentences.'},
      {'role': 'user', 'content': 'The interviewer asked: "Why do you want to work on glacier hydrology?" I am stuck. Give me one sentence to start my answer.'},
    ], maxTokens: 60, temperature: 0.3)) {
      buf.write(d);
    }
    // ignore: avoid_print
    print('[qwen3.5-2b] 加载 ${loadS.toStringAsFixed(1)} s，生成 ${(sw.elapsedMilliseconds / 1000).toStringAsFixed(1)} s：$buf');
    expect(buf.toString(), matches(RegExp('[A-Za-z]{3,}')));
    expect(buf.toString(), isNot(contains('<think>')));
    // 服务接入：没配置大模型时表达助手改用它
    final s = Settings.memory();
    final svc = LlmService(s)..local = llm;
    expect(svc.ready('assistant'), isFalse);
    expect(svc.usesLocal('assistant'), isTrue);
    expect(svc.usesLocal('answer'), isFalse);
    final r = await svc.complete('assistant', [
      {'role': 'user', 'content': 'Translate to English: 这个方法更稳健'},
    ], maxTokens: 30);
    expect(r, matches(RegExp('[A-Za-z]{3,}')));
    // 卡壳提示（本地小模型用的短提示词）：照格式给出英文接着说的话
    sw.reset();
    final hint = await svc.complete(
      'assistant',
      stallHintMessagesLocal(
        PromptCtx.of(s),
        'How do you correct the precipitation input for high mountain basins?',
        'We mainly use gauge observations and the',
        '话说到一半停住了',
      ),
      maxTokens: 300,
      temperature: 0.5,
    );
    // ignore: avoid_print
    print('[qwen3.5-2b] 卡壳提示 ${(sw.elapsedMilliseconds / 1000).toStringAsFixed(1)} s：\n$hint');
    // 应用里显示前会把编号句子和译文排成“英文在前”；第一条编号要是英文接着说的话
    final first = firstNumbered(tidyNumberedPairs(hint));
    expect(first, matches(RegExp('[A-Za-z]{3,}')));
    expect(first, isNot(matches(RegExp(r'[\u4e00-\u9fff]'))));
    await llm.dispose();
  }, skip: _models == null || !_has('qwen3.5-2b-q4') ? '没有模型 qwen3.5-2b-q4' : null, timeout: const Timeout(Duration(minutes: 5)));
}
