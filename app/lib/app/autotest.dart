import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:path/path.dart' as p;

import '../audio/wav.dart';
import '../core/linkhub.dart';
import '../core/live_state.dart';
import '../core/paths.dart';
import '../core/prompts.dart';
import '../core/session_store.dart';
import '../core/util.dart';
import '../lan/lan_client.dart';
import '../models/catalog.dart';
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
      ..set('general.auto_review', false)
      ..set('linkhub.dir', p.join(out.path, 'LinkHub'));
    // 联动目录放在测试输出里；假装 ResearchNote 登记过（接收逐句记录）
    app.linkhub.start();
    LinkHub(p.join(out.path, 'LinkHub')).writeJson('apps/researchnote.json', {
      'format': 'linkhub-app',
      'version': 1,
      'app': 'researchnote',
      'name': 'ResearchNote',
      'app_version': 'test',
      'scheme': 'researchnote',
      'updated': isoLocal(DateTime.now()),
      'accepts': ['transcript'],
    });
    report['overlays'] = app.overlays != null;
    // 没加 --data 时的默认数据文件夹：不能落到 exe 旁边 Flutter 自己的 data 文件夹里
    final defRoot = Platform.isWindows ? AppPaths.windowsRoot() : '';
    report['default_data_dir'] = defRoot;
    final defRootOk = !Platform.isWindows || p.basename(defRoot).toLowerCase() != 'data';
    report['hotkeys'] = app.shell?.hotkeyStatus;
    report['monitors'] = [for (final m in app.native?.monitors() ?? const []) '${m.x},${m.y} ${m.w}x${m.h} dpi ${m.dpi}${m.primary ? ' primary' : ''}'];

    // 刚打开时浮窗可以直接拖动（不是鼠标穿透）
    final ovT = app.overlays, nT = app.native;
    var overlayOk = true;
    int ht(String k) => nT!.overlayHitTest(OverlayManager.ids[k]!);
    bool interactive(int v) => v >= 0 && (v & 1) == 0 && (v & 4) != 0;
    bool clickThrough(int v) => v >= 0 && (v & 1) != 0 && (v & 4) == 0;
    if (ovT != null && nT != null) {
      await Future<void>.delayed(const Duration(milliseconds: 800));
      final v = {for (final k in panelKeys) k: ht(k)};
      report['hittest_open'] = v;
      overlayOk = v.values.every(interactive);
    }

    app.ctl.demoSpeed = 3;
    final ok = await app.ctl.start(demo: true);
    report['demo_started'] = ok;
    log('demo started: $ok');
    await Future<void>.delayed(const Duration(seconds: 14));
    report['entries'] = app.state.entries.length;
    report['answer_status'] = app.state.answerStatus;
    if (ovT != null && nT != null && app.shell != null) {
      // 会话中默认也不锁定；手动锁定后鼠标穿透，再解锁恢复
      final running = ht('translation');
      app.shell!.run('toggle_lock');
      await Future<void>.delayed(const Duration(milliseconds: 300));
      final locked = ht('translation');
      app.shell!.run('toggle_lock');
      await Future<void>.delayed(const Duration(milliseconds: 300));
      final unlocked = ht('translation');
      report['hittest_running'] = running;
      report['hittest_locked'] = locked;
      report['hittest_unlocked'] = unlocked;
      overlayOk = overlayOk && interactive(running) && clickThrough(locked) && interactive(unlocked);
    }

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

    // 一键隐藏：浮窗和主界面都收起来，手机连接照常收到内容
    var hideOk = true;
    if (ovT != null && nT != null && app.shell != null) {
      app.shell!.setUiHidden(true);
      await Future<void>.delayed(const Duration(milliseconds: 500));
      final vis = {for (final k in panelKeys) k: (ht(k) & 8) != 0};
      report['hidden_overlays_visible'] = vis;
      report['hidden_main_visible'] = nT.mainVisible;
      hideOk = !vis.values.any((x) => x) && !nT.mainVisible && app.state.pcHidden;
    }

    // 手机连接自测：本机连自己（界面隐藏时）
    final lan = app.lan;
    if (lan != null && lan.running) {
      final st = LiveState();
      final c = LanClient(st, deviceName: 'autotest');
      final okLan = await c.connect(PcAddress(hosts: ['127.0.0.1'], port: lan.port, token: lan.token));
      await Future<void>.delayed(const Duration(seconds: 2));
      report['lan_connected'] = okLan;
      report['lan_entries'] = st.entries.length;
      report['lan_pc_hidden'] = st.pcHidden;
      await c.dispose();
      hideOk = hideOk && (app.shell == null || (st.entries.isNotEmpty && st.pcHidden));
    }
    if (app.shell != null) {
      app.shell!.setUiHidden(false);
      await Future<void>.delayed(const Duration(milliseconds: 500));
      final back = ovT == null ? true : (ht('translation') & 8) != 0;
      report['restored_overlay_visible'] = back;
      hideOk = hideOk && back;
    }
    report['overlay_interactive_ok'] = overlayOk;
    report['hide_ui_ok'] = hideOk;

    await app.ctl.stop();
    await Future<void>.delayed(const Duration(seconds: 1));
    final sessions = SessionStore(app.paths.sessions).list();
    report['sessions'] = sessions.length;
    report['transcript_saved'] = sessions.isNotEmpty && sessions.first.file('transcript.md').existsSync();

    // 联动：会话记进活动；逐句记录发到 ResearchNote；interviewmate:// 链接登记，第二次启动带链接时转给这里
    var linkOk = true;
    if (sessions.isNotEmpty) {
      final info = sessions.first;
      final hubDir = p.join(out.path, 'LinkHub');
      final month = '${info.started.year}-${twoDigits(info.started.month)}';
      final act = File(p.join(hubDir, 'activity', 'interviewmate', '$month.json'));
      report['linkhub_activity'] = act.existsSync() && act.readAsStringSync().contains('session-${info.name}');
      try {
        app.linkhub.sendTranscript(info);
      } catch (e) {
        log('sendTranscript: $e');
      }
      final rn = Directory(p.join(hubDir, 'inbox', 'researchnote'));
      report['linkhub_transcript'] = rn.existsSync() && rn.listSync().whereType<File>().any((f) => f.path.endsWith('.json'));
      linkOk = report['linkhub_activity'] == true && report['linkhub_transcript'] == true;
      if (Platform.isWindows && app.native?.available == true) {
        final q = await Process.run('reg', ['query', r'HKCU\Software\Classes\interviewmate\shell\open\command', '/ve']);
        report['scheme_command'] = '${q.stdout}'.trim();
        report['scheme_registered'] = '${q.stdout}'.toLowerCase().contains('interviewmate.exe');
        // CI 看到这个文件后带着链接再启动一次程序
        File(p.join(out.path, 'link_ready.txt')).writeAsStringSync(info.name);
        final want = 'interviewmate://session?id=${info.name}';
        final deadline = DateTime.now().add(const Duration(seconds: 45));
        while (DateTime.now().isBefore(deadline) && app.lastLink != want) {
          await Future<void>.delayed(const Duration(milliseconds: 300));
        }
        report['link_received'] = app.lastLink ?? '';
        linkOk = linkOk && report['scheme_registered'] == true && app.lastLink == want;
      }
    }
    report['linkhub_ok'] = linkOk;
    report['ok'] = ok && defRootOk && overlayOk && hideOk && linkOk && (report['entries'] as int) > 0 && (lan == null || report['lan_connected'] == true) && (app.native?.available ?? true);
  } catch (e, st) {
    report['error'] = '$e\n$st';
    report['ok'] = false;
    log('error: $e\n$st');
  }
  await sub.cancel();
  File(p.join(out.path, 'report.json')).writeAsStringSync(const JsonEncoder.withIndent('  ').convert(report));
  log('autotest done: ok=${report['ok']}');
  // 不关主窗口、直接带退出码退出：关窗口时程序按正常退出（退出码 0），CI 就看不出测试没通过
  await app.quit(closeWindow: false);
  exit(report['ok'] == true ? 0 : 1);
}

/// 本地模型实测（CI 在 Windows 上跑）：用应用自己的下载器下载模型，把 WAV 当作对方的声音，
/// 跑完整的识别 → 实时翻译 → 整句翻译，检查识别出的关键词和译文语种，写报告后退出。
///
/// cases.json：`[{"asr": "parakeet-v2", "mt": "hy-mt3-1.8b-q4", "source": "en", "target": "zh",
///               "wav": "C:/x/en.wav", "expect": ["research", "permafrost"]}]`
Future<void> runModelTest(AppServices app, String outDir, String casesPath) async {
  final out = Directory(outDir)..createSync(recursive: true);
  final logFile = File(p.join(out.path, 'modeltest.log'));
  void log(String s) {
    final line = '[${DateTime.now().toIso8601String()}] $s';
    logFile.writeAsStringSync('$line\n', mode: FileMode.append);
    stdout.writeln(line);
  }

  final report = <String, dynamic>{'cases': <Map<String, dynamic>>[]};
  final sub = app.ctl.logStream.listen((l) => log('status: $l'));
  var allOk = true;
  try {
    final cases = (jsonDecode(File(casesPath).readAsStringSync()) as List).cast<Map<String, dynamic>>();
    app.settings
      ..set('asr.backend', 'local')
      ..set('translation.live_engine', 'local')
      ..set('translation.final_engine', 'local')
      ..set('general.auto_review', false)
      ..set('features.auto_answer', false)
      ..set('features.assistant_auto', false)
      ..set('audio.record', false);
    await app.applySettings();
    for (final c in cases) {
      final r = <String, dynamic>{...c};
      (report['cases'] as List).add(r);
      final ok = await _runModelCase(app, c, r, log);
      r['ok'] = ok;
      allOk = allOk && ok;
      log('case ${c['kind'] ?? c['asr']} ${c['source'] ?? ''}→${c['target'] ?? ''}: ${ok ? 'OK' : 'FAILED'}');
    }
  } catch (e, st) {
    report['error'] = '$e\n$st';
    allOk = false;
    log('error: $e\n$st');
  }
  report['ok'] = allOk;
  await sub.cancel();
  File(p.join(out.path, 'model_report.json')).writeAsStringSync(const JsonEncoder.withIndent('  ').convert(report));
  log('model test done: ok=$allOk');
  await app.quit(closeWindow: false);
  exit(allOk ? 0 : 1);
}

Future<bool> _runModelCase(AppServices app, Map<String, dynamic> c, Map<String, dynamic> r, void Function(String) log) async {
  if (c['kind'] == 'assistant') return _runAssistantCase(app, c, r, log);
  final asr = modelById(asStr(c['asr']));
  final mt = modelById(asStr(c['mt'], 'hy-mt3-1.8b-q4'));
  if (asr == null || mt == null) {
    r['error'] = '模型编号不对';
    return false;
  }
  // 1. 用应用自己的下载器下载（测试下载、续传和文件布局）
  for (final m in [asr, mt]) {
    if (app.models.installed(m)) continue;
    final sw = Stopwatch()..start();
    log('downloading ${m.id} (${m.sizeText})');
    await app.models.download(m);
    final job = app.models.jobs[m.id];
    if (job == null || job.error.isNotEmpty || !app.models.installed(m)) {
      r['error'] = '下载 ${m.id} 失败：${job?.error ?? '已取消'}';
      return false;
    }
    r['download_${m.id}_s'] = (sw.elapsedMilliseconds / 1000).toStringAsFixed(1);
    log('downloaded ${m.id} in ${r['download_${m.id}_s']} s');
  }
  // 2. 设置并开始会话（声音来自 WAV）
  final wav = asStr(c['wav']);
  final secs = readWav(wav).length / sampleRate;
  app.settings
    ..set('asr.local.model', asr.id)
    ..set('translation.local_model', mt.id)
    ..set('general.source_lang', asStr(c['source'], 'en'))
    ..set('general.target_lang', asStr(c['target'], 'zh'));
  app.ctl.testWavs = {Speaker.other: wav};
  // 模拟下载坏了的模型文件（截成 1 MB），检验自动修复 / 底层报错显示
  final corrupt = asStr(c['corrupt']);
  if (corrupt.isNotEmpty) {
    await app.ctl.unloadEngine();
    final f = File(app.models.store.file(asr, corrupt));
    final raf = f.openSync(mode: FileMode.append);
    raf.truncateSync(1024 * 1024);
    raf.closeSync();
    log('corrupted ${asr.id}/$corrupt → ${f.lengthSync()} bytes');
  }
  ModelStore.skipChecks = c['skip_check'] == true;
  final logStart = app.ctl.logLines.length;
  final sw = Stopwatch()..start();
  final started = await app.ctl.start();
  ModelStore.skipChecks = false;
  r['start_s'] = (sw.elapsedMilliseconds / 1000).toStringAsFixed(1);
  r['asr_device'] = app.ctl.engine?.device ?? '';
  r['mt_device'] = app.ctl.mt?.device ?? '';
  final statusLog = app.ctl.logLines.sublist(logStart.clamp(0, app.ctl.logLines.length)).join('\n');
  r['repaired'] = statusLog.contains('自动删除并重新下载') || statusLog.contains('自动重新下载');
  if (c['expect_fail'] == true) {
    // 期望启动失败，并且显示出底层原因（Windows 上从 native.log 取）
    await app.ctl.unloadEngine();
    r['status'] = app.state.status;
    final hasNative = app.state.status.contains('底层原因');
    r['native_reason'] = hasNative;
    log('expected failure: started=$started, status=${app.state.status}');
    return !started && (hasNative || !Platform.isWindows);
  }
  if (!started) {
    r['error'] = '会话没有开始：${app.state.status}';
    return false;
  }
  if (c['expect_repair'] == true && r['repaired'] != true) {
    r['error'] = '坏的模型文件没有被自动修复';
    await app.ctl.stop();
    return false;
  }
  log('started in ${r['start_s']} s, audio ${secs.toStringAsFixed(1)} s, asr ${r['asr_device']}, mt ${r['mt_device']}');
  // 3. 等声音放完，再等最后一句识别、翻译完（最多 120 秒）
  await Future<void>.delayed(Duration(milliseconds: (secs * 1000).round() + 2500));
  final deadline = DateTime.now().add(const Duration(seconds: 120));
  bool pending() => app.state.entries.any((e) => e.speaker == Speaker.other && (!e.isFinal || !e.transDone));
  while (DateTime.now().isBefore(deadline) && (pending() || app.state.entries.isEmpty)) {
    await Future<void>.delayed(const Duration(milliseconds: 500));
  }
  r['finish_after_audio_s'] = ((sw.elapsedMilliseconds / 1000) - secs - double.parse(r['start_s'] as String)).toStringAsFixed(1);
  final entries = [for (final e in app.state.entries) if (e.speaker == Speaker.other && e.isFinal) e];
  r['entries'] = [for (final e in entries) {'text': e.text, 'trans': e.trans, 'live': e.transLive}];
  await app.ctl.stop();
  await Future<void>.delayed(const Duration(seconds: 1));
  final text = entries.map((e) => e.text).join(' ');
  final trans = entries.map((e) => e.trans).join(' ');
  log('recognized: $text');
  log('translated: $trans');
  final expect = [for (final w in (c['expect'] as List? ?? const [])) asStr(w).toLowerCase()];
  final missing = [for (final w in expect) if (!text.toLowerCase().contains(w)) w];
  r['missing_words'] = missing;
  final target = asStr(c['target'], 'zh');
  final cjk = RegExp(r'[\u4e00-\u9fff]');
  final transOk = trans.trim().isNotEmpty && (['zh', 'ja', 'yue'].contains(target) ? cjk.hasMatch(trans) : RegExp('[A-Za-z]').hasMatch(trans));
  r['translation_ok'] = transOk;
  // 关键词允许错一个（识别模型偶尔会把专有名词写错）
  return entries.isNotEmpty && missing.length <= (expect.length > 3 ? 1 : 0) && transOk;
}

/// 没有大模型时的表达助手：卡壳提示用本地小模型，中译英用本地翻译模型。
Future<bool> _runAssistantCase(AppServices app, Map<String, dynamic> c, Map<String, dynamic> r, void Function(String) log) async {
  final spec = modelById(asStr(c['llm'], 'qwen3.5-2b-q4'));
  if (spec == null) {
    r['error'] = '模型编号不对';
    return false;
  }
  if (!app.models.installed(spec)) {
    final sw = Stopwatch()..start();
    log('downloading ${spec.id} (${spec.sizeText})');
    await app.models.download(spec);
    final job = app.models.jobs[spec.id];
    if (job == null || job.error.isNotEmpty || !app.models.installed(spec)) {
      r['error'] = '下载 ${spec.id} 失败：${job?.error ?? '已取消'}';
      return false;
    }
    r['download_s'] = (sw.elapsedMilliseconds / 1000).toStringAsFixed(1);
  }
  r['cloud_ready'] = app.llm.ready('assistant');
  // 场景：英语面试（前面几项把会议语言改成了中文，这里改回来；会议语言是中文时提示本来就该写中文）
  app.settings
    ..set('general.mode', 'interview')
    ..set('general.source_lang', asStr(c['source'], 'en'))
    ..set('general.target_lang', asStr(c['target'], 'zh'));
  final sw = Stopwatch()..start();
  final loaded = await app.ctl.ensureLocalLlm();
  r['load_s'] = (sw.elapsedMilliseconds / 1000).toStringAsFixed(1);
  r['device'] = app.ctl.assistantLlm?.device ?? '';
  if (!loaded) {
    r['error'] = '本地小模型加载失败：${app.state.status}';
    return false;
  }
  log('local llm loaded in ${r['load_s']} s on ${r['device']}');
  // 卡壳提示：没有大模型，走本地小模型。先放一个问题和说了一半的回答
  app.state.putEntry(Entry(id: 9001, speaker: Speaker.other, t0: 0, t1: 3, isFinal: true, text: 'How do you correct the precipitation input for high mountain basins?'));
  app.state.putEntry(Entry(id: 9002, speaker: Speaker.me, t0: 4, t1: 6, isFinal: true, text: 'We mainly use gauge observations and the'));
  sw.reset();
  await app.ctl.fireHint('话说到一半停住了', force: true);
  r['hint_s'] = (sw.elapsedMilliseconds / 1000).toStringAsFixed(1);
  r['hint_title'] = app.state.hintTitle;
  r['hint'] = app.state.hintText;
  log('hint (${r['hint_s']} s): ${app.state.hintText}');
  // 第一条编号就是英文接着说的话（不是术语表里的那条）
  final first = firstNumbered(app.state.hintText);
  r['hint_first'] = first;
  final hintOk = RegExp('[A-Za-z]{3,}').hasMatch(first) && !hasCjk(first) && app.state.hintTitle != '错误';
  // 中译英：本地翻译模型
  sw.reset();
  await app.ctl.express(asStr(c['express'], '这个方法在高海拔地区更稳健'));
  final deadline = DateTime.now().add(const Duration(seconds: 90));
  while (DateTime.now().isBefore(deadline) && (app.state.hintText == '…' || !app.state.hintTitle.startsWith('中译英'))) {
    await Future<void>.delayed(const Duration(milliseconds: 300));
  }
  r['express_s'] = (sw.elapsedMilliseconds / 1000).toStringAsFixed(1);
  final expr = app.state.hintText.split('\n').first.trim();
  r['express'] = expr;
  log('express (${r['express_s']} s): $expr');
  final exprOk = RegExp('[A-Za-z]{3,}').hasMatch(expr) && !hasCjk(expr);
  r['hint_ok'] = hintOk;
  r['express_ok'] = exprOk;
  return hintOk && exprOk;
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
