import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:interviewmate/core/glossary.dart';
import 'package:interviewmate/core/live_state.dart';
import 'package:interviewmate/core/settings.dart';
import 'package:interviewmate/ui/panel_painter.dart';
import 'package:interviewmate/ui/panels.dart';

/// 加载一个中文字体，让截图里的中文正常显示（CI 和本机都有文泉驿或 Noto CJK 时）。
Future<void> loadCjkFont() async {
  for (final p in [
    '/usr/share/fonts/truetype/wqy/wqy-zenhei.ttc',
    '/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc',
    '/usr/share/fonts/truetype/noto/NotoSansCJK-Regular.ttc',
  ]) {
    final f = File(p);
    if (f.existsSync()) {
      final bytes = f.readAsBytesSync();
      for (final family in ['Microsoft YaHei UI', 'Roboto']) {
        final loader = FontLoader(family)..addFont(Future.value(ByteData.sublistView(bytes)));
        await loader.load();
      }
      return;
    }
  }
}

LiveState sampleState() {
  final st = LiveState();
  st.entries.addAll([
    Entry(id: 1, speaker: Speaker.other, t0: 3, t1: 8, text: 'Could you briefly introduce your PhD research on permafrost hydrology?', trans: '能简单介绍一下你博士期间关于多年冻土水文的研究吗？', isFinal: true, transDone: true),
    Entry(id: 2, speaker: Speaker.me, t0: 9, t1: 20, text: 'Sure. My research focuses on how permafrost thaw changes runoff on the Tibetan Plateau.', isFinal: true),
    Entry(id: 3, speaker: Speaker.other, t0: 22, t1: 27, text: 'What data did you use, and how did you validate the model?', trans: '你用了哪些数据？模型是怎么验证的？', isFinal: true, transDone: true),
    Entry(id: 4, speaker: Speaker.other, t0: 28, t1: 30, text: 'And what about the uncertainty in', transLive: '那么不确定性方面', isFinal: false),
    Entry(id: 5, speaker: Speaker.me, t0: 31, t1: 32, text: 'We used in situ observations from', isFinal: false),
  ]);
  st.answerText = '【开场】That is a great question. Let me explain in two parts.\n'
      '1. Data: we combined in situ runoff and soil temperature observations.\n'
      '   数据：结合了实测径流和土壤温度观测\n'
      '2. Validation: split-sample test and comparison with GRACE.\n'
      '   验证：分时段检验，并与 GRACE 对比\n'
      '【提醒】先说结论，再给一个具体数字。';
  st.answerStatus = '自动生成';
  st.info = '自动回答：开';
  st.hintText = '【卡壳提示】试试这样接：\n• The key point is that...\n• To put it simply, ...';
  st.hintTitle = '卡壳提示 · 话说到一半停住了';
  st.paceWpm = 182;
  st.running = true;
  st.selectedIds = {3};
  return st;
}

void main() {
  testWidgets('浮窗四个面板画成 PNG', (tester) async {
    await tester.runAsync(() async {
      await loadCjkFont();
      final s = Settings.memory();
      final st = sampleState();
      final b = PanelBuilder(s, st, glossary: Glossary({'permafrost': '多年冻土', 'runoff': '径流', 'GRACE': '重力卫星'}));
      final out = Directory('test/_out')..createSync(recursive: true);
      final sizes = {'translation': (900, 235), 'history': (380, 520), 'answer': (380, 420), 'assistant': (900, 175)};
      for (final key in panelKeys) {
        final c = b.build(key);
        for (final locked in [true, false]) {
          final chrome = PanelChrome(opacity: 0.85, locked: locked, hints: b.hotkeyHints(key));
          final (w, h) = sizes[key]!;
          final img = await PanelPainter.renderImage(c, chrome, (w * 1.5).round(), (h * 1.5).round(), 1.5);
          final png = await img.toByteData(format: ui.ImageByteFormat.png);
          File('${out.path}/panel_${key}_${locked ? 'locked' : 'edit'}.png').writeAsBytesSync(png!.buffer.asUint8List());
          final rgba = await PanelPainter.renderRgba(c, chrome, w, h, 1.0);
          expect(rgba.length, w * h * 4);
          // 角落透明，中间不透明（预乘透明度）
          expect(rgba[3], 0);
          expect(rgba[((h ~/ 2) * w + w ~/ 2) * 4 + 3], greaterThan(150));
          img.dispose();
        }
      }
      // 内容签名：没变化时一样
      expect(b.build('translation').signature, b.build('translation').signature);
    });
  });
}
