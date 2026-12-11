import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:path/path.dart' as p;

import '../core/live_state.dart';
import '../core/session_store.dart';
import '../lan/lan_client.dart';
import '../ui/panel_painter.dart';
import '../ui/panels.dart';
import '../win/overlay_manager.dart';
import 'services.dart';

/// 自动测试（CI 在 Windows 上跑）：演示会话 → 浮窗截图（共享隐藏开/关各一次）→ 手机连接自测 → 保存记录 → 写报告后退出。
Future<void> runAutotest(AppServices app, String outDir) async {
  final out = Directory(outDir)..createSync(recursive: true);
  final logFile = File(p.join(out.path, 'autotest.log'));
  void log(String s) {
    logFile.writeAsStringSync('[${DateTime.now().toIso8601String()}] $s\n', mode: FileMode.append);
  }

  final report = <String, dynamic>{...app.diagnostics()};
  final sub = app.ctl.logStream.listen((l) => log('status: $l'));
  try {
    log('autotest start');
    // 不下载大模型文件：只测界面、浮窗、会话流程
    app.settings
      ..set('translation.live_engine', 'off')
      ..set('translation.final_engine', 'llm')
      ..set('general.auto_review', false);
    report['overlays'] = app.overlays != null;
    report['hotkeys'] = app.shell?.hotkeyStatus;
    report['monitors'] = [for (final m in app.native?.monitors() ?? const []) '${m.x},${m.y} ${m.w}x${m.h} dpi ${m.dpi}${m.primary ? ' primary' : ''}'];

    app.ctl.demoSpeed = 3;
    final ok = await app.ctl.start(demo: true);
    report['demo_started'] = ok;
    log('demo started: $ok');
    await Future<void>.delayed(const Duration(seconds: 14));
    report['entries'] = app.state.entries.length;
    report['answer_status'] = app.state.answerStatus;

    // 浮窗：直接画出的样子
    final b = PanelBuilder(app.settings, app.state, glossary: app.ctl.glossary);
    for (final k in panelKeys) {
      final img = await PanelPainter.renderImage(b.build(k), PanelChrome(locked: true, hints: b.hotkeyHints(k)), 900, 300, 1.0);
      await _savePng(img, p.join(out.path, 'panel_$k.png'));
    }

    // 浮窗：屏幕截图（共享隐藏开 / 关），对比判断隐藏是否生效
    final ov = app.overlays, n = app.native;
    if (ov != null && n != null) {
      final results = <String, dynamic>{};
      app.settings.set('general.exclude_from_capture', true);
      ov.applyExclude();
      await Future<void>.delayed(const Duration(milliseconds: 800));
      final hidden = <String, Uint8List?>{};
      for (final k in panelKeys) {
        final bd = n.overlayBounds(OverlayManager.ids[k]!);
        if (bd == null) continue;
        hidden[k] = n.capture(bd[0], bd[1], bd[2], bd[3]);
        results['${k}_bounds'] = bd;
        results['${k}_affinity'] = n.overlayAffinity(OverlayManager.ids[k]!);
      }
      app.settings.set('general.exclude_from_capture', false);
      ov.applyExclude();
      await Future<void>.delayed(const Duration(milliseconds: 800));
      for (final k in panelKeys) {
        final bd = n.overlayBounds(OverlayManager.ids[k]!);
        if (bd == null) continue;
        final shown = n.capture(bd[0], bd[1], bd[2], bd[3]);
        final h = hidden[k];
        if (shown != null) await _saveBgra(shown, bd[2], bd[3], p.join(out.path, 'screen_${k}_visible.png'));
        if (h != null) await _saveBgra(h, bd[2], bd[3], p.join(out.path, 'screen_${k}_excluded.png'));
        if (shown != null && h != null) results['${k}_diff'] = _meanDiff(shown, h);
      }
      app.settings.set('general.exclude_from_capture', true);
      ov.applyExclude();
      report['capture'] = results;
      // 整个主屏幕（浮窗已隐藏于截图）
      final mons = n.monitors();
      if (mons.isNotEmpty) {
        final m = mons.firstWhere((x) => x.primary, orElse: () => mons.first);
        final px = n.capture(m.x, m.y, m.w, m.h);
        if (px != null) await _saveBgra(px, m.w, m.h, p.join(out.path, 'screen_full.png'));
      }
    }

    // 手机连接自测：本机连自己
    final lan = app.lan;
    if (lan != null && lan.running) {
      final st = LiveState();
      final c = LanClient(st, deviceName: 'autotest');
      final okLan = await c.connect(PcAddress(hosts: ['127.0.0.1'], port: lan.port, token: lan.token));
      await Future<void>.delayed(const Duration(seconds: 2));
      report['lan_connected'] = okLan;
      report['lan_entries'] = st.entries.length;
      await c.dispose();
    }

    await app.ctl.stop();
    await Future<void>.delayed(const Duration(seconds: 1));
    final sessions = SessionStore(app.paths.sessions).list();
    report['sessions'] = sessions.length;
    report['transcript_saved'] = sessions.isNotEmpty && sessions.first.file('transcript.md').existsSync();
    report['ok'] = ok && (report['entries'] as int) > 0 && (lan == null || report['lan_connected'] == true) && (app.native?.available ?? true);
  } catch (e, st) {
    report['error'] = '$e\n$st';
    report['ok'] = false;
    log('error: $e\n$st');
  }
  await sub.cancel();
  File(p.join(out.path, 'report.json')).writeAsStringSync(const JsonEncoder.withIndent('  ').convert(report));
  log('autotest done: ok=${report['ok']}');
  await app.quit();
  // 万一主窗口没关掉
  await Future<void>.delayed(const Duration(seconds: 5));
  exit(report['ok'] == true ? 0 : 1);
}

Future<void> _savePng(ui.Image img, String path) async {
  final bd = await img.toByteData(format: ui.ImageByteFormat.png);
  if (bd != null) File(path).writeAsBytesSync(bd.buffer.asUint8List());
  img.dispose();
}

Future<void> _saveBgra(Uint8List bgra, int w, int h, String path) async {
  final c = Completer<ui.Image>();
  ui.decodeImageFromPixels(bgra, w, h, ui.PixelFormat.bgra8888, c.complete);
  await _savePng(await c.future, path);
}

double _meanDiff(Uint8List a, Uint8List b) {
  if (a.length != b.length || a.isEmpty) return -1;
  var sum = 0;
  for (var i = 0; i < a.length; i += 4) {
    sum += (a[i] - b[i]).abs() + (a[i + 1] - b[i + 1]).abs() + (a[i + 2] - b[i + 2]).abs();
  }
  return sum / (a.length / 4 * 3);
}
