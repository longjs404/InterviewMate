import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// 本机假的大模型服务（OpenAI 兼容 SSE），按系统提示词判断用途给固定回答。
class FakeLlm {
  late HttpServer server;
  final List<Map<String, dynamic>> requests = [];
  int failNext = 0;

  String get baseUrl => 'http://127.0.0.1:${server.port}/v1';

  Future<void> start() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen(_handle);
  }

  Future<void> close() => server.close(force: true);

  String reply(Map<String, dynamic> body) {
    final msgs = (body['messages'] as List).cast<Map>();
    final system = msgs.where((m) => m['role'] == 'system').map((m) => m['content'] as String).join('\n');
    final user = msgs.lastWhere((m) => m['role'] == 'user')['content'] as String;
    if (system.contains('talk face to face')) {
      final to = RegExp(r'spoken (.+?) that is easy').firstMatch(system)?.group(1) ?? '?';
      final src = user.split('Translate:\n').last.trim();
      return '[$to] $src';
    }
    if (system.contains('simultaneous interpreter')) {
      final src = user.split('Translate:\n').last.trim();
      return '译文：${src.length > 20 ? src.substring(0, 20) : src}';
    }
    if (system.contains('Translate the following speech-recognition text')) return '我的话的译文';
    if (system.contains('real-time interview coach') || system.contains('real-time meeting assistant')) {
      final target = user.split('TARGET:\n').last.split('\n\n').first;
      if (user.contains('[NONE]') && !target.contains('?')) return '[NONE]';
      return '【问题】对方在问问题\n【开场】That is a great question.\n1. I work on frozen ground hydrology.\n   我研究冻土水文。\n2. We use differentiable models.\n   我们用可微模型。';
    }
    if (system.contains('stuck in the middle')) return '【接着说】\n1. differentiable hydrological model\n   可微水文模型\n【术语】permafrost（多年冻土）';
    if (system.contains('turn what a researcher wants to say')) return '1. I would like to add a point.\n   补充一点';
    if (system.contains('recurring weaknesses')) {
      return '{"weaknesses": [{"key": "filler_words", "tip": "少用停顿词", "detail": "例如 um, uh"}]}';
    }
    if (system.contains('interview coach') || system.contains('meeting minutes') || system.contains('summarise a talk')) {
      return '## 总体评价\n回答清楚。\n## 语言问题\n无';
    }
    if (system.contains('professor interviewing')) {
      if (user.contains('The interview starts now')) {
        return '{"feedback": null, "next_question": "Please introduce yourself."}';
      }
      return '{"feedback": {"score": 4, "issues": ["例子不够具体"], "better": "I model permafrost thaw."}, "next_question": "What is your plan?"}';
    }
    return 'OK';
  }

  Future<void> _handle(HttpRequest req) async {
    final body = jsonDecode(await utf8.decoder.bind(req).join()) as Map<String, dynamic>;
    requests.add(body);
    if (failNext > 0) {
      failNext--;
      req.response.statusCode = 500;
      req.response.headers.contentType = ContentType.json;
      req.response.write('{"error": {"message": "boom"}}');
      await req.response.close();
      return;
    }
    final text = reply(body);
    req.response.headers.contentType = ContentType('text', 'event-stream', charset: 'utf-8');
    // 分几段发，模拟流式
    final pieces = <String>[];
    for (var i = 0; i < text.length; i += 6) {
      pieces.add(text.substring(i, i + 6 > text.length ? text.length : i + 6));
    }
    for (final p in pieces) {
      req.response.write('data: ${jsonEncode({'choices': [{'delta': {'content': p}}]})}\n\n');
      await req.response.flush();
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    req.response.write('data: [DONE]\n\n');
    await req.response.close();
  }
}
