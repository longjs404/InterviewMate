import 'package:longjs_linkhub/plans.dart' as shared;
import 'dart:async';
import 'dart:io';
import 'dart:ui';

import 'package:material_ui/material_ui.dart';

import 'app/autotest.dart';
import 'app/services.dart';
import 'desktop/desktop_home.dart';
import 'mobile/mobile_home.dart';
import 'ui/common.dart';

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  final app = await AppServices.init(args);
  // 意外错误记到 logs/crash.log，程序继续运行
  FlutterError.onError = (d) {
    FlutterError.presentError(d);
    app.logError(d.exception, d.stack);
  };
  PlatformDispatcher.instance.onError = (e, st) {
    app.logError(e, st);
    return true;
  };
  runApp(InterviewMateApp(app));
}

class InterviewMateApp extends StatefulWidget {
  const InterviewMateApp(this.app, {super.key});

  final AppServices app;

  @override
  State<InterviewMateApp> createState() => _InterviewMateAppState();
}

class _InterviewMateAppState extends State<InterviewMateApp> {
  AppLifecycleListener? _life;

  AppServices get app => widget.app;

  @override
  void initState() {
    super.initState();
    if (app.desktop) {
      // 关闭窗口（不是隐藏到托盘）时先停止会话、保存记录
      _life = AppLifecycleListener(
        onExitRequested: () async {
          await app.quit(closeWindow: false);
          return AppExitResponse.exit;
        },
      );
      WidgetsBinding.instance.addPostFrameCallback((_) => _startDesktop());
    }
  }

  Future<void> _startDesktop() async {
    await app.startDesktop(showWindow: () => app.native?.mainShow(1));
    final opts = app.opts;
    if (opts.get('model-test') != null) {
      final dir = opts.get('model-test')!;
      unawaited(runModelTest(app, dir.isEmpty ? '${app.paths.root}${Platform.pathSeparator}modeltest' : dir, opts.get('model-cases') ?? 'cases.json'));
      return;
    }
    if (opts.autotest != null) {
      unawaited(runAutotest(app, opts.autotest!.isEmpty ? '${app.paths.root}${Platform.pathSeparator}autotest' : opts.autotest!));
      return;
    }
    if (Platform.isWindows && app.settings.flag('general.start_minimized') && app.shell?.started == true) {
      app.native?.mainShow(0);
    }
    if (opts.demo) {
      await app.ctl.start(demo: true);
    } else if (opts.link != null) {
      await app.handleLink(opts.link!);
    } else if (app.settings.flag('general.auto_start') || opts.wavOther != null) {
      await app.ctl.start();
    }
  }

  @override
  void dispose() {
    _life?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'InterviewMate',
    debugShowCheckedModeBanner: false,
    theme: appTheme(),
    home: app.desktop
        ? shared.PlanFrame(root: app.linkhub.enabled ? app.linkhub.dir : '', compact: true, child: DesktopHome(app))
        : MobileHome(app),
  );
}
