import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:longjs_linkhub/local_model.dart' as suite;
import 'package:http/http.dart' as http;

import '../core/settings.dart';
import '../core/util.dart';
import 'providers.dart';

class LlmError implements Exception {
  LlmError(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 取消一次请求：cancel() 后正在进行的流式回复尽快结束（不再报错）。
class CancelToken {
  final _c = Completer<void>();

  bool get isCancelled => _c.isCompleted;

  Future<void> get whenCancelled => _c.future;

  void cancel() {
    if (!_c.isCompleted) _c.complete();
  }
}

const roleLabels = {'answer': 'AI 回答', 'translate': '翻译', 'assistant': '表达助手/模拟面试'};

/// 本地小模型（没有大模型或大模型连不上时用），由 Controller 加载。
abstract class LocalChat {
  bool get ready;

  String get label;

  Stream<String> chat(List<Map<String, String>> messages, {double temperature = 0.5, int maxTokens = 400, CancelToken? cancel});
}

/// 一家服务商配置好的客户端。每次请求用独立的 http 连接，取消时直接关掉。
class LlmClient {
  LlmClient({
    required this.spec,
    required this.label,
    required this.baseUrl,
    required this.apiKey,
    required this.model,
    this.extra = const {},
    this.timeout = const Duration(seconds: 30),
    this.clientFactory,
  });

  final ProviderSpec spec;
  final String label;
  final String baseUrl;
  final String apiKey;
  final String model;

  /// 额外参数（服务商默认的 + 用户在设置里填的 JSON）。
  final Map<String, dynamic> extra;
  final Duration timeout;

  /// 测试时注入假的 http 客户端。
  final http.Client Function()? clientFactory;

  String get _base => baseUrl.trim().replaceAll(RegExp(r'/+$'), '');

  bool get _anthropic => spec.protocol == LlmProtocol.anthropic;

  Map<String, String> get _headers => _anthropic
      ? {'x-api-key': apiKey, 'anthropic-version': '2023-06-01', 'Content-Type': 'application/json'}
      : {if (apiKey.isNotEmpty) 'Authorization': 'Bearer $apiKey', 'Content-Type': 'application/json'};

  http.Client _newClient() => clientFactory?.call() ?? http.Client();

  Map<String, dynamic> _openaiBody(List<Map<String, String>> messages, double temperature, int maxTokens, {required bool plain}) {
    final temp = temperature > spec.maxTemperature ? spec.maxTemperature : temperature;
    return {
      'model': model.trim(),
      'messages': messages,
      if (!plain && spec.sendTemperature) 'temperature': temp,
      if (!plain) spec.tokenParam: maxTokens,
      'stream': true,
      if (!plain) ...extra,
    };
  }

  Map<String, dynamic> _anthropicBody(List<Map<String, String>> messages, double temperature, int maxTokens) {
    final system = messages.where((m) => m['role'] == 'system').map((m) => m['content']).join('\n\n');
    final rest = <Map<String, String>>[];
    for (final m in messages.where((m) => m['role'] != 'system')) {
      final role = m['role'] == 'assistant' ? 'assistant' : 'user';
      if (rest.isNotEmpty && rest.last['role'] == role) {
        rest.last = {'role': role, 'content': '${rest.last['content']}\n\n${m['content']}'};
      } else {
        rest.add({'role': role, 'content': m['content'] ?? ''});
      }
    }
    return {
      'model': model.trim(),
      'max_tokens': maxTokens,
      if (system.isNotEmpty) 'system': system,
      'messages': rest,
      'temperature': temperature > 1 ? 1.0 : temperature,
      'stream': true,
      ...extra,
    };
  }

  static String errorDetail(String body) {
    try {
      final m = asMap(jsonDecode(body));
      final err = m['error'];
      if (err is Map) return asStr(err['message']);
      return asStr(m['message'] ?? m['detail'] ?? err);
    } catch (_) {
      final t = body.trim();
      return t.length > 200 ? t.substring(0, 200) : t;
    }
  }

  /// 流式回复：逐段产出文本。cancel 后安静结束。
  Stream<String> stream(
    List<Map<String, String>> messages, {
    double temperature = 0.3,
    int maxTokens = 800,
    CancelToken? cancel,
  }) async* {
    if (model.trim().isEmpty) throw LlmError('$label 还没有选模型，请在 设置 → 大模型 里填写');
    if (spec.needsKey && apiKey.trim().isEmpty) {
      throw LlmError('$label 未填写 API Key，请在 设置 → 大模型 里填写并保存');
    }
    final url = _anthropic ? Uri.parse('$_base/v1/messages') : Uri.parse('$_base/chat/completions');
    var plain = false;
    for (var attempt = 0; attempt < 2; attempt++) {
      if (cancel?.isCancelled ?? false) return;
      final client = _newClient();
      StreamSubscription<void>? cancelSub;
      cancelSub = cancel?.whenCancelled.asStream().listen((_) => client.close());
      try {
        final req = http.Request('POST', url)
          ..headers.addAll(_headers)
          ..body = jsonEncode(
            _anthropic ? _anthropicBody(messages, temperature, maxTokens) : _openaiBody(messages, temperature, maxTokens, plain: plain),
          );
        final http.StreamedResponse resp;
        try {
          resp = await client.send(req).timeout(timeout);
        } on TimeoutException {
          if (cancel?.isCancelled ?? false) return;
          throw LlmError('$label 响应超时（${timeout.inSeconds} 秒）');
        }
        if (resp.statusCode != 200) {
          final body = await resp.stream.bytesToString().timeout(timeout, onTimeout: () => '');
          if (resp.statusCode == 400 && !plain && !_anthropic && attempt == 0) {
            // 个别模型不支持温度或额外参数：去掉再试一次
            plain = true;
            continue;
          }
          final d = errorDetail(body);
          throw LlmError('$label 返回 ${resp.statusCode}${d.isEmpty ? '' : '：$d'}');
        }
        final think = ThinkFilter();
        final lines = resp.stream
            .timeout(timeout * 2)
            .transform(utf8.decoder)
            .transform(const LineSplitter());
        await for (final line in lines) {
          if (cancel?.isCancelled ?? false) return;
          if (!line.startsWith('data:')) continue;
          final data = line.substring(5).trim();
          if (data.isEmpty) continue;
          if (data == '[DONE]') break;
          Map<String, dynamic> m;
          try {
            m = asMap(jsonDecode(data));
          } catch (_) {
            continue;
          }
          if (m['error'] != null) {
            final e = m['error'];
            throw LlmError('$label 出错：${e is Map ? asStr(e['message']) : asStr(e)}');
          }
          String piece = '';
          if (_anthropic) {
            if (m['type'] == 'content_block_delta') {
              final d = asMap(m['delta']);
              if (d['type'] == 'text_delta') piece = asStr(d['text']);
            } else if (m['type'] == 'message_stop') {
              break;
            }
          } else {
            final choices = asList(m['choices']);
            if (choices.isNotEmpty) piece = asStr(asMap(asMap(choices.first)['delta'])['content']);
          }
          if (piece.isEmpty) continue;
          final out = think.add(piece);
          if (out.isNotEmpty) yield out;
        }
        final rest = think.flush();
        if (rest.isNotEmpty) yield rest;
        return;
      } on LlmError {
        rethrow;
      } on TimeoutException {
        if (cancel?.isCancelled ?? false) return;
        throw LlmError('$label 回复中断（超时）');
      } on SocketException catch (e) {
        if (cancel?.isCancelled ?? false) return;
        throw LlmError('$label 连不上：${e.message}');
      } on HandshakeException catch (e) {
        if (cancel?.isCancelled ?? false) return;
        throw LlmError('$label 连不上：${e.message}');
      } on http.ClientException catch (e) {
        if (cancel?.isCancelled ?? false) return;
        throw LlmError('$label 连不上：${e.message}');
      } on HttpException catch (e) {
        if (cancel?.isCancelled ?? false) return;
        throw LlmError('$label 连接出错：${e.message}');
      } finally {
        await cancelSub?.cancel();
        client.close();
      }
    }
  }

  Future<String> complete(List<Map<String, String>> messages, {double temperature = 0.3, int maxTokens = 1500, CancelToken? cancel}) async {
    final buf = StringBuffer();
    await for (final d in stream(messages, temperature: temperature, maxTokens: maxTokens, cancel: cancel)) {
      buf.write(d);
    }
    final s = buf.toString().trim();
    if (s.isEmpty && !(cancel?.isCancelled ?? false)) throw LlmError('$label 返回了空内容');
    return s;
  }

  Future<Map<String, dynamic>> completeJson(List<Map<String, String>> messages, {double temperature = 0.3, int maxTokens = 1500}) async {
    final s = await complete(messages, temperature: temperature, maxTokens: maxTokens);
    final m = extractJsonObject(s);
    if (m == null) throw LlmError('$label 没有返回 JSON');
    return m;
  }

  /// 获取可用模型列表（OpenAI 兼容接口的 /models）。
  Future<List<String>> listModels() async {
    final url = _anthropic ? '$_base/v1/models' : '$_base/models';
    final client = _newClient();
    try {
      final r = await client.get(Uri.parse(url), headers: _headers).timeout(timeout);
      final text = utf8.decode(r.bodyBytes, allowMalformed: true);
      if (r.statusCode != 200) throw LlmError('$label 返回 ${r.statusCode}：${errorDetail(text)}');
      final data = asList(asMap(jsonDecode(text))['data']);
      return [for (final m in data) asStr(asMap(m)['id'])].where((s) => s.isNotEmpty).toList()..sort();
    } on LlmError {
      rethrow;
    } on TimeoutException {
      throw LlmError('$label 响应超时');
    } catch (e) {
      throw LlmError('$label 获取模型列表失败：$e');
    } finally {
      client.close();
    }
  }
}

/// 有的模型把思考过程放在 `<think>…</think>` 里：流式输出时去掉。
class ThinkFilter {
  final _buf = StringBuffer();
  bool _decided = false;
  bool _inThink = false;

  String add(String piece) {
    if (_decided && !_inThink) return piece;
    _buf.write(piece);
    final s = _buf.toString();
    if (!_decided) {
      final t = s.trimLeft();
      if (t.length < 7 && '<think>'.startsWith(t)) return '';
      _decided = true;
      if (!t.startsWith('<think>')) {
        _buf.clear();
        return s;
      }
      _inThink = true;
    }
    final end = s.indexOf('</think>');
    if (end < 0) return '';
    _inThink = false;
    _buf.clear();
    return s.substring(end + 8).trimLeft();
  }

  String flush() {
    if (_inThink || !_decided) {
      final s = _buf.toString();
      _buf.clear();
      return s.contains('<think>') ? '' : s;
    }
    return '';
  }
}

/// 一家服务商在设置里的配置：`llm.providers.<id>` = {api_key, base_url, model, label, extra}
class ProviderConfig {
  ProviderConfig(this.id, Map<String, dynamic> m)
    : apiKey = asStr(m['api_key']).trim(),
      baseUrl = asStr(m['base_url']).trim(),
      model = asStr(m['model']).trim(),
      label = asStr(m['label']).trim(),
      extraJson = asStr(m['extra']).trim();

  final String id;
  final String apiKey;
  final String baseUrl;
  final String model;
  final String label;
  final String extraJson;

  ProviderSpec get spec => providerById(id) ?? llmProviders.first;

  String get effectiveBase => baseUrl.isNotEmpty ? baseUrl : spec.baseUrl;
  String get effectiveModel => model.isNotEmpty ? model : spec.model;
  String get effectiveLabel => label.isNotEmpty ? label : spec.label;

  Map<String, dynamic> get effectiveExtra {
    final out = Map<String, dynamic>.from(spec.extra);
    if (extraJson.isNotEmpty) {
      try {
        out.addAll(asMap(jsonDecode(extraJson)));
      } catch (_) {}
    }
    return out;
  }

  bool get usable => (!spec.needsKey || apiKey.isNotEmpty) && effectiveBase.isNotEmpty && effectiveModel.isNotEmpty;
}

/// 按用途（answer 回答 / translate 翻译 / assistant 表达助手和模拟面试）选服务商。
/// 主服务商连不上时，如果设置了备用服务商就换备用的再试一次。
class LlmService {
  LlmService(this.settings);

  final Settings settings;

  /// 测试时注入。
  http.Client Function()? clientFactory;

  /// 本地小模型；加载好之后，没配置大模型的用途（默认只有表达助手）改用它，大模型出错时也用它兜底。
  LocalChat? local;

  /// 这个用途允许用本地小模型（设置 llm.local_roles）。
  bool localAllowed(String role) => settings.strings('llm.local_roles').contains(role);

  bool _useLocal(String role) => (local?.ready ?? false) && localAllowed(role);

  /// 有没有能用的模型（大模型或本地小模型）。
  bool usable(String role) => ready(role) || _useLocal(role);

  /// 这次会用本地小模型（没有配置大模型时）。
  bool usesLocal(String role) => !ready(role) && _useLocal(role);

  String providerFor(String role) {
    final p = settings.str('llm.${role}_provider');
    if (p.isNotEmpty) return p;
    final a = settings.str('llm.answer_provider');
    return a.isNotEmpty ? a : 'deepseek';
  }

  ProviderConfig config(String id) => ProviderConfig(id, settings.section('llm.providers.$id'));

  LlmClient clientFor(String id) {
    final c = config(id);
    return LlmClient(
      spec: c.spec,
      label: c.effectiveLabel,
      baseUrl: c.effectiveBase,
      apiKey: c.apiKey,
      model: c.effectiveModel,
      extra: c.effectiveExtra,
      timeout: Duration(seconds: settings.integer('llm.timeout_s', 30).clamp(5, 300)),
      clientFactory: clientFactory,
    );
  }

  bool _useSuite(String role) =>
      !config(providerFor(role)).usable && !_useLocal(role) && suite.localEnabled;

  LlmClient client(String role) {
    if (!_useSuite(role)) return clientFor(providerFor(role));
    return LlmClient(
      spec: providerById('ollama')!, label: suite.localLabel,
      baseUrl: suite.localBase, apiKey: '', model: suite.localModel,
      timeout: const Duration(seconds: 150), clientFactory: clientFactory ?? suite.localClient,
    );
  }

  LlmClient? fallback(String role) {
    final f = settings.str('llm.fallback_provider');
    if (f.isEmpty || f == providerFor(role) || !config(f).usable) return null;
    return clientFor(f);
  }

  /// 这个用途是否配置好（有 Key、有模型）。
  bool ready(String role) => config(providerFor(role)).usable || _useSuite(role);

  String describe(String role) {
    if (_useSuite(role)) return suite.localLabel;
    final c = config(providerFor(role));
    return '${c.effectiveLabel}（${c.effectiveModel.isEmpty ? '未选模型' : c.effectiveModel}）';
  }

  /// 流式回复；主服务商在出第一个字之前失败时换备用服务商。
  Stream<String> stream(
    String role,
    List<Map<String, String>> messages, {
    double temperature = 0.3,
    int maxTokens = 800,
    CancelToken? cancel,
  }) async* {
    if (usesLocal(role)) {
      yield* local!.chat(messages, temperature: temperature, maxTokens: maxTokens, cancel: cancel);
      return;
    }
    final primary = client(role);
    var gotAny = false;
    try {
      await for (final d in primary.stream(messages, temperature: temperature, maxTokens: maxTokens, cancel: cancel)) {
        gotAny = true;
        yield d;
      }
      return;
    } on LlmError catch (e) {
      if (gotAny || (cancel?.isCancelled ?? false)) rethrow;
      final fb = fallback(role);
      if (fb != null) {
        try {
          await for (final d in fb.stream(messages, temperature: temperature, maxTokens: maxTokens, cancel: cancel)) {
            yield d;
          }
          return;
        } on LlmError catch (e2) {
          if (!_useLocal(role)) throw LlmError('${e.message}；备用：${e2.message}');
        }
      } else if (!_useLocal(role)) {
        rethrow;
      }
      // 大模型都连不上：本地小模型兜底
      yield* local!.chat(messages, temperature: temperature, maxTokens: maxTokens, cancel: cancel);
    }
  }

  Future<String> complete(String role, List<Map<String, String>> messages, {double temperature = 0.3, int maxTokens = 1500, CancelToken? cancel}) async {
    final buf = StringBuffer();
    await for (final d in stream(role, messages, temperature: temperature, maxTokens: maxTokens, cancel: cancel)) {
      buf.write(d);
    }
    final s = buf.toString().trim();
    if (s.isEmpty && !(cancel?.isCancelled ?? false)) throw LlmError('${usesLocal(role) ? local!.label : client(role).label} 返回了空内容');
    return s;
  }

  Future<Map<String, dynamic>> completeJson(String role, List<Map<String, String>> messages, {double temperature = 0.3, int maxTokens = 1500}) async {
    final s = await complete(role, messages, temperature: temperature, maxTokens: maxTokens);
    final m = extractJsonObject(s);
    if (m == null) throw LlmError('${client(role).label} 没有返回 JSON');
    return m;
  }

  /// 设置页“测试”。
  Future<String> test(String id) async {
    final c = clientFor(id);
    final r = await c.complete([
      {'role': 'user', 'content': 'Reply with the single word: OK'},
    ], maxTokens: 20);
    return '${c.label}（${c.model}）可用：${firstLine(r, max: 40)}';
  }

  Future<List<String>> models(String id) => clientFor(id).listModels();

  /// 给手机导入用：只导出填了 Key 或者不需要 Key 的服务商。
  Map<String, dynamic> exportProviders() {
    final out = <String, dynamic>{};
    for (final p in llmProviders) {
      final m = settings.section('llm.providers.${p.id}');
      if (asStr(m['api_key']).isNotEmpty || asStr(m['model']).isNotEmpty || asStr(m['base_url']).isNotEmpty) {
        out[p.id] = m;
      }
    }
    return {
      'providers': out,
      for (final k in ['answer_provider', 'translate_provider', 'assistant_provider', 'fallback_provider']) k: settings.str('llm.$k'),
    };
  }

  int importProviders(Map<String, dynamic> m) {
    var n = 0;
    for (final e in asMap(m['providers']).entries) {
      if (providerById(e.key) == null) continue;
      settings.set('llm.providers.${e.key}', asMap(e.value));
      n++;
    }
    for (final k in ['answer_provider', 'translate_provider', 'assistant_provider', 'fallback_provider']) {
      if (m.containsKey(k)) settings.set('llm.$k', asStr(m[k]));
    }
    return n;
  }
}
