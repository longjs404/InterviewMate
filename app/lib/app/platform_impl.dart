import 'package:flutter_tts/flutter_tts.dart';
import 'package:pdfrx/pdfrx.dart';

import '../core/controller.dart';

/// 朗读：模拟面试的提问、手机同传时朗读译文。
class FlutterTtsImpl implements Tts {
  FlutterTts? _tts;
  bool _broken = false;

  static const _locales = {
    'en': 'en-US', 'zh': 'zh-CN', 'ja': 'ja-JP', 'ko': 'ko-KR', 'fr': 'fr-FR', 'de': 'de-DE',
    'es': 'es-ES', 'ru': 'ru-RU', 'it': 'it-IT', 'pt': 'pt-BR', 'yue': 'zh-HK',
  };

  @override
  Future<void> speak(String text, {required String lang, double rate = 0.5}) async {
    if (_broken || text.trim().isEmpty) return;
    try {
      final t = _tts ??= FlutterTts();
      await t.awaitSpeakCompletion(true);
      await t.setLanguage(_locales[lang] ?? lang);
      await t.setSpeechRate(rate.clamp(0.1, 1.0));
      await t.speak(text);
    } catch (_) {
      // 系统没有语音引擎时不影响其他功能
      _broken = true;
    }
  }

  @override
  Future<void> stop() async {
    try {
      await _tts?.stop();
    } catch (_) {}
  }
}

/// 读 PDF 文字（个人知识库）。
Future<String> readPdfText(String path) async {
  await pdfrxFlutterInitialize();
  final doc = await PdfDocument.openFile(path);
  try {
    final b = StringBuffer();
    for (final page in doc.pages) {
      final t = await page.loadSearchText(ensureLoaded: true);
      if (t != null && t.trim().isNotEmpty) b.writeln(t.trim());
    }
    return b.toString();
  } finally {
    await doc.dispose();
  }
}
