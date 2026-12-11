import 'dart:async';

import 'package:llamadart/llamadart.dart';

import '../core/util.dart';

typedef TranslateFn = Future<String> Function(String prompt, {required bool live});

class _Job {
  _Job(this.id, this.prompt, this.kind);

  final int id;
  final String prompt;

  /// live 灰色即时译文 | final 正式译文
  final String kind;
}

/// 本地翻译队列：整句优先；每路临时结果只保留最新一条，过时的直接丢弃（与原版 MTWorker 相同）。
class MtQueue {
  MtQueue(this.translate, this.onResult, {this.onError});

  final TranslateFn translate;
  final void Function(String kind, int id, String text) onResult;
  final void Function(Object error)? onError;
  final List<_Job> _finals = [];
  final Map<String, _Job> _live = {};
  final Map<String, String> _lastLive = {};
  bool _running = false;
  bool _closed = false;

  bool get busy => _running;

  void submitLive(String key, int id, String prompt) {
    if (_closed) return;
    _live[key] = _Job(id, prompt, 'live');
    _pump();
  }

  void submitFinal(int id, String prompt, {String kind = 'final'}) {
    if (_closed) return;
    _finals.add(_Job(id, prompt, kind));
    _live.removeWhere((_, j) => j.id == id);
    _pump();
  }

  void clear() {
    _finals.clear();
    _live.clear();
    _lastLive.clear();
  }

  void close() {
    _closed = true;
    clear();
  }

  Future<void> _pump() async {
    if (_running) return;
    _running = true;
    try {
      while (!_closed) {
        _Job job;
        if (_finals.isNotEmpty) {
          job = _finals.removeAt(0);
        } else if (_live.isNotEmpty) {
          final key = _live.containsKey('interviewer') ? 'interviewer' : _live.keys.first;
          job = _live.remove(key)!;
          final sig = '${job.id}|${job.prompt}';
          if (_lastLive[key] == sig) continue;
          _lastLive[key] = sig;
        } else {
          break;
        }
        try {
          final out = await translate(job.prompt, live: job.kind == 'live');
          if (!_closed && out.trim().isNotEmpty) onResult(job.kind, job.id, fixPunct(out));
        } catch (e) {
          onError?.call(e);
        }
      }
    } finally {
      _running = false;
    }
  }
}

/// 用 llama.cpp（llamadart）跑腾讯混元 Hy-MT3 GGUF。推理在 llamadart 自己的后台 isolate 里进行。
class LlamaTranslator {
  LlamaEngine? _engine;
  String device = '';
  String path = '';

  bool get loaded => _engine != null;

  Future<void> load(String modelPath, {bool gpu = true, int contextSize = 2048}) async {
    await dispose();
    path = modelPath;
    if (gpu) {
      // 先试显卡；显卡驱动或运行库有问题时（加载或第一次推理报错）自动退回 CPU
      try {
        await _open(modelPath, ComputeDevice.auto, contextSize);
        await _warmUp();
        device = await _describe();
        return;
      } catch (_) {
        await dispose();
      }
    }
    await _open(modelPath, ComputeDevice.cpu, contextSize);
    await _warmUp();
    device = await _describe(cpuOnly: true);
  }

  Future<void> _open(String modelPath, ComputeDevice dev, int contextSize) async {
    _engine = await LlamaEngine.load(
      LlamaModel(ModelSource.path(modelPath)),
      params: ModelParams(contextSize: contextSize, device: dev),
    );
  }

  Future<void> _warmUp() => translate('将以下文本翻译为中文，注意只需要输出翻译后的结果，不要额外解释：\n\nHello.', live: true);

  /// 实际用的是显卡还是 CPU（显示在设置检查和状态栏里）。
  Future<String> _describe({bool cpuOnly = false}) async {
    final e = _engine;
    if (e == null) return '';
    if (cpuOnly) return 'CPU';
    try {
      final layers = await e.getResolvedGpuLayers();
      final name = await e.getBackendName();
      if (layers != null && layers > 0) return '显卡（$name，$layers 层）';
      return 'CPU${name.isNotEmpty && name.toLowerCase() != 'cpu' ? '（$name 可用但未启用）' : ''}';
    } catch (_) {
      return '自动';
    }
  }

  Future<String> translate(String prompt, {required bool live}) async {
    final engine = _engine;
    if (engine == null) throw StateError('本地翻译模型没有加载');
    final buf = StringBuffer();
    await for (final chunk in engine.create(
      [LlamaChatMessage.fromText(role: LlamaChatRole.user, text: prompt)],
      params: GenerationParams(maxTokens: live ? 160 : 400, temp: 0.3, topK: 20, topP: 0.6, penalty: 1.05),
      enableThinking: false,
    )) {
      buf.write(chunk.text);
    }
    return buf.toString().replaceAll(RegExp(r'<think>[\s\S]*?</think>'), '').trim();
  }

  Future<void> dispose() async {
    final e = _engine;
    _engine = null;
    if (e != null) await e.dispose();
  }
}
