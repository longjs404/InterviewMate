import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:interviewmate/app/services.dart';
import 'package:interviewmate/core/live_state.dart';
import 'package:interviewmate/desktop/desktop_home.dart';
import 'package:interviewmate/mobile/face_page.dart';
import 'package:interviewmate/mobile/mobile_home.dart';
import 'package:interviewmate/mobile/viewer_page.dart';
import 'package:interviewmate/ui/common.dart';
import 'package:interviewmate/ui/settings/settings_page.dart';
import 'package:material_ui/material_ui.dart';

import 'panel_render_test.dart' show loadCjkFont, sampleState;

final _out = Directory('test/_out')..createSync(recursive: true);

final _key = GlobalKey();

Future<void> setSize(WidgetTester tester, Size size) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  await tester.binding.setSurfaceSize(size);
}

Widget wrap(Widget w) => RepaintBoundary(key: _key, child: MaterialApp(debugShowCheckedModeBanner: false, theme: appTheme(), home: w));

Future<void> shot(WidgetTester tester, String name) async {
  await tester.pump(const Duration(milliseconds: 300));
  final ro = _key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  final img = await tester.runAsync(() => ro.toImage(pixelRatio: 1));
  final bd = await tester.runAsync(() => img!.toByteData(format: ui.ImageByteFormat.png));
  File('${_out.path}/$name.png').writeAsBytesSync(bd!.buffer.asUint8List());
}

void copyState(LiveState from, LiveState to) {
  to.applySnapshot(from.snapshot());
  to.changed();
}

void main() {
  late AppServices app;
  late Directory dataDir;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadCjkFont();
  });

  setUp(() async {
    dataDir = Directory.systemTemp.createTempSync('im_ui_');
    // 关掉局域网，避免占端口
    File('${dataDir.path}/settings.json').writeAsStringSync('{"lan": {"enabled": false}}');
  });

  tearDown(() async {
    await app.ctl.shutdown();
    await Future<void>.delayed(const Duration(milliseconds: 200));
    try {
      dataDir.deleteSync(recursive: true);
    } catch (_) {}
  });

  testWidgets('电脑主窗口各页', (tester) async {
    await setSize(tester, const Size(1280, 820));
    app = (await tester.runAsync(() => AppServices.init(['--data=${dataDir.path}'])))!;
    copyState(sampleState(), app.state);
    await tester.pumpWidget(wrap(DesktopHome(app)));
    await tester.pump();
    await shot(tester, 'ui_desktop_dashboard');
    for (final (label, name) in [('实时', 'live'), ('记录', 'records'), ('模型', 'models'), ('手机', 'phone'), ('设置', 'settings')]) {
      await tester.tap(find.text(label).first);
      await tester.pump(const Duration(milliseconds: 200));
      await shot(tester, 'ui_desktop_$name');
    }
    // 设置的几个分类
    for (final sec in ['大模型', '语音识别', '浮窗显示', '术语表', '联动']) {
      await tester.tap(find.text(sec).first);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
      await tester.pump();
      await shot(tester, 'ui_desktop_settings_$sec');
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('手机首页和横屏翻译页', (tester) async {
    await setSize(tester, const Size(390, 844));
    app = (await tester.runAsync(() => AppServices.init(['--data=${dataDir.path}', '--phone-ui'])))!;
    await tester.pumpWidget(wrap(MobileHome(app)));
    await tester.pump();
    await shot(tester, 'ui_mobile_home');

    // 设置 → 手机显示
    await tester.pumpWidget(wrap(Scaffold(body: SettingsPage(app))));
    await tester.pump();
    await shot(tester, 'ui_mobile_settings');
    await tester.tap(find.text('手机显示'));
    await tester.pumpAndSettle();
    await shot(tester, 'ui_mobile_settings_pages');
    // 设置详情页是压在导航栈上的，先整个卸掉再看翻译页
    await tester.pumpWidget(const SizedBox());
    await tester.pump();

    await setSize(tester, const Size(844, 390));
    copyState(sampleState(), app.remote);
    await tester.pumpWidget(wrap(ViewerPage(app, remote: true)));
    await tester.pump();
    await shot(tester, 'ui_mobile_viewer_caption_bars');
    await tester.pump(const Duration(seconds: 5));
    await shot(tester, 'ui_mobile_viewer_caption');
    for (var i = 1; i < 4; i++) {
      await tester.drag(find.byType(PageView), const Offset(-700, 0));
      await tester.pumpAndSettle(const Duration(milliseconds: 100));
      await shot(tester, 'ui_mobile_viewer_page$i');
    }
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
    SystemChrome.setPreferredOrientations(DeviceOrientation.values);
    expect(tester.takeException(), isNull);
  });

  testWidgets('手机面对面翻译页（竖屏）', (tester) async {
    await setSize(tester, const Size(390, 844));
    app = (await tester.runAsync(() => AppServices.init(['--data=${dataDir.path}', '--phone-ui'])))!;
    await tester.pumpWidget(wrap(FacePage(app)));
    await tester.pump();
    expect(app.ctl.faceToFace, isTrue);
    await shot(tester, 'ui_mobile_face_empty');
    var id = 100;
    Entry line(String who, String text, String trans) =>
        Entry(id: id++, speaker: who, t0: 0, t1: 1, text: text, trans: trans, isFinal: true, transDone: true);
    for (final e in [
      line(Speaker.other, 'Excuse me, could you tell me how to get to the train station?', '打扰一下，请问去火车站怎么走？'),
      line(Speaker.me, '往前走两个路口然后右转，大概十分钟。', 'Go straight for two blocks and turn right. It takes about ten minutes.'),
      line(Speaker.other, 'Thank you so much. Is there a coffee shop nearby?', '太感谢了。附近有咖啡店吗？'),
      line(Speaker.me, '火车站对面就有一家。', 'There is one right across from the train station.'),
    ]) {
      app.state.putEntry(e);
    }
    await tester.pump();
    await shot(tester, 'ui_mobile_face');
    // 手动指定谁在说，再改回自动
    await tester.tap(find.text('对方说'));
    await tester.pump();
    expect(app.ctl.f2fSpeaker, Speaker.other);
    await tester.tap(find.text('自动'));
    await tester.pump();
    expect(app.ctl.f2fSpeaker, 'auto');
    // 常用句：点一句当作我说的
    await tester.tap(find.text('常用句'));
    await tester.pumpAndSettle();
    await shot(tester, 'ui_mobile_face_phrases');
    await tester.tap(find.text('谢谢！'));
    await tester.pumpAndSettle();
    expect(app.state.entries.last.text, '谢谢！');
    expect(app.state.entries.last.speaker, Speaker.me);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
    expect(app.ctl.faceToFace, isFalse);
    SystemChrome.setPreferredOrientations(DeviceOrientation.values);
    expect(tester.takeException(), isNull);
  });
}
