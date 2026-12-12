import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../audio/capture.dart';
import '../audio/mobile_capture.dart';
import '../audio/win_capture.dart';
import '../core/controller.dart';
import '../core/glossary.dart';
import '../core/live_state.dart';
import '../core/paths.dart';
import '../core/settings.dart';
import '../core/util.dart';
import '../lan/lan_client.dart';
import '../lan/lan_server.dart';
import '../llm/llm.dart';
import '../win/desktop_shell.dart';
import '../win/native.dart';
import '../win/native_log.dart';
import '../win/overlay_manager.dart';
import 'linkhub_service.dart';
import 'model_jobs.dart';
import 'platform_impl.dart';

/// 命令行参数（测试和高级用法）。
class CliOptions {
  CliOptions(List<String> args) {
    for (final a in args) {
      if (a.toLowerCase().startsWith('interviewmate://')) {
        link = a;
        continue;
      }
      final i = a.indexOf('=');
      final k = (i < 0 ? a : a.substring(0, i)).replaceFirst(RegExp(r'^--?'), '');
      values[k] = i < 0 ? '' : a.substring(i + 1);
    }
  }

  final Map<String, String> values = {};

  bool has(String k) => values.containsKey(k);

  String? get(String k) => values[k];

  /// 演示：不录音，播放内置的面试对话。
  bool get demo => has('demo');

  /// 自动测试：跑演示、截图、写报告后退出（CI 用）。
  String? get autotest => get('autotest');

  /// 数据文件夹（默认见 AppPaths）。
  String? get dataDir => get('data');

  /// 用 WAV 文件代替真实声音。
  String? get wavOther => get('wav-other');
  String? get wavMe => get('wav-me');

  double get demoSpeed => double.tryParse(get('speed') ?? '') ?? 1.0;

  /// 在电脑上用手机界面运行（调试手机端布局用）。
  bool get phoneUi => has('phone-ui');

  /// 被 interviewmate:// 链接启动时的链接。
  String? link;
}

/// 整个应用共享的对象。
class AppServices {
  AppServices._(this.desktop, this.paths, this.settings, this.opts);

  final bool desktop;
  final AppPaths paths;
  final Settings settings;
  final CliOptions opts;

  /// 本机会话的实时状态（电脑端、手机独立同传）。
  final LiveState state = LiveState();

  /// 手机连电脑时显示电脑推来的内容。
  final LiveState remote = LiveState();
  late final LlmService llm = LlmService(settings);
  late final Controller ctl;
  late final ModelJobs models;
  late final LinkHubService linkhub;
  final Tts tts = FlutterTtsImpl();

  /// 界面跳转（链接打开记录等）：records 记录页，records:<记录文件夹名> 打开某次记录。
  final ValueNotifier<String?> nav = ValueNotifier(null);

  WinNative? native;
  OverlayManager? overlays;
  DesktopShell? shell;
  LanServer? lan;
  LanClient? lanClient;
  bool _quitting = false;

  static bool get isDesktop => Platform.isWindows || Platform.isLinux || Platform.isMacOS;

  static Future<AppServices> init(List<String> args) async {
    final opts = CliOptions(args);
    final desktop = isDesktop && !opts.phoneUi;
    String root;
    if (opts.dataDir != null && opts.dataDir!.isNotEmpty) {
      root = opts.dataDir!;
    } else if (Platform.isWindows) {
      root = AppPaths.windowsRoot();
    } else if (isDesktop) {
      root = p.join((await getApplicationSupportDirectory()).path);
    } else {
      root = (await getApplicationSupportDirectory()).path;
    }
    var paths = AppPaths(root)..ensure();
    final settings = Settings(paths.settings, mobile: !desktop);
    await settings.load();
    final modelsDir = settings.str('models.dir');
    if (modelsDir.isNotEmpty) {
      paths = AppPaths(root, modelsOverride: modelsDir)..ensure();
    }
    // 识别库等原生组件的出错原因记到 logs/native.log（要在加载它们之前）
    NativeLog.start(paths.logs, force: Platform.environment['IM_NATIVE_LOG'] == '1');
    final s = AppServices._(desktop, paths, settings, opts);
    await s._firstRun();
    s.models = ModelJobs(settings, () => s.paths.models);
    s._createController();
    s._startLogFile();
    return s;
  }

  IOSink? _log;

  /// 运行记录写到 logs/interviewmate.log（超过 2 MB 换新文件，旧的留一份），出问题时可以把它发出来。
  void _startLogFile() {
    try {
      final f = File(p.join(paths.logs, 'interviewmate.log'));
      if (f.existsSync() && f.lengthSync() > 2 * 1024 * 1024) {
        final old = File(p.join(paths.logs, 'interviewmate.old.log'));
        if (old.existsSync()) old.deleteSync();
        f.renameSync(old.path);
      }
      _log = f.openWrite(mode: FileMode.append);
      _log!.writeln('==== ${stamp(DateTime.now())} InterviewMate $appVersion（${Platform.operatingSystem} ${Platform.operatingSystemVersion}），数据文件夹 ${paths.root}');
      ctl.logStream.listen((l) => _log?.writeln(l));
    } catch (e) {
      debugPrint('log file: $e');
    }
  }

  /// 意外错误写到 logs/crash.log（带调用栈）。
  void logError(Object error, StackTrace? stack) {
    try {
      File(p.join(paths.logs, 'crash.log')).writeAsStringSync('==== ${stamp(DateTime.now())} $appVersion\n$error\n${stack ?? ''}\n', mode: FileMode.append);
      _log?.writeln('[错误] $error');
    } catch (_) {}
  }

  /// 第一次运行：复制默认术语表、语音检测模型、知识库说明。
  Future<void> _firstRun() async {
    final g = File(paths.glossary);
    if (!g.existsSync()) {
      try {
        g.writeAsStringSync(await rootBundle.loadString('assets/glossary.yaml'));
      } catch (_) {}
    }
    final vad = File(paths.vadModel);
    if (!vad.existsSync() || vad.lengthSync() < 1000) {
      try {
        final bd = await rootBundle.load('assets/models/silero_vad.onnx');
        vad.parent.createSync(recursive: true);
        vad.writeAsBytesSync(bd.buffer.asUint8List(bd.offsetInBytes, bd.lengthInBytes));
      } catch (_) {}
    }
    final readme = File(p.join(paths.knowledge, 'README.txt'));
    if (!readme.existsSync()) {
      readme.writeAsStringSync(
        '把你的简历、研究陈述、论文摘要、项目介绍、想重点讲的经历等放在这个文件夹里（支持 .md / .txt / .pdf）。\n'
        'AI 回答、卡壳提示、模拟面试和复盘都会参考这些资料，回答会更贴合你的真实经历。\n'
        '本说明文件不会被读取。\n',
      );
    }
  }

  void _createController() {
    AudioCapture? cap;
    if (Platform.isWindows) {
      native = WinNative.instance;
      if (native!.available) cap = WinCapture(native!);
    } else if (Platform.isAndroid || Platform.isIOS) {
      cap = MobileCapture();
    }
    ctl = Controller(
      settings: settings,
      paths: paths,
      state: state,
      llm: llm,
      capture: cap,
      phone: !desktop,
      tts: tts,
      pdfReader: readPdfText,
    );
    ctl.demoSpeed = opts.demoSpeed;
    final wavs = <String, String>{};
    if (opts.wavOther != null) wavs[Speaker.other] = opts.wavOther!;
    if (opts.wavMe != null) wavs[Speaker.me] = opts.wavMe!;
    ctl.testWavs = wavs;
    unawaited(ctl.reloadGlossary());
    linkhub = LinkHubService(settings: settings, paths: paths, ctl: ctl, appVersion: appVersion, desktop: desktop);
    ctl.onSessionFinished = linkhub.sessionFinished;
  }

  Glossary get glossary => ctl.glossary;

  /// 电脑端：浮窗、快捷键、托盘、手机连接服务。界面起来后调用。
  Future<void> startDesktop({required void Function() showWindow}) async {
    if (!desktop) return;
    final n = native;
    if (n != null && n.available) {
      overlays = OverlayManager(native: n, settings: settings, state: state, glossary: () => ctl.glossary, onStatus: ctl.status);
      overlays!.start();
      shell = DesktopShell(native: n, settings: settings, ctl: ctl, overlays: overlays!, onShowWindow: showWindow, onQuit: quit);
      shell!
        ..onSaveExpression = saveExpression
        ..onLink = (l) => unawaited(handleLink(l));
      shell!.start();
      _showWindow = showWindow;
      if (settings.flag('linkhub.register_scheme', true)) {
        n.registerScheme('interviewmate', 'InterviewMate', '"${Platform.resolvedExecutable}" "%1"');
      }
      final bad = shell!.hotkeyStatus.values.where((v) => v.isNotEmpty && v != '未设置').length;
      if (bad > 0) ctl.status('有 $bad 个快捷键注册失败（可能被其他软件占用），请在 设置 → 快捷键 里更换。');
    } else if (Platform.isWindows) {
      ctl.status('Windows 原生组件加载失败，浮窗和快捷键不可用：${n?.lastError ?? ''}');
    }
    if (settings.flag('lan.enabled', true)) await startLan();
    linkhub.start();
    ctl.status('InterviewMate 已就绪。数据文件夹：${paths.root}');
  }

  void Function()? _showWindow;

  /// 最近收到的链接（自动测试检查第二次启动转来的链接）。
  String? lastLink;

  /// 收藏表达助手当前的英文表达到 HydroSpeak 句子本（快捷键、按钮、手机遥控）。
  String saveExpression() {
    final msg = linkhub.saveExpression();
    ctl.status(msg);
    return msg;
  }

  /// interviewmate:// 链接：session?id= 打开记录，records 记录页，start?mode=meeting&title=&meeting= 开始会话。
  Future<void> handleLink(String link) async {
    lastLink = link;
    final l = AppLink.parse(link);
    if (l == null) return;
    void show() {
      if (shell?.uiHidden ?? false) shell!.setUiHidden(false);
      _showWindow?.call();
    }

    switch (l.action) {
      case 'session':
        show();
        nav.value = 'records:${l.params['id'] ?? ''}';
      case 'records':
        show();
        nav.value = 'records';
      case 'start':
        final title = (l.params['title'] ?? '').trim();
        final meeting = (l.params['meeting'] ?? '').trim();
        if (ctl.running || ctl.starting) {
          // 已经在同传：这次的记录记上会议名和 ResearchNote 会议，结束时发过去
          final s = ctl.session;
          if (s != null) {
            if (title.isNotEmpty && s.title.isEmpty) s.title = title;
            if (meeting.isNotEmpty) s.extraMeta['rn_meeting'] = meeting;
            s.writeMeta();
          }
          ctl.status('已经在同传中${meeting.isNotEmpty ? '，结束后逐句记录发到 ResearchNote 的这场会议' : ''}');
          return;
        }
        final mode = l.params['mode'] ?? '';
        if ((mode == 'meeting' || mode == 'interview') && settings.str('general.mode') != mode) {
          settings.set('general.mode', mode);
          await settings.commit();
        }
        ctl.nextTitle = title;
        ctl.nextMeta = {if (meeting.isNotEmpty) 'rn_meeting': meeting, 'started_by': 'link'};
        await ctl.start();
      default:
        show();
        ctl.status('不认识的链接：$link');
    }
  }

  Future<void> startLan() async {
    lan ??= LanServer(
      settings: settings,
      state: state,
      llm: llm,
      glossary: () => ctl.glossary,
      onCommand: _onRemoteCommand,
      onStatus: ctl.status,
    );
    await lan!.start();
  }

  Future<void> stopLan() async => lan?.stop();

  void _onRemoteCommand(String action, String text) {
    if (action == 'express') {
      ctl.express(text);
      return;
    }
    final sh = shell;
    if (sh != null) {
      sh.run(action);
      return;
    }
    switch (action) {
      case 'save_expression':
        saveExpression();
      case 'ai_answer_now':
        ctl.answerNow();
      case 'toggle_auto_answer':
        ctl.toggleAutoAnswer();
      case 'history_prev':
        ctl.moveSelection(1);
      case 'history_next':
        ctl.moveSelection(-1);
      case 'assistant_help_now':
        ctl.fireHint('我主动求助', force: true);
      case 'quick_phrases':
        ctl.quickPhrases();
      case 'toggle_running':
        ctl.toggleRunning();
      case 'mock_next':
        ctl.mock.next();
    }
  }

  /// 设置保存后：快捷键、浮窗、局域网、开关立即生效；识别和模型下次开始时生效。
  Future<String> applySettings() async {
    await ctl.reloadGlossary();
    ctl.autoAnswer = settings.flag('features.auto_answer', desktop);
    ctl.assistantAuto = settings.flag('features.assistant_auto', desktop);
    ctl.clearErrors();
    ctl.flagsChanged();
    var msg = '设置已保存。识别方式、本地模型等改动在下次点“开始”时生效。';
    if (shell != null) {
      final bad = shell!.registerHotkeys();
      if (bad > 0) msg += ' 有 $bad 个快捷键注册失败，请更换。';
      native?.mainCloseToTray(settings.flag('general.close_to_tray', true));
    }
    overlays?.applyExclude();
    overlays?.markDirty();
    if (desktop) {
      linkhub.start();
      final want = settings.flag('lan.enabled', true);
      if (want && (lan == null || !lan!.running || lan!.port != settings.integer('lan.port', 8796))) {
        await lan?.stop();
        await startLan();
      } else if (!want && lan?.running == true) {
        await lan!.stop();
      }
    }
    ctl.status(msg);
    return msg;
  }

  /// 退出：停止会话、保存记录、关闭浮窗和托盘。
  Future<void> quit({bool closeWindow = true}) async {
    if (_quitting) return;
    _quitting = true;
    try {
      overlays?.saveGeometry();
      await ctl.shutdown().timeout(const Duration(seconds: 20));
    } catch (e) {
      debugPrint('shutdown: $e');
    }
    try {
      linkhub.stop();
      await settings.save();
      await lan?.stop();
      await lanClient?.close();
      shell?.dispose();
      overlays?.dispose();
      native?.shutdown();
    } catch (e) {
      debugPrint('quit: $e');
    }
    try {
      _log?.writeln('==== ${stamp(DateTime.now())} 退出');
      await _log?.flush();
      await _log?.close();
    } catch (_) {}
    _log = null;
    if (!closeWindow) return;
    if (Platform.isWindows && native != null) {
      native!.mainClose();
    } else {
      await SystemNavigator.pop();
      exit(0);
    }
  }

  String get version => appVersion;

  Map<String, dynamic> diagnostics() => {
    'version': appVersion,
    'platform': Platform.operatingSystem,
    'os': Platform.operatingSystemVersion,
    'data': paths.root,
    'native': native?.available ?? false,
    'native_error': native?.loadError ?? '',
    'lan': lan?.running ?? false,
    'lan_port': lan?.port,
    'ips': lan?.ips ?? const [],
    'time': stamp(DateTime.now()),
  };
}
