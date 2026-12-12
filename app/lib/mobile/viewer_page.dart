import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../app/services.dart';
import '../core/live_state.dart';
import '../core/settings.dart';
import '../lan/lan_client.dart';
import '../ui/common.dart';
import '../ui/panel_view.dart';
import '../ui/panels.dart';
import 'import_config.dart';
import 'volume_keys.dart';

/// 手机看翻译：左右滑动切换 翻译 / AI 回答 / 表达助手 / 对话记录，横屏全屏。
/// remote = true：显示电脑推来的内容；false：手机独立同传。
class ViewerPage extends StatefulWidget {
  const ViewerPage(this.app, {super.key, required this.remote});

  final AppServices app;
  final bool remote;

  @override
  State<ViewerPage> createState() => _ViewerPageState();
}

class _ViewerPageState extends State<ViewerPage> {
  late final PageController _pc;
  late List<String> _pages;
  int _index = 0;
  bool _bars = true;
  bool _landscape = true;
  Timer? _hide;
  final _ex = TextEditingController();
  final List<StreamSubscription<Object?>> _subs = [];

  AppServices get app => widget.app;

  Settings get s => app.settings;

  LiveState get st => widget.remote ? app.remote : app.state;

  LanClient? get lan => app.lanClient;

  bool get canControl => widget.remote ? (lan?.control ?? false) : true;

  @override
  void initState() {
    super.initState();
    _pages = _enabledPages();
    _pc = PageController();
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    SystemChrome.setPreferredOrientations([DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight]);
    if (s.flag('mobile.keep_awake', true)) WakelockPlus.enable().catchError((Object _) {});
    if (widget.remote && lan != null) {
      _subs.add(lan!.changes.stream.listen((_) => mounted ? setState(() {}) : null));
      _subs.add(lan!.toasts.stream.listen((t) => mounted ? toast(context, t) : null));
      if (s.flag('mobile.volume_keys', true)) {
        VolumeKeys.enable((k) {
          if (!canControl) return;
          lan?.command(k == 'down' ? 'hide_ui' : 'ai_answer_now');
          if (mounted) toast(context, k == 'down' ? (st.pcHidden ? '恢复电脑界面' : '隐藏电脑界面') : 'AI 立即回答');
        });
      }
    }
    _autoHide();
  }

  List<String> _enabledPages() {
    final order = s.strings('mobile.pages');
    final en = s.strings('mobile.enabled_pages').toSet();
    final out = [for (final k in order) if (en.contains(k) && mobilePageNames.containsKey(k)) k];
    return out.isEmpty ? ['caption'] : out;
  }

  @override
  void dispose() {
    _hide?.cancel();
    for (final x in _subs) {
      x.cancel();
    }
    _pc.dispose();
    _ex.dispose();
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    SystemChrome.setPreferredOrientations(DeviceOrientation.values);
    WakelockPlus.disable().catchError((Object _) {});
    if (widget.remote) {
      VolumeKeys.disable();
      app.lanClient?.close();
    } else if (app.ctl.running) {
      // 离开同传页面时结束会话并保存记录
      app.ctl.stop();
    }
    super.dispose();
  }

  void _autoHide() {
    _hide?.cancel();
    _hide = Timer(const Duration(seconds: 4), () {
      if (mounted && !(st.running == false && !widget.remote)) setState(() => _bars = false);
    });
  }

  void _toggleBars() {
    setState(() => _bars = !_bars);
    if (_bars) _autoHide();
  }

  Future<void> _font(double delta) async {
    final v = (s.number('mobile.font_scale', 1) + delta).clamp(0.5, 3.0);
    s.set('mobile.font_scale', double.parse(v.toStringAsFixed(1)));
    await s.commit();
    if (mounted) setState(() {});
    _autoHide();
  }

  void _rotate() {
    setState(() => _landscape = !_landscape);
    SystemChrome.setPreferredOrientations(
      _landscape ? [DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight] : [DeviceOrientation.portraitUp],
    );
    _autoHide();
  }

  // ---------------------------------------------------------------- 操作
  void _cmd(String action) {
    if (widget.remote) {
      lan?.command(action);
      toast(context, '已发送到电脑');
      return;
    }
    final c = app.ctl;
    switch (action) {
      case 'ai_answer_now':
        c.answerNow();
      case 'history_prev':
        c.moveSelection(1);
      case 'history_next':
        c.moveSelection(-1);
      case 'assistant_help_now':
        c.fireHint('我主动求助', force: true);
      case 'quick_phrases':
        c.quickPhrases();
    }
  }

  void _express() {
    final t = _ex.text.trim();
    if (t.isEmpty) return;
    if (widget.remote) {
      lan?.command('express', t);
      toast(context, '已发送到电脑');
    } else {
      app.ctl.express(t);
    }
    _ex.clear();
    FocusScope.of(context).unfocus();
  }

  Future<void> _startStop() async {
    final c = app.ctl;
    if (c.running) {
      await c.stop();
    } else {
      final ok = await c.start();
      if (!ok && mounted) toast(context, app.state.status, error: true);
    }
    if (mounted) setState(() {});
    _autoHide();
  }

  // ---------------------------------------------------------------- 各页
  PanelBuilder _builder({double extra = 1}) => PanelBuilder(
    s,
    st,
    glossary: widget.remote ? null : app.ctl.glossary,
    fontScale: s.number('mobile.font_scale', 1) * extra,
    otherName: widget.remote ? null : '对方',
  );

  Widget _page(String k) {
    switch (k) {
      case 'caption':
        final b = _builder(extra: 1.15);
        return PanelView(
          b.translation(
            lines: s.integer('mobile.caption_lines', 3),
            showMe: widget.remote && s.flag('mobile.show_me'),
            showSource: s.flag('mobile.show_source', true),
          ),
          padding: const EdgeInsets.fromLTRB(28, 56, 28, 18),
        );
      case 'answer':
        final b = _builder(extra: 1.25);
        return _withBar(
          b.answer(),
          canControl
              ? [
                  _btn(Icons.bolt, 'AI 回答', () => _cmd('ai_answer_now')),
                  _btn(Icons.arrow_upward, '上一个', () => _cmd('history_prev')),
                  _btn(Icons.arrow_downward, '下一个', () => _cmd('history_next')),
                ]
              : const [],
        );
      case 'assistant':
        final b = _builder(extra: 1.25);
        return _withBar(
          b.assistant(usage: false),
          canControl
              ? [
                  _btn(Icons.support, '求助', () => _cmd('assistant_help_now')),
                  _btn(Icons.sos_outlined, '应急', () => _cmd('quick_phrases')),
                  if (widget.remote) _btn(Icons.bookmark_add_outlined, '收藏', () => _cmd('save_expression')),
                  Expanded(
                    child: TextField(
                      controller: _ex,
                      style: const TextStyle(color: Colors.white),
                      decoration: const InputDecoration(
                        hintText: '输入中文，求英文表达',
                        hintStyle: TextStyle(color: Color(0xFF6B7280)),
                        filled: true,
                        fillColor: Color(0xFF111827),
                        border: OutlineInputBorder(borderSide: BorderSide(color: Color(0xFFA78BFA))),
                      ),
                      onSubmitted: (_) => _express(),
                    ),
                  ),
                  IconButton(onPressed: _express, icon: const Icon(Icons.send, color: Color(0xFFA78BFA))),
                ]
              : const [],
        );
      default:
        return _withBar(_builder(extra: 1.2).history(), const []);
    }
  }

  Widget _btn(IconData icon, String label, VoidCallback onTap) => Padding(
    padding: const EdgeInsets.only(right: 8),
    child: OutlinedButton.icon(
      style: OutlinedButton.styleFrom(foregroundColor: const Color(0xFFE5E7EB), side: const BorderSide(color: Color(0xFF374151))),
      onPressed: onTap,
      icon: Icon(icon, size: 18),
      label: Text(label),
    ),
  );

  Widget _withBar(PanelContent c, List<Widget> actions) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const SizedBox(height: 48),
      if (c.status != null)
        Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 4), child: Text.rich(c.status!, maxLines: 1, overflow: TextOverflow.ellipsis)),
      Expanded(child: PanelView(c, padding: const EdgeInsets.fromLTRB(18, 4, 18, 12))),
      if (actions.isNotEmpty) Padding(padding: const EdgeInsets.fromLTRB(12, 0, 12, 10), child: Row(children: actions)),
    ],
  );

  // ---------------------------------------------------------------- 顶栏
  (String, Color) _statusText() {
    if (widget.remote) {
      final c = lan;
      if (c == null) return ('未连接', const Color(0xFFEF4444));
      return switch (c.phase) {
        'connected' => (
          '${c.pcName.isEmpty ? '电脑' : c.pcName}${st.running ? ' · 识别中' : ' · 等待开始'}${st.pcHidden ? ' · 电脑界面已隐藏' : ''}',
          const Color(0xFF22C55E),
        ),
        'connecting' || 'waiting' => (c.message, const Color(0xFFFBBF24)),
        _ => (c.message.isEmpty ? '已断开' : c.message, const Color(0xFFEF4444)),
      };
    }
    if (app.state.starting) return (app.state.status.isEmpty ? '启动中…' : app.state.status, const Color(0xFFFBBF24));
    if (app.state.running) return ('手机同传 · 识别中', const Color(0xFF22C55E));
    return (app.state.status.isEmpty ? '手机同传 · 未开始' : app.state.status, const Color(0xFF9CA3AF));
  }

  Widget _topBar() {
    final (text, color) = _statusText();
    return Container(
      padding: EdgeInsets.only(top: MediaQuery.paddingOf(context).top, left: 4, right: 4),
      decoration: const BoxDecoration(gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [Color(0xF0151A24), Color(0x00151A24)])),
      child: Row(
        children: [
          IconButton(onPressed: () => Navigator.of(context).maybePop(), icon: const Icon(Icons.arrow_back, color: Colors.white)),
          Container(width: 9, height: 9, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
          const SizedBox(width: 6),
          Flexible(child: Text(text, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Color(0xFFE5E7EB), fontSize: 13))),
          const SizedBox(width: 8),
          if (_pages.length > 1)
            for (var i = 0; i < _pages.length; i++)
              TextButton(
                style: TextButton.styleFrom(
                  foregroundColor: i == _index ? Colors.white : const Color(0xFF9CA3AF),
                  backgroundColor: i == _index ? const Color(0xFF1F2937) : null,
                  visualDensity: VisualDensity.compact,
                ),
                onPressed: () => _pc.animateToPage(i, duration: const Duration(milliseconds: 250), curve: Curves.easeOut),
                child: Text(mobilePageNames[_pages[i]] ?? _pages[i]),
              ),
          const Spacer(),
          if (widget.remote && canControl)
            IconButton(
              tooltip: st.pcHidden ? '恢复电脑界面' : '一键隐藏电脑界面（手机照常显示）',
              onPressed: () => _cmd('hide_ui'),
              icon: Icon(st.pcHidden ? Icons.visibility : Icons.visibility_off_outlined, color: st.pcHidden ? const Color(0xFFFBBF24) : Colors.white),
            ),
          IconButton(tooltip: '缩小字体', onPressed: () => _font(-0.1), icon: const Icon(Icons.text_decrease, color: Colors.white)),
          IconButton(tooltip: '放大字体', onPressed: () => _font(0.1), icon: const Icon(Icons.text_increase, color: Colors.white)),
          IconButton(tooltip: '横屏/竖屏', onPressed: _rotate, icon: const Icon(Icons.screen_rotation, color: Colors.white)),
          PopupMenuButton<String>(
            icon: const Icon(Icons.more_vert, color: Colors.white),
            onSelected: _menu,
            itemBuilder: (_) => [
              if (widget.remote) ...[
                const PopupMenuItem(value: 'reconnect', child: Text('重新连接')),
                const PopupMenuItem(value: 'import', child: Text('从电脑导入设置（大模型、术语表）')),
              ] else ...[
                PopupMenuItem(value: 'tts', child: Text(s.flag('mobile.tts') ? '关闭朗读译文' : '朗读译文（戴耳机）')),
                const PopupMenuItem(value: 'clear', child: Text('清屏')),
              ],
              const PopupMenuItem(value: 'pages', child: Text('显示哪些页面…')),
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _menu(String v) async {
    switch (v) {
      case 'reconnect':
        lan?.reconnectNow();
      case 'import':
        final a = lan?.address;
        if (a == null) return;
        try {
          final msg = await importConfigFromPc(app, a);
          if (mounted) toast(context, msg);
        } catch (e) {
          if (mounted) toast(context, '$e', error: true);
        }
      case 'tts':
        s.set('mobile.tts', !s.flag('mobile.tts'));
        await s.commit();
        if (mounted) toast(context, s.flag('mobile.tts') ? '会朗读每句译文' : '已关闭朗读');
      case 'clear':
        app.state.clearAll();
      case 'pages':
        await _pickPages();
    }
  }

  Future<void> _pickPages() async {
    final en = s.strings('mobile.enabled_pages').toSet();
    await showDialog<void>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, setD) => AlertDialog(
          title: const Text('显示哪些页面'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final k in s.strings('mobile.pages'))
                CheckboxListTile(
                  value: en.contains(k),
                  title: Text(mobilePageNames[k] ?? k),
                  onChanged: (v) => setD(() {
                    if (v == true) {
                      en.add(k);
                    } else if (en.length > 1) {
                      en.remove(k);
                    }
                  }),
                ),
              const Hint('调整顺序：首页 → 设置 → 手机显示'),
            ],
          ),
          actions: [TextButton(onPressed: () => Navigator.pop(c), child: const Text('确定'))],
        ),
      ),
    );
    s.set('mobile.enabled_pages', [for (final k in s.strings('mobile.pages')) if (en.contains(k)) k]);
    await s.commit();
    if (!mounted) return;
    setState(() {
      _pages = _enabledPages();
      _index = _index.clamp(0, _pages.length - 1);
    });
    if (_pc.hasClients) _pc.jumpToPage(_index);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: PanelColors.background,
    body: ListenableBuilder(
      listenable: st,
      builder: (context, _) => Stack(
        children: [
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              onTap: _toggleBars,
              child: PageView(
                controller: _pc,
                onPageChanged: (i) => setState(() => _index = i),
                children: [for (final k in _pages) _page(k)],
              ),
            ),
          ),
          Positioned(
            left: 0,
            right: 0,
            top: 0,
            child: AnimatedOpacity(
              opacity: _bars ? 1 : 0,
              duration: const Duration(milliseconds: 200),
              child: IgnorePointer(ignoring: !_bars, child: _topBar()),
            ),
          ),
          if (!widget.remote && (_bars || !app.state.running))
            Positioned(
              right: 18,
              bottom: 18,
              child: FloatingActionButton.extended(
                heroTag: 'run',
                backgroundColor: app.state.running ? AppColors.danger : AppColors.primary,
                foregroundColor: Colors.white,
                onPressed: app.state.starting ? null : _startStop,
                icon: Icon(app.state.running ? Icons.stop : Icons.mic),
                label: Text(app.state.starting ? '启动中…' : (app.state.running ? '停止' : '开始同传')),
              ),
            ),
          if (_pages.length > 1 && !_bars)
            Positioned(
              bottom: 6,
              left: 0,
              right: 0,
              child: IgnorePointer(
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    for (var i = 0; i < _pages.length; i++)
                      Container(
                        width: 6,
                        height: 6,
                        margin: const EdgeInsets.symmetric(horizontal: 3),
                        decoration: BoxDecoration(shape: BoxShape.circle, color: i == _index ? const Color(0xFF9CA3AF) : const Color(0xFF374151)),
                      ),
                  ],
                ),
              ),
            ),
        ],
      ),
    ),
  );
}
