import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

/// im_native.dll 的事件。
class NativeEvent {
  const NativeEvent(this.kind, this.a, this.b);

  final int kind;
  final int a;
  final int b;

  static const hotkey = 1, trayMenu = 2, trayClick = 3, overlayMoved = 4, overlaySized = 5, input = 6, audio = 7, close = 8, display = 9, link = 10;
}

class Monitor {
  const Monitor(this.x, this.y, this.w, this.h, this.dpi, this.primary);

  final int x, y, w, h, dpi;
  final bool primary;

  double get scale => dpi / 96.0;
}

typedef _EvNative = Void Function(Int32, Int32, Int32);

/// Windows 原生功能（浮窗、快捷键、托盘、输入框、共享隐藏、系统声音）。不是 Windows 或 DLL 加载失败时 available = false。
class WinNative {
  WinNative._() {
    if (!Platform.isWindows) return;
    try {
      _lib = DynamicLibrary.open('im_native.dll');
      _bind();
      _loaded = true;
      _cb = NativeCallable<_EvNative>.listener((int k, int a, int b) => _events.add(NativeEvent(k, a, b)));
      available = _init(_cb!.nativeFunction) == 1;
      if (!available) loadError = 'im_native 初始化失败';
    } catch (e) {
      loadError = '$e';
      available = false;
    }
  }

  static WinNative? _instance;

  static WinNative get instance => _instance ??= WinNative._();

  bool available = false;
  bool _loaded = false;
  String loadError = '';
  late final DynamicLibrary _lib;
  NativeCallable<_EvNative>? _cb;
  final _events = StreamController<NativeEvent>.broadcast();

  Stream<NativeEvent> get events => _events.stream;

  late final int Function(Pointer<NativeFunction<_EvNative>>) _init;
  late final void Function() _shutdown;
  late final int Function(Pointer<Utf16>, int) _lastError;
  late final int Function(int, int, int, int, int) _ovCreate;
  late final void Function(int) _ovDestroy;
  late final void Function(int, Pointer<Uint8>, int, int) _ovUpdate;
  late final void Function(int, int, int, int, int) _ovSetBounds;
  late final int Function(int, Pointer<Int32>) _ovGetBounds;
  late final void Function(int, int) _ovShow;
  late final void Function(int, int) _ovLocked;
  late final int Function(int, int) _ovExclude;
  late final int Function(int) _ovAffinity;
  late final int Function(int) _ovHitTest;
  late final void Function() _inputHide;
  late final void Function(int) _mainExclude;
  late final int Function() _mainAffinity;
  late final void Function(int) _mainShow;
  late final void Function(int) _mainCloseToTray;
  late final int Function() _mainVisible;
  late final void Function() _mainClose;
  late final int Function(int, int, int) _hkRegister;
  late final void Function() _hkUnregisterAll;
  late final int Function(Pointer<Utf16>) _trayShow;
  late final void Function(Pointer<Utf16>) _trayTip;
  late final void Function(int) _trayState;
  late final void Function(Pointer<Utf16>) _trayMenu;
  late final void Function(Pointer<Utf16>, Pointer<Utf16>) _trayBalloon;
  late final void Function() _trayHide;
  late final void Function(Pointer<Utf16>, Pointer<Utf16>) _inputShow;
  late final int Function(Pointer<Utf16>, int) _inputText;
  late final void Function(int) _inputExclude;
  late final int Function(Pointer<Utf16>, int) _titles;
  late final int Function(Pointer<Int32>, int) _monitors;
  late final int Function(int, int, int, int, Pointer<Uint8>) _capture;
  late final int Function(int, Pointer<Utf16>, int) _audioDevices;
  late final int Function(int, int, Pointer<Utf16>) _audioStart;
  late final int Function(int, Pointer<Float>, int) _audioRead;
  late final void Function(int) _audioStop;
  late final double Function(int) _audioPeak;
  late final int Function(Pointer<Utf16>, Pointer<Utf16>, Pointer<Utf16>) _registerScheme;
  late final int Function(Pointer<Utf16>, int) _takeLink;

  void _bind() {
    final l = _lib;
    _init = l.lookupFunction<Int32 Function(Pointer<NativeFunction<_EvNative>>), int Function(Pointer<NativeFunction<_EvNative>>)>('im_init');
    _shutdown = l.lookupFunction<Void Function(), void Function()>('im_shutdown');
    _lastError = l.lookupFunction<Int32 Function(Pointer<Utf16>, Int32), int Function(Pointer<Utf16>, int)>('im_last_error');
    _ovCreate = l.lookupFunction<Int32 Function(Int32, Int32, Int32, Int32, Int32), int Function(int, int, int, int, int)>('im_overlay_create');
    _ovDestroy = l.lookupFunction<Void Function(Int32), void Function(int)>('im_overlay_destroy');
    _ovUpdate = l.lookupFunction<Void Function(Int32, Pointer<Uint8>, Int32, Int32), void Function(int, Pointer<Uint8>, int, int)>('im_overlay_update');
    _ovSetBounds = l.lookupFunction<Void Function(Int32, Int32, Int32, Int32, Int32), void Function(int, int, int, int, int)>('im_overlay_set_bounds');
    _ovGetBounds = l.lookupFunction<Int32 Function(Int32, Pointer<Int32>), int Function(int, Pointer<Int32>)>('im_overlay_get_bounds');
    _ovShow = l.lookupFunction<Void Function(Int32, Int32), void Function(int, int)>('im_overlay_show');
    _ovLocked = l.lookupFunction<Void Function(Int32, Int32), void Function(int, int)>('im_overlay_set_locked');
    _ovExclude = l.lookupFunction<Int32 Function(Int32, Int32), int Function(int, int)>('im_overlay_set_exclude');
    _ovAffinity = l.lookupFunction<Int32 Function(Int32), int Function(int)>('im_overlay_get_affinity');
    _ovHitTest = l.lookupFunction<Int32 Function(Int32), int Function(int)>('im_overlay_hittest');
    _inputHide = l.lookupFunction<Void Function(), void Function()>('im_input_hide');
    _mainExclude = l.lookupFunction<Void Function(Int32), void Function(int)>('im_main_set_exclude');
    _mainAffinity = l.lookupFunction<Int32 Function(), int Function()>('im_main_get_affinity');
    _mainShow = l.lookupFunction<Void Function(Int32), void Function(int)>('im_main_show');
    _mainCloseToTray = l.lookupFunction<Void Function(Int32), void Function(int)>('im_main_set_close_to_tray');
    _mainVisible = l.lookupFunction<Int32 Function(), int Function()>('im_main_is_visible');
    _mainClose = l.lookupFunction<Void Function(), void Function()>('im_main_close');
    _hkRegister = l.lookupFunction<Int32 Function(Int32, Uint32, Uint32), int Function(int, int, int)>('im_hotkey_register');
    _hkUnregisterAll = l.lookupFunction<Void Function(), void Function()>('im_hotkey_unregister_all');
    _trayShow = l.lookupFunction<Int32 Function(Pointer<Utf16>), int Function(Pointer<Utf16>)>('im_tray_show');
    _trayTip = l.lookupFunction<Void Function(Pointer<Utf16>), void Function(Pointer<Utf16>)>('im_tray_set_tip');
    _trayState = l.lookupFunction<Void Function(Int32), void Function(int)>('im_tray_set_state');
    _trayMenu = l.lookupFunction<Void Function(Pointer<Utf16>), void Function(Pointer<Utf16>)>('im_tray_set_menu');
    _trayBalloon = l.lookupFunction<Void Function(Pointer<Utf16>, Pointer<Utf16>), void Function(Pointer<Utf16>, Pointer<Utf16>)>('im_tray_balloon');
    _trayHide = l.lookupFunction<Void Function(), void Function()>('im_tray_hide');
    _inputShow = l.lookupFunction<Void Function(Pointer<Utf16>, Pointer<Utf16>), void Function(Pointer<Utf16>, Pointer<Utf16>)>('im_input_show');
    _inputText = l.lookupFunction<Int32 Function(Pointer<Utf16>, Int32), int Function(Pointer<Utf16>, int)>('im_input_text');
    _inputExclude = l.lookupFunction<Void Function(Int32), void Function(int)>('im_input_set_exclude');
    _titles = l.lookupFunction<Int32 Function(Pointer<Utf16>, Int32), int Function(Pointer<Utf16>, int)>('im_window_titles');
    _monitors = l.lookupFunction<Int32 Function(Pointer<Int32>, Int32), int Function(Pointer<Int32>, int)>('im_monitors');
    _capture = l.lookupFunction<Int32 Function(Int32, Int32, Int32, Int32, Pointer<Uint8>), int Function(int, int, int, int, Pointer<Uint8>)>('im_capture_rect');
    _audioDevices = l.lookupFunction<Int32 Function(Int32, Pointer<Utf16>, Int32), int Function(int, Pointer<Utf16>, int)>('im_audio_devices');
    _audioStart = l.lookupFunction<Int32 Function(Int32, Int32, Pointer<Utf16>), int Function(int, int, Pointer<Utf16>)>('im_audio_start');
    _audioRead = l.lookupFunction<Int32 Function(Int32, Pointer<Float>, Int32), int Function(int, Pointer<Float>, int)>('im_audio_read');
    _audioStop = l.lookupFunction<Void Function(Int32), void Function(int)>('im_audio_stop');
    _audioPeak = l.lookupFunction<Float Function(Int32), double Function(int)>('im_audio_peak');
    _registerScheme = l.lookupFunction<Int32 Function(Pointer<Utf16>, Pointer<Utf16>, Pointer<Utf16>), int Function(Pointer<Utf16>, Pointer<Utf16>, Pointer<Utf16>)>(
      'im_register_scheme',
    );
    _takeLink = l.lookupFunction<Int32 Function(Pointer<Utf16>, Int32), int Function(Pointer<Utf16>, int)>('im_take_link');
  }

  // ---------------------------------------------------------------- 自定义链接
  /// 在当前用户下登记 scheme://（别的软件里点链接会打开 InterviewMate）。
  bool registerScheme(String scheme, String name, String command) {
    if (!available) return false;
    final a = scheme.toNativeUtf16(), b = name.toNativeUtf16(), c = command.toNativeUtf16();
    try {
      return _registerScheme(a, b, c) == 1;
    } finally {
      malloc.free(a);
      malloc.free(b);
      malloc.free(c);
    }
  }

  /// 取出第二次启动转来的链接。
  List<String> takeLinks() {
    if (!available) return const [];
    final out = <String>[];
    final buf = malloc<Uint16>(4096);
    try {
      for (var i = 0; i < 20; i++) {
        final n = _takeLink(buf.cast<Utf16>(), 4096);
        if (n < 0) break;
        if (n > 0) out.add(buf.cast<Utf16>().toDartString(length: n));
      }
    } finally {
      malloc.free(buf);
    }
    return out;
  }

  T _withStr<T>(String s, T Function(Pointer<Utf16>) fn) {
    final p = s.toNativeUtf16();
    try {
      return fn(p);
    } finally {
      malloc.free(p);
    }
  }

  String _readStr(int Function(Pointer<Utf16>, int) fn, {int cap = 65536}) {
    final buf = malloc<Uint16>(cap);
    try {
      final n = fn(buf.cast<Utf16>(), cap);
      if (n <= 0) return '';
      return buf.cast<Utf16>().toDartString(length: n);
    } finally {
      malloc.free(buf);
    }
  }

  String get lastError => available ? _readStr(_lastError, cap: 512) : loadError;

  void shutdown() {
    if (!available) return;
    _shutdown();
    available = false;
  }

  // ---------------------------------------------------------------- 浮窗
  bool overlayCreate(int id, int x, int y, int w, int h) => available && _ovCreate(id, x, y, w, h) == 1;

  void overlayDestroy(int id) {
    if (available) _ovDestroy(id);
  }

  Pointer<Uint8>? _buf;
  int _bufLen = 0;

  /// rgba：Flutter toByteData(rawRgba) 得到的预乘透明度、自上而下的像素。
  void overlayUpdate(int id, Uint8List rgba, int w, int h) {
    if (!available) return;
    if (_bufLen < rgba.length) {
      if (_buf != null) malloc.free(_buf!);
      _buf = malloc<Uint8>(rgba.length);
      _bufLen = rgba.length;
    }
    _buf!.asTypedList(rgba.length).setAll(0, rgba);
    _ovUpdate(id, _buf!, w, h);
  }

  void overlaySetBounds(int id, int x, int y, int w, int h) {
    if (available) _ovSetBounds(id, x, y, w, h);
  }

  /// x, y, w, h, dpi
  List<int>? overlayBounds(int id) {
    if (!available) return null;
    final p = malloc<Int32>(5);
    try {
      if (_ovGetBounds(id, p) != 1) return null;
      return p.asTypedList(5).toList();
    } finally {
      malloc.free(p);
    }
  }

  void overlayShow(int id, bool show) {
    if (available) _ovShow(id, show ? 1 : 0);
  }

  void overlayLocked(int id, bool locked) {
    if (available) _ovLocked(id, locked ? 1 : 0);
  }

  bool overlayExclude(int id, bool exclude) => available && _ovExclude(id, exclude ? 1 : 0) == 1;

  int overlayAffinity(int id) => available ? _ovAffinity(id) : -1;

  /// 测试用：位 1 鼠标穿透，2 中心点最上层是这个浮窗，4 命中测试不是穿透，8 可见。
  int overlayHitTest(int id) => available ? _ovHitTest(id) : -1;

  // ---------------------------------------------------------------- 主窗口
  void mainExclude(bool exclude) {
    if (available) _mainExclude(exclude ? 1 : 0);
  }

  int mainAffinity() => available ? _mainAffinity() : -1;

  /// 0 隐藏，1 显示并置前，2 最小化
  void mainShow(int cmd) {
    if (available) _mainShow(cmd);
  }

  void mainCloseToTray(bool on) {
    if (available) _mainCloseToTray(on ? 1 : 0);
  }

  bool get mainVisible => available && _mainVisible() == 1;

  /// 真正退出（关闭主窗口）。shutdown 之后也能调用。
  void mainClose() {
    if (_loaded) _mainClose();
  }

  // ---------------------------------------------------------------- 快捷键
  /// 返回 1 成功；负数为 Windows 错误码（1409 表示已被其他程序占用）。
  int hotkeyRegister(int id, int mods, int vk) => available ? _hkRegister(id, mods, vk) : 0;

  void hotkeyUnregisterAll() {
    if (available) _hkUnregisterAll();
  }

  // ---------------------------------------------------------------- 托盘
  bool trayShow(String tip) => available && _withStr(tip, _trayShow) == 1;

  void trayTip(String tip) {
    if (available) _withStr(tip, _trayTip);
  }

  void trayState(int s) {
    if (available) _trayState(s);
  }

  /// items：(id, flags, 文字)；flags 1 勾选 2 禁用 4 分隔线
  void trayMenu(List<(int, int, String)> items) {
    if (!available) return;
    _withStr(items.map((e) => '${e.$1}\t${e.$2}\t${e.$3}').join('\n'), _trayMenu);
  }

  void trayBalloon(String title, String text) {
    if (!available) return;
    _withStr(title, (a) => _withStr(text, (b) => _trayBalloon(a, b)));
  }

  void trayHide() {
    if (available) _trayHide();
  }

  // ---------------------------------------------------------------- 输入框
  void inputShow(String title, String text) {
    if (!available) return;
    _withStr(title, (a) => _withStr(text, (b) => _inputShow(a, b)));
  }

  String inputText() => available ? _readStr(_inputText, cap: 4096) : '';

  void inputHide() {
    if (available) _inputHide();
  }

  void inputExclude(bool exclude) {
    if (available) _inputExclude(exclude ? 1 : 0);
  }

  // ---------------------------------------------------------------- 其他
  List<String> windowTitles() =>
      available ? _readStr(_titles, cap: 131072).split('\n').where((s) => s.trim().isNotEmpty).toList() : const [];

  List<Monitor> monitors() {
    if (!available) return const [];
    final p = malloc<Int32>(16 * 6);
    try {
      final n = _monitors(p, 16);
      final v = p.asTypedList(n * 6);
      return [for (var i = 0; i < n; i++) Monitor(v[i * 6], v[i * 6 + 1], v[i * 6 + 2], v[i * 6 + 3], v[i * 6 + 4], v[i * 6 + 5] == 1)];
    } finally {
      malloc.free(p);
    }
  }

  /// 截屏（BGRA，自上而下）。
  Uint8List? capture(int x, int y, int w, int h) {
    if (!available || w <= 0 || h <= 0) return null;
    final p = malloc<Uint8>(w * h * 4);
    try {
      if (_capture(x, y, w, h, p) != 1) return null;
      return Uint8List.fromList(p.asTypedList(w * h * 4));
    } finally {
      malloc.free(p);
    }
  }

  // ---------------------------------------------------------------- 声音
  /// kind 0 播放设备（系统声音），1 麦克风。返回 (名称, 是否默认)。
  List<(String, bool)> audioDevices(int kind) {
    if (!available) return const [];
    final s = _readStr((b, c) => _audioDevices(kind, b, c));
    return [
      for (final line in s.split('\n'))
        if (line.contains('\t')) (line.split('\t').first, line.split('\t').last == '1'),
    ];
  }

  int audioStart(int ch, int kind, String device) => available ? _withStr(device, (p) => _audioStart(ch, kind, p)) : 0;

  final Map<int, Pointer<Float>> _abuf = {};

  Float32List audioRead(int ch) {
    if (!available) return Float32List(0);
    const cap = 16000 * 4;
    final p = _abuf[ch] ??= malloc<Float>(cap);
    final n = _audioRead(ch, p, cap);
    return n <= 0 ? Float32List(0) : Float32List.fromList(p.asTypedList(n));
  }

  void audioStop(int ch) {
    if (available) _audioStop(ch);
  }

  double audioPeak(int ch) => available ? _audioPeak(ch) : 0;
}
