import 'dart:async';

import '../core/controller.dart';
import '../core/settings.dart';
import 'hotkeys.dart';
import 'native.dart';
import 'overlay_manager.dart';

/// Windows：全局快捷键、托盘、中译英输入框、关闭到托盘。
class DesktopShell {
  DesktopShell({required this.native, required this.settings, required this.ctl, required this.overlays, required this.onShowWindow, required this.onQuit});

  final WinNative native;
  final Settings settings;
  final Controller ctl;
  final OverlayManager overlays;
  final void Function() onShowWindow;
  final Future<void> Function() onQuit;

  /// 每个快捷键的注册结果：空字符串表示成功，否则是失败原因。
  final Map<String, String> hotkeyStatus = {};
  final List<String> _actions = actionNames.keys.toList();
  StreamSubscription<NativeEvent>? _sub;
  StreamSubscription<void>? _flagSub;
  bool _wasRunning = false;
  bool _balloonShown = false;

  /// 浮窗是开始会话时自动锁定的（结束后自动解锁）；手动锁定的不动。
  bool _autoLocked = false;

  /// 一键隐藏了全部界面（浮窗、主界面、输入框）；托盘、快捷键和手机照常工作。
  bool uiHidden = false;
  bool _mainWasVisible = false;

  /// 收藏当前表达（快捷键 / 按钮）。
  void Function()? onSaveExpression;

  /// 第二次启动转来的 interviewmate:// 链接。
  void Function(String link)? onLink;
  String _trayKey = '';
  Timer? _trayTimer;
  bool started = false;

  void start() {
    if (!native.available || started) return;
    started = true;
    registerHotkeys();
    native.trayShow('InterviewMate · 未开始');
    native.mainCloseToTray(settings.flag('general.close_to_tray', true));
    _sub = native.events.listen(_onEvent);
    _flagSub = ctl.flags.stream.listen((_) => updateTray());
    ctl.state.addListener(_onState);
    updateTray();
  }

  void dispose() {
    _sub?.cancel();
    _flagSub?.cancel();
    _trayTimer?.cancel();
    ctl.state.removeListener(_onState);
    if (started) {
      native.hotkeyUnregisterAll();
      native.trayHide();
    }
    started = false;
  }

  // ---------------------------------------------------------------- 快捷键
  /// 按设置重新注册全部快捷键，返回失败的个数。
  int registerHotkeys() {
    hotkeyStatus.clear();
    if (!native.available) return 0;
    native.hotkeyUnregisterAll();
    var bad = 0;
    for (var i = 0; i < _actions.length; i++) {
      final a = _actions[i];
      final spec = settings.str('hotkeys.$a').trim();
      if (spec.isEmpty) {
        hotkeyStatus[a] = '未设置';
        continue;
      }
      try {
        final (mods, vk) = parseHotkey(spec);
        final r = native.hotkeyRegister(i + 1, mods, vk);
        if (r == 1) {
          hotkeyStatus[a] = '';
        } else {
          bad++;
          hotkeyStatus[a] = r == -1409 ? '已被其他程序占用' : '注册失败（错误码 ${-r}）';
        }
      } on FormatException catch (e) {
        bad++;
        hotkeyStatus[a] = e.message;
      }
    }
    return bad;
  }

  /// 执行一个快捷键动作（也给控制面板按钮和手机遥控用）。
  void run(String action) {
    switch (action) {
      case 'toggle_translation':
        overlays.toggleVisible('translation');
      case 'toggle_history':
        overlays.toggleVisible('history');
      case 'toggle_answer':
        overlays.toggleVisible('answer');
      case 'toggle_assistant':
        overlays.toggleVisible('assistant');
      case 'toggle_all':
        overlays.toggleAll();
      case 'ai_answer_now':
        ctl.answerNow();
      case 'toggle_auto_answer':
        ctl.toggleAutoAnswer();
      case 'history_prev':
        ctl.moveSelection(1);
      case 'history_next':
        ctl.moveSelection(-1);
      case 'assistant_input':
        native.inputShow('中译英：输入想说的中文，回车获取地道英文表达（Esc 关闭）', '');
      case 'assistant_help_now':
        ctl.fireHint('我主动求助', force: true);
      case 'quick_phrases':
        ctl.quickPhrases();
      case 'font_bigger':
        overlays.changeFont(1);
      case 'font_smaller':
        overlays.changeFont(-1);
      case 'toggle_lock':
        _autoLocked = false;
        overlays.toggleLock();
      case 'hide_ui':
        toggleHideUi();
      case 'save_expression':
        onSaveExpression?.call();
      case 'toggle_running':
        ctl.toggleRunning();
      case 'mock_toggle':
        ctl.mock.toggle();
      case 'mock_next':
        ctl.mock.next();
    }
  }

  // ---------------------------------------------------------------- 一键隐藏
  void toggleHideUi() => setUiHidden(!uiHidden);

  /// 隐藏：浮窗、主界面、中译英输入框全部收起，识别、翻译和手机推送照常进行；再按一次（或点托盘图标）恢复。
  void setUiHidden(bool v) {
    if (v == uiHidden) return;
    uiHidden = v;
    if (v) {
      _mainWasVisible = native.mainVisible;
      native.inputHide();
      overlays.setHiddenByUser(true);
      if (_mainWasVisible) native.mainShow(0);
      ctl.status('界面已全部隐藏，识别、翻译和手机推送照常进行。按 ${settings.str('hotkeys.hide_ui', 'Ctrl+Alt+X')} 或点托盘图标恢复');
    } else {
      overlays.setHiddenByUser(false);
      if (_mainWasVisible) onShowWindow();
      ctl.status('界面已恢复');
    }
    ctl.state.pcHidden = v;
    ctl.state.metaChanged();
    _trayKey = '';
    updateTray();
  }

  // ---------------------------------------------------------------- 托盘
  static const _mShow = 1, _mRun = 2, _mMock = 3, _mLock = 4, _mHide = 5, _mReset = 6, _mHideUi = 7, _mQuit = 9;

  void _onState() {
    final st = ctl.state;
    if (st.running && !_wasRunning && settings.flag('display.lock_on_start') && !overlays.locked) {
      overlays.setLocked(true);
      _autoLocked = true;
    } else if (!st.running && _wasRunning && _autoLocked) {
      // 会话结束：自动锁上的浮窗解锁，可以直接拖动
      _autoLocked = false;
      if (overlays.locked) overlays.setLocked(false);
    }
    _wasRunning = st.running;
    // 托盘提示不用每次都改，变化时再改
    _trayTimer ??= Timer(const Duration(milliseconds: 300), () {
      _trayTimer = null;
      updateTray();
    });
  }

  void updateTray() {
    if (!started) return;
    final st = ctl.state;
    final mock = ctl.mock.active;
    final s = st.starting ? 0 : (mock ? 3 : (st.running ? 1 : 0));
    var tip = st.starting ? 'InterviewMate · 启动中' : (mock ? 'InterviewMate · 模拟面试' : (st.running ? 'InterviewMate · 识别中' : 'InterviewMate · 未开始'));
    if (uiHidden) tip += '（界面已隐藏，单击恢复）';
    final key = '$s|$tip|${st.running}|$mock|${overlays.locked}|${overlays.anyShown}|$uiHidden';
    if (key == _trayKey) return;
    _trayKey = key;
    native.trayState(s);
    native.trayTip(tip);
    native.trayMenu([
      (_mShow, 0, '打开主界面'),
      (_mHideUi, uiHidden ? 1 : 0, '一键隐藏全部界面（手机照常接收）'),
      (0, 4, ''),
      (_mRun, st.starting ? 2 : 0, st.running && !mock ? '停止会话' : '开始会话'),
      (_mMock, st.starting ? 2 : 0, mock ? '结束模拟面试' : '开始模拟面试'),
      (0, 4, ''),
      (_mLock, overlays.locked ? 1 : 0, '锁定浮窗（鼠标穿透）'),
      (_mHide, overlays.anyShown ? 0 : 1, '隐藏全部浮窗'),
      (_mReset, 0, '浮窗恢复默认位置'),
      (0, 4, ''),
      (_mQuit, 0, '退出'),
    ]);
  }

  void _onEvent(NativeEvent e) {
    switch (e.kind) {
      case NativeEvent.hotkey:
        if (e.a >= 1 && e.a <= _actions.length) run(_actions[e.a - 1]);
      case NativeEvent.trayClick:
        if (uiHidden) {
          setUiHidden(false);
        } else {
          onShowWindow();
        }
      case NativeEvent.trayMenu:
        switch (e.a) {
          case _mShow:
            if (uiHidden) setUiHidden(false);
            onShowWindow();
          case _mHideUi:
            toggleHideUi();
          case _mRun:
            if (ctl.mock.active) {
              ctl.mock.stop();
            } else {
              ctl.toggleRunning();
            }
          case _mMock:
            ctl.mock.toggle();
          case _mLock:
            _autoLocked = false;
            overlays.toggleLock();
          case _mHide:
            overlays.toggleAll();
          case _mReset:
            overlays.resetLayout();
          case _mQuit:
            onQuit();
        }
        _trayKey = '';
        updateTray();
      case NativeEvent.input:
        if (e.a == 1) {
          final text = native.inputText().trim();
          if (text.isNotEmpty) ctl.express(text);
        }
      case NativeEvent.link:
        for (final l in native.takeLinks()) {
          onLink?.call(l);
        }
      case NativeEvent.close:
        if (!_balloonShown) {
          _balloonShown = true;
          native.trayBalloon('InterviewMate 仍在运行', '主界面已隐藏到托盘。浮窗和快捷键照常可用，点托盘图标重新打开，右键托盘图标退出。');
        }
    }
  }
}
