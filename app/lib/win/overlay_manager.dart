import 'dart:async';
import 'dart:math' as math;

import '../core/glossary.dart';
import '../core/live_state.dart';
import '../core/settings.dart';
import '../core/util.dart';
import '../ui/panel_painter.dart';
import '../ui/panels.dart';
import 'native.dart';

const fontKeys = ['display.translation_font_en', 'display.translation_font_zh', 'display.side_font', 'display.assistant_font'];

/// 四个半透明浮窗（翻译、对话记录、AI 回答、表达助手）。
/// 像素由 Dart 画好交给 im_native.dll 的分层窗口；锁定后鼠标穿透，解锁可拖动和拖边缘缩放。
class OverlayManager {
  OverlayManager({required this.native, required this.settings, required this.state, required this.glossary, this.onStatus});

  final WinNative native;
  final Settings settings;
  final LiveState state;
  final Glossary Function() glossary;
  final void Function(String)? onStatus;

  static const ids = {'translation': 1, 'history': 2, 'answer': 3, 'assistant': 4};

  /// 刚打开时解锁（方便调整位置），开始会话后自动锁定。
  bool locked = false;
  bool started = false;
  final Map<String, bool> shown = {for (final k in panelKeys) k: false};
  List<String>? _hiddenAll;
  List<String>? _shareHidden;

  /// 一键隐藏全部界面时为 true：浮窗都不显示，但各自的显示开关保留，恢复时原样显示。
  bool hiddenByUser = false;
  final Map<String, String> _sig = {};
  bool _dirty = true;
  bool _rendering = false;
  Timer? _pump;
  Timer? _slow;
  Timer? _saveTimer;
  int _tick = 0;
  StreamSubscription<NativeEvent>? _sub;

  /// 控制面板据此刷新按钮状态。
  final changes = StreamController<void>.broadcast();

  bool get available => native.available;

  bool get shareHidden => _shareHidden != null;

  void start() {
    if (!native.available || started) return;
    started = true;
    final rects = defaultRects();
    for (final k in panelKeys) {
      final r = _savedRect(k) ?? rects[k]!;
      native.overlayCreate(ids[k]!, r[0], r[1], r[2], r[3]);
      native.overlayLocked(ids[k]!, locked);
    }
    applyExclude();
    for (final k in panelKeys) {
      _show(k, settings.flag('visible.$k', true));
    }
    state.addListener(markDirty);
    settings.addListener(markDirty);
    _sub = native.events.listen(_onNative);
    _pump = Timer.periodic(const Duration(milliseconds: 66), (_) => _render());
    _slow = Timer.periodic(const Duration(seconds: 1), (_) => _housekeeping());
  }

  void markDirty() => _dirty = true;

  void dispose() {
    if (!started) return;
    saveGeometry();
    state.removeListener(markDirty);
    settings.removeListener(markDirty);
    _sub?.cancel();
    _pump?.cancel();
    _slow?.cancel();
    _saveTimer?.cancel();
    for (final id in ids.values) {
      native.overlayDestroy(id);
    }
    started = false;
    changes.close();
  }

  // ---------------------------------------------------------------- 位置
  /// 默认位置（与原版相同的比例）：翻译框底部居中，记录左侧，回答右侧，表达助手顶部。
  Map<String, List<int>> defaultRects() {
    final mons = native.monitors();
    if (mons.isEmpty) {
      return {
        'translation': [200, 760, 1200, 300],
        'history': [10, 200, 380, 600],
        'answer': [1530, 200, 380, 600],
        'assistant': [200, 10, 1200, 230],
      };
    }
    final idx = settings.integer('general.screen_index', 0);
    final m = (idx >= 0 && idx < mons.length) ? mons[idx] : mons.firstWhere((x) => x.primary, orElse: () => mons.first);
    final s = m.scale;
    final tw = (m.w * 0.62).round(), side = (m.w * 0.2).round();
    int px(num v) => (v * s).round();
    return {
      'translation': [m.x + (m.w - tw) ~/ 2, m.y + m.h - px(250), tw, px(235)],
      'history': [m.x + px(10), m.y + px(200), side, (m.h * 0.56).round()],
      'answer': [m.x + m.w - side - px(10), m.y + px(200), side, (m.h * 0.56).round()],
      'assistant': [m.x + (m.w - tw) ~/ 2, m.y + px(10), tw, px(175)],
    };
  }

  List<int>? _savedRect(String k) {
    final v = asList(settings.get('layout.$k'));
    if (v.length != 4) return null;
    final r = [for (final x in v) asInt(x)];
    if (r[2] < 120 || r[3] < 40) return null;
    return _onScreen(r) ? r : null;
  }

  /// 至少有 60×40 像素落在某个显示器里（拔掉显示器后浮窗不会跑到看不见的地方）。
  bool _onScreen(List<int> r) {
    final mons = native.monitors();
    if (mons.isEmpty) return true;
    for (final m in mons) {
      final ix = math.min(r[0] + r[2], m.x + m.w) - math.max(r[0], m.x);
      final iy = math.min(r[1] + r[3], m.y + m.h) - math.max(r[1], m.y);
      if (ix >= 60 && iy >= 40) return true;
    }
    return false;
  }

  void saveGeometry() {
    if (!started) return;
    for (final k in panelKeys) {
      final b = native.overlayBounds(ids[k]!);
      if (b != null) settings.set('layout.$k', [b[0], b[1], b[2], b[3]]);
    }
    unawaited(settings.save());
  }

  void _saveSoon() {
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 600), saveGeometry);
  }

  /// 恢复默认位置和大小。
  void resetLayout() {
    final rects = defaultRects();
    for (final k in panelKeys) {
      final r = rects[k]!;
      native.overlaySetBounds(ids[k]!, r[0], r[1], r[2], r[3]);
      settings.set('layout.$k', r);
    }
    unawaited(settings.save());
    markDirty();
    onStatus?.call('浮窗已恢复默认位置');
  }

  /// 显示器变化后把跑出屏幕的浮窗拉回来。
  void _fixOffscreen() {
    final rects = defaultRects();
    for (final k in panelKeys) {
      final b = native.overlayBounds(ids[k]!);
      if (b == null || _onScreen(b.sublist(0, 4))) continue;
      final r = rects[k]!;
      native.overlaySetBounds(ids[k]!, r[0], r[1], r[2], r[3]);
      settings.set('layout.$k', r);
    }
    markDirty();
  }

  // ---------------------------------------------------------------- 显示、锁定、字号
  void _show(String k, bool v) {
    shown[k] = v;
    if (!hiddenByUser) native.overlayShow(ids[k]!, v);
    if (v) _sig.remove(k);
    markDirty();
  }

  /// 一键隐藏 / 恢复全部浮窗（不改各浮窗自己的显示开关）。
  void setHiddenByUser(bool v) {
    if (hiddenByUser == v) return;
    hiddenByUser = v;
    for (final k in panelKeys) {
      native.overlayShow(ids[k]!, !v && shown[k] == true);
      if (!v) _sig.remove(k);
    }
    markDirty();
    _changed();
  }

  void setVisible(String k, bool v) {
    _hiddenAll = null;
    _show(k, v);
    settings.set('visible.$k', v);
    unawaited(settings.save());
    _changed();
  }

  void toggleVisible(String k) => setVisible(k, !(shown[k] ?? false));

  bool get anyShown => shown.values.any((v) => v);

  void toggleAll() {
    final vis = [for (final k in panelKeys) if (shown[k] == true) k];
    if (vis.isNotEmpty) {
      _hiddenAll = vis;
      for (final k in vis) {
        _show(k, false);
      }
    } else {
      for (final k in (_hiddenAll ?? panelKeys)) {
        _show(k, true);
      }
      _hiddenAll = null;
    }
    _changed();
  }

  void setLocked(bool v) {
    locked = v;
    for (final k in panelKeys) {
      native.overlayLocked(ids[k]!, v);
    }
    saveGeometry();
    markDirty();
    _changed();
  }

  void toggleLock() => setLocked(!locked);

  Future<void> changeFont(int delta) async {
    for (final k in fontKeys) {
      settings.set(k, (settings.integer(k, 12) + delta).clamp(8, 48));
    }
    await settings.commit();
    onStatus?.call('浮窗字号：翻译框中文 ${settings.integer('display.translation_font_zh')}，侧栏 ${settings.integer('display.side_font')}');
  }

  // ---------------------------------------------------------------- 共享屏幕隐藏
  /// 返回每个浮窗是否已从截图/共享中排除。
  Map<String, bool> applyExclude() {
    final on = settings.flag('general.exclude_from_capture', true);
    native.inputExclude(on);
    native.mainExclude(settings.flag('general.exclude_panel_from_capture', true));
    return {for (final k in panelKeys) k: native.overlayExclude(ids[k]!, on)};
  }

  /// 0x11 表示已从截图中排除。
  Map<String, int> affinities() => {for (final k in panelKeys) k: native.overlayAffinity(ids[k]!)};

  void _housekeeping() {
    _tick++;
    // 每 2 秒确认“共享时隐藏”仍然生效（某些情况下属性会被重置）
    if (_tick.isEven && settings.flag('general.exclude_from_capture', true)) {
      for (final k in panelKeys) {
        if (shown[k] == true && !hiddenByUser && native.overlayAffinity(ids[k]!) != 0x11) native.overlayExclude(ids[k]!, true);
      }
    }
    if (_tick.isEven && settings.flag('general.exclude_panel_from_capture', true) && native.mainVisible && native.mainAffinity() != 0x11) {
      native.mainExclude(true);
    }
    _checkShare();
  }

  /// 检测到会议软件的共享工具栏（窗口标题含关键字）时隐藏全部浮窗，结束共享后恢复。
  void _checkShare() {
    final kws = [for (final k in settings.strings('share.auto_hide_keywords')) if (k.trim().isNotEmpty) k.trim().toLowerCase()];
    if (kws.isEmpty) {
      if (_shareHidden != null) _restoreShare();
      return;
    }
    final titles = native.windowTitles();
    final sharing = titles.any((t) {
      final low = t.toLowerCase();
      return kws.any(low.contains);
    });
    if (sharing && _shareHidden == null) {
      _shareHidden = [for (final k in panelKeys) if (shown[k] == true) k];
      for (final k in _shareHidden!) {
        _show(k, false);
      }
      onStatus?.call('检测到正在共享屏幕，已自动隐藏浮窗');
      _changed();
    } else if (!sharing && _shareHidden != null) {
      _restoreShare();
      onStatus?.call('共享已结束，浮窗已恢复');
    }
  }

  void _restoreShare() {
    for (final k in _shareHidden ?? const <String>[]) {
      _show(k, true);
    }
    _shareHidden = null;
    _changed();
  }

  // ---------------------------------------------------------------- 绘制
  void _onNative(NativeEvent e) {
    final key = ids.entries.where((x) => x.value == e.a).map((x) => x.key).firstOrNull;
    switch (e.kind) {
      case NativeEvent.overlaySized:
        if (key != null) {
          _sig.remove(key);
          markDirty();
          _render();
        }
      case NativeEvent.overlayMoved:
        if (key != null) {
          _sig.remove(key);
          markDirty();
          _saveSoon();
        }
      case NativeEvent.display:
        _sig.clear();
        _fixOffscreen();
    }
  }

  PanelBuilder _builder() => PanelBuilder(settings, state, glossary: glossary());

  PanelChrome _chrome(PanelBuilder b, String k) => PanelChrome(
    opacity: settings.number('display.opacity', 0.62),
    locked: locked,
    hints: settings.flag('display.show_hotkey_hints', true) ? b.hotkeyHints(k) : null,
    fontFamily: settings.str('display.font_family', 'Microsoft YaHei UI'),
  );

  Future<void> _render() async {
    if (!_dirty || _rendering || !started || hiddenByUser) return;
    _rendering = true;
    _dirty = false;
    try {
      final b = _builder();
      for (final k in panelKeys) {
        if (shown[k] != true) continue;
        final id = ids[k]!;
        final bounds = native.overlayBounds(id);
        if (bounds == null) continue;
        final w = bounds[2], h = bounds[3], dpi = bounds[4] <= 0 ? 96 : bounds[4];
        final content = b.build(k);
        final chrome = _chrome(b, k);
        final sig = '${content.signature}|${chrome.signature}|$w|$h|$dpi';
        if (_sig[k] == sig) continue;
        final rgba = await PanelPainter.renderRgba(content, chrome, w, h, dpi / 96.0);
        native.overlayUpdate(id, rgba, w, h);
        _sig[k] = sig;
      }
    } catch (e) {
      onStatus?.call('浮窗绘制出错：$e');
    } finally {
      _rendering = false;
    }
  }

  void _changed() {
    if (!changes.isClosed) changes.add(null);
  }
}
