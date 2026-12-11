import 'dart:async';
import 'dart:io';

import 'package:llamadart/llamadart.dart';

import 'llm.dart';

/// 本地小模型（例如 Qwen3.5 2B GGUF，经 llama.cpp）：没有配置大模型、或大模型连不上时，
/// 给表达助手（卡壳提示、中译英）和模拟面试用。一次只跑一个请求，后来的排队。
class LocalLlm implements LocalChat {
  LocalLlm({this.label = '本地小模型'});

  @override
  String label;
  LlamaEngine? _engine;
  String device = '';
  String path = '';
  Future<void> _tail = Future<void>.value();

  @override
  bool get ready => _engine != null;

  Future<void> load(String modelPath, {bool gpu = true, int contextSize = 4096}) async {
    await dispose();
    path = modelPath;
    // 和识别、翻译一起跑：只用一半的 CPU 核，翻译不至于变慢
    final threads = (Platform.numberOfProcessors ~/ 2).clamp(2, 6);
    if (gpu) {
      try {
        await _open(modelPath, ComputeDevice.auto, contextSize, threads);
        await _warmUp();
        device = await _describe();
        return;
      } catch (_) {
        await dispose();
      }
    }
    await _open(modelPath, ComputeDevice.cpu, contextSize, threads);
    await _warmUp();
    device = 'CPU';
  }

  Future<void> _open(String modelPath, ComputeDevice dev, int contextSize, int threads) async {
    _engine = await LlamaEngine.load(
      LlamaModel(ModelSource.path(modelPath)),
      params: ModelParams(contextSize: contextSize, device: dev, numberOfThreads: threads, numberOfThreadsBatch: threads),
    );
  }

  Future<void> _warmUp() async {
    await for (final _ in chat([
      {'role': 'user', 'content': 'Say OK.'},
    ], maxTokens: 4)) {}
  }

  Future<String> _describe() async {
    final e = _engine;
    if (e == null) return '';
    try {
      final layers = await e.getResolvedGpuLayers();
      final name = await e.getBackendName();
      if (layers != null && layers > 0) return '显卡（$name）';
      return 'CPU';
    } catch (_) {
      return '自动';
    }
  }

  static LlamaChatRole _role(String? r) => switch (r) {
    'system' => LlamaChatRole.system,
    'assistant' => LlamaChatRole.assistant,
    _ => LlamaChatRole.user,
  };

  @override
  Stream<String> chat(List<Map<String, String>> messages, {double temperature = 0.5, int maxTokens = 400, CancelToken? cancel}) {
    final out = StreamController<String>();
    final prev = _tail;
    final done = Completer<void>();
    _tail = done.future;
    () async {
      try {
        await prev;
        final e = _engine;
        if (e == null) throw LlmError('本地小模型没有加载');
        if (cancel?.isCancelled ?? false) return;
        final sub = cancel?.whenCancelled.asStream().listen((_) => e.cancelGeneration());
        final think = ThinkFilter();
        try {
          await for (final chunk in e.create(
            [for (final m in messages) LlamaChatMessage.fromText(role: _role(m['role']), text: m['content'] ?? '')],
            params: GenerationParams(maxTokens: maxTokens, temp: temperature, topK: 20, topP: 0.8, penalty: 1.05),
            enableThinking: false,
          )) {
            if (cancel?.isCancelled ?? false) break;
            final t = think.add(chunk.text);
            if (t.isNotEmpty) out.add(t);
          }
          final rest = think.flush();
          if (rest.isNotEmpty) out.add(rest);
        } finally {
          await sub?.cancel();
        }
      } on LlmError catch (err) {
        out.addError(err);
      } catch (err) {
        out.addError(LlmError('本地小模型出错：$err'));
      } finally {
        done.complete();
        await out.close();
      }
    }();
    return out.stream;
  }

  Future<void> dispose() async {
    final e = _engine;
    _engine = null;
    if (e != null) {
      try {
        e.cancelGeneration();
        await e.dispose();
      } catch (_) {}
    }
  }
}
