import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../app/services.dart';
import '../core/mock_interview.dart';
import '../models/catalog.dart';
import '../ui/common.dart';
import '../ui/models_page.dart';
import '../ui/panel_view.dart';
import '../ui/panels.dart';
import '../ui/records_page.dart';
import '../ui/settings/settings_page.dart';
import 'check_dialog.dart';

/// 电脑主窗口：控制台、实时、记录、模型、手机、设置。
class DesktopHome extends StatefulWidget {
  const DesktopHome(this.app, {super.key});

  final AppServices app;

  @override
  State<DesktopHome> createState() => _DesktopHomeState();
}

class _DesktopHomeState extends State<DesktopHome> {
  int _tab = 0;

  AppServices get app => widget.app;

  @override
  void initState() {
    super.initState();
    app.nav.addListener(_onNav);
  }

  @override
  void dispose() {
    app.nav.removeListener(_onNav);
    super.dispose();
  }

  /// 链接要打开记录时切到记录页（记录页自己选中那一次）。
  void _onNav() {
    final v = app.nav.value;
    if (v != null && v.startsWith('records') && mounted) setState(() => _tab = 2);
  }

  static const _dests = [
    (Icons.dashboard_outlined, Icons.dashboard, '控制台'),
    (Icons.subtitles_outlined, Icons.subtitles, '实时'),
    (Icons.history_outlined, Icons.history, '记录'),
    (Icons.download_outlined, Icons.download, '模型'),
    (Icons.phone_android_outlined, Icons.phone_android, '手机'),
    (Icons.settings_outlined, Icons.settings, '设置'),
  ];

  @override
  Widget build(BuildContext context) {
    final pages = [
      Dashboard(app, onOpen: (i) => setState(() => _tab = i)),
      LivePage(app),
      RecordsPage(app),
      ModelsPage(app),
      PhonePage(app),
      SettingsPage(app),
    ];
    return Scaffold(
      body: Row(
        children: [
          NavigationRail(
            selectedIndex: _tab,
            labelType: NavigationRailLabelType.all,
            backgroundColor: Colors.white,
            leading: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: ClipRRect(borderRadius: BorderRadius.circular(10), child: Image.asset('assets/icon/icon_256.png', width: 40, height: 40)),
            ),
            destinations: [for (final d in _dests) NavigationRailDestination(icon: Icon(d.$1), selectedIcon: Icon(d.$2), label: Text(d.$3))],
            onDestinationSelected: (i) => setState(() => _tab = i),
          ),
          const VerticalDivider(width: 1),
          Expanded(child: IndexedStack(index: _tab, children: pages)),
        ],
      ),
    );
  }
}

// ==================================================================== 控制台
class Dashboard extends StatefulWidget {
  const Dashboard(this.app, {super.key, required this.onOpen});

  final AppServices app;
  final void Function(int) onOpen;

  @override
  State<Dashboard> createState() => _DashboardState();
}

class _DashboardState extends State<Dashboard> {
  final _log = ScrollController();
  final List<StreamSubscription<void>> _subs = [];

  AppServices get app => widget.app;

  @override
  void initState() {
    super.initState();
    _subs.add(app.ctl.logStream.listen((_) => _refresh(scroll: true)));
    _subs.add(app.ctl.flags.stream.listen((_) => _refresh()));
    if (app.overlays != null) _subs.add(app.overlays!.changes.stream.listen((_) => _refresh()));
    if (app.lan != null) _subs.add(app.lan!.changes.stream.listen((_) => _refresh()));
    app.settings.addListener(_refresh);
  }

  void _refresh({bool scroll = false}) {
    if (!mounted) return;
    setState(() {});
    if (scroll) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_log.hasClients) _log.jumpTo(_log.position.maxScrollExtent);
      });
    }
  }

  @override
  void dispose() {
    for (final s in _subs) {
      s.cancel();
    }
    app.settings.removeListener(_refresh);
    _log.dispose();
    super.dispose();
  }

  Future<void> _start({bool demo = false}) async {
    final ok = await app.ctl.start(demo: demo);
    if (!ok && mounted) toast(context, app.state.status, error: true);
  }

  Future<void> _express() async {
    final t = await promptText(context, '中译英：输入想说的中文', hint: '例如：这个方法在高海拔地区更稳健');
    if (t != null && t.trim().isNotEmpty) app.ctl.express(t);
  }

  String _asrText() {
    final s = app.settings;
    switch (s.str('asr.backend', 'local')) {
      case 'dashscope':
        return '阿里云百炼实时识别（${s.str('asr.dashscope.model')}）${s.str('asr.dashscope.api_key').isEmpty ? '，未填 Key' : ''}';
      case 'openai_compat':
        return 'OpenAI 兼容接口（${s.str('asr.openai_compat.model')}）';
      default:
        final m = modelById(s.str('asr.local.model', 'parakeet-v2'));
        if (m == null) return '本地模型（未选择）';
        return '本地 ${m.label}${app.models.installed(m) ? '' : '（未下载，开始时自动下载 ${m.sizeText}）'}';
    }
  }

  String _mtText() {
    final s = app.settings;
    final m = modelById(s.str('translation.local_model', 'hy-mt3-1.8b-q4'));
    final local = m == null ? '本地模型' : '${m.label.split('（').first}${app.models.installed(m) ? '' : '（未下载）'}';
    final live = s.str('translation.live_engine', 'local') == 'local' ? '实时：$local' : '实时：关闭';
    final fin = s.str('translation.final_engine', 'llm') == 'llm' ? '整句：大模型 ${app.llm.describe('translate')}' : '整句：$local';
    return '$live；$fin';
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: app.state,
    builder: (context, _) {
      final st = app.state;
      final ctl = app.ctl;
      final mock = ctl.mock.active;
      final kind = st.starting ? 'starting' : (mock ? 'mock' : (st.running ? 'running' : 'idle'));
      final pill = switch (kind) {
        'starting' => '启动中',
        'mock' => '模拟面试 ${ctl.mock.qCount}/${app.settings.integer('mock.num_questions', 8)}',
        'running' => '识别中',
        _ => '未开始',
      };
      final meeting = app.settings.meetingMode;
      return ListView(
        padding: const EdgeInsets.all(20),
        children: [
          Row(
            children: [
              const Text('InterviewMate', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700)),
              const SizedBox(width: 10),
              Text('面试与会议同传助手 ${app.version}', style: const TextStyle(color: AppColors.muted)),
              const Spacer(),
              StatusPill(pill, kind: kind),
            ],
          ),
          const SizedBox(height: 16),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (!st.running)
                FilledButton.icon(
                  style: FilledButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 26, vertical: 16)),
                  onPressed: st.starting ? null : _start,
                  icon: const Icon(Icons.play_arrow),
                  label: Text(st.starting ? '启动中…' : '开始', style: const TextStyle(fontSize: 16)),
                )
              else
                FilledButton.icon(
                  style: FilledButton.styleFrom(backgroundColor: AppColors.danger, padding: const EdgeInsets.symmetric(horizontal: 26, vertical: 16)),
                  onPressed: () => mock ? ctl.mock.stop() : ctl.stop(),
                  icon: const Icon(Icons.stop),
                  label: const Text('停止', style: TextStyle(fontSize: 16)),
                ),
              if (!meeting)
                OutlinedButton.icon(
                  onPressed: st.starting || (st.running && !mock) ? null : ctl.mock.toggle,
                  icon: const Icon(Icons.record_voice_over_outlined),
                  label: Text(mock ? '结束模拟面试' : '模拟面试'),
                ),
              if (mock && ctl.mock.state != MockState.thinking)
                OutlinedButton.icon(onPressed: ctl.mock.next, icon: const Icon(Icons.skip_next), label: const Text('下一题')),
              OutlinedButton.icon(
                onPressed: st.running || st.starting ? null : () => _start(demo: true),
                icon: const Icon(Icons.slideshow_outlined),
                label: const Text('演示'),
              ),
              if (app.shell != null)
                Tooltip(
                  message: '收起浮窗和主界面，手机照常接收翻译；${app.settings.str('hotkeys.hide_ui', 'Ctrl+Alt+X')} 或点托盘图标恢复',
                  child: OutlinedButton.icon(
                    onPressed: app.shell!.toggleHideUi,
                    icon: const Icon(Icons.visibility_off_outlined),
                    label: const Text('一键隐藏'),
                  ),
                ),
              SegmentedButton<String>(
                segments: const [ButtonSegment(value: 'interview', label: Text('面试')), ButtonSegment(value: 'meeting', label: Text('会议'))],
                selected: {app.settings.str('general.mode', 'interview')},
                onSelectionChanged: st.running || st.starting
                    ? null
                    : (v) async {
                        app.settings.set('general.mode', v.first);
                        await app.settings.commit();
                        ctl.flagsChanged();
                      },
              ),
            ],
          ),
          if (st.status.isNotEmpty)
            Padding(padding: const EdgeInsets.only(top: 10), child: Text(st.status, style: const TextStyle(color: AppColors.muted), maxLines: 2, overflow: TextOverflow.ellipsis)),
          const SizedBox(height: 16),
          LayoutBuilder(
            builder: (context, c) {
              final two = c.maxWidth > 900;
              final left = Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SectionCard(
                    title: '当前配置',
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        TextButton.icon(onPressed: () => showCheckDialog(context, app), icon: const Icon(Icons.fact_check_outlined, size: 18), label: const Text('检查配置')),
                        if (Platform.isWindows && app.overlays != null)
                          TextButton.icon(onPressed: () => showCaptureTest(context, app), icon: const Icon(Icons.screen_share_outlined, size: 18), label: const Text('测试共享隐藏')),
                      ],
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _kv('场景', meeting ? '会议' : '面试'),
                        _kv('识别', _asrText()),
                        _kv('翻译', _mtText()),
                        _kv('AI 回答', app.llm.ready('answer') ? app.llm.describe('answer') : '未配置（设置 → 大模型）', warn: !app.llm.ready('answer')),
                        _kv(
                          '手机连接',
                          app.lan?.running == true
                              ? '${app.lan!.ips.isEmpty ? '无局域网地址' : '${app.lan!.ips.first}:${app.lan!.port}'}，口令 ${app.lan!.token}，${app.lan!.clients.length} 台已连接'
                              : (app.lan?.error.isNotEmpty == true ? app.lan!.error : '未开启'),
                          onTap: () => widget.onOpen(4),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 14),
                  SectionCard(
                    title: '辅助',
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          dense: true,
                          title: Text(meeting ? '发言结束后自动给出回应建议' : '面试官问完后自动生成回答'),
                          value: ctl.autoAnswer,
                          onChanged: (_) => ctl.toggleAutoAnswer(),
                        ),
                        SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          dense: true,
                          title: const Text('检测到卡壳时自动提示'),
                          value: ctl.assistantAuto,
                          onChanged: (_) => ctl.toggleAssistantAuto(),
                        ),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            FilledButton.tonalIcon(onPressed: ctl.answerNow, icon: const Icon(Icons.bolt, size: 18), label: const Text('AI 立即回答')),
                            OutlinedButton.icon(onPressed: () => ctl.moveSelection(1), icon: const Icon(Icons.arrow_upward, size: 18), label: Text(meeting ? '上一个发言' : '上一个问题')),
                            OutlinedButton.icon(onPressed: () => ctl.fireHint('我主动求助', force: true), icon: const Icon(Icons.support, size: 18), label: const Text('求助')),
                            OutlinedButton.icon(onPressed: _express, icon: const Icon(Icons.translate, size: 18), label: const Text('中译英')),
                            OutlinedButton.icon(onPressed: ctl.quickPhrases, icon: const Icon(Icons.sos_outlined, size: 18), label: const Text('应急表达')),
                            if (app.linkhub.canSend('hydrospeak', 'sentence'))
                              OutlinedButton.icon(
                                onPressed: () => toast(context, app.saveExpression()),
                                icon: const Icon(Icons.bookmark_add_outlined, size: 18),
                                label: const Text('收藏表达到 HydroSpeak'),
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  if (app.overlays != null) ...[const SizedBox(height: 14), _overlayCard()],
                ],
              );
              final log = SectionCard(
                title: '运行记录',
                child: Container(
                  height: two ? 470 : 260,
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(color: const Color(0xFF0F172A), borderRadius: BorderRadius.circular(10)),
                  child: ListView.builder(
                    controller: _log,
                    itemCount: ctl.logLines.length,
                    itemBuilder: (_, i) => SelectableText(
                      ctl.logLines[i],
                      style: const TextStyle(color: Color(0xFFCBD5E1), fontSize: 12.5, fontFamily: 'Consolas', fontFamilyFallback: ['Microsoft YaHei UI', 'monospace']),
                    ),
                  ),
                ),
              );
              if (!two) return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [left, const SizedBox(height: 14), log]);
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(flex: 11, child: left),
                  const SizedBox(width: 14),
                  Expanded(flex: 9, child: log),
                ],
              );
            },
          ),
        ],
      );
    },
  );

  Widget _kv(String k, String v, {bool warn = false, VoidCallback? onTap}) => InkWell(
    onTap: onTap,
    child: Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(width: 80, child: Text(k, style: const TextStyle(color: AppColors.muted))),
          Expanded(child: Text(v, style: TextStyle(color: warn ? AppColors.danger : null))),
        ],
      ),
    ),
  );

  Widget _overlayCard() {
    final ov = app.overlays!;
    return SectionCard(
      title: '浮窗',
      trailing: Text(ov.shareHidden ? '共享中，已自动隐藏' : (ov.locked ? '已锁定（鼠标穿透）' : '可拖动调整'), style: const TextStyle(color: AppColors.muted, fontSize: 13)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final k in panelKeys)
                FilterChip(label: Text(panelTitles[k]!), selected: ov.shown[k] == true, onSelected: (v) => ov.setVisible(k, v)),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              FilledButton.tonalIcon(
                onPressed: () => app.shell != null ? app.shell!.run('toggle_lock') : ov.toggleLock(),
                icon: Icon(ov.locked ? Icons.lock_open : Icons.lock_outline, size: 18),
                label: Text(ov.locked ? '解锁（调整位置）' : '锁定（鼠标穿透）'),
              ),
              if (app.shell != null)
                FilledButton.tonalIcon(
                  onPressed: app.shell!.toggleHideUi,
                  icon: const Icon(Icons.visibility_off_outlined, size: 18),
                  label: Text('一键隐藏全部界面（${app.settings.str('hotkeys.hide_ui', 'Ctrl+Alt+X')}）'),
                ),
              OutlinedButton(onPressed: () => ov.changeFont(-1), child: const Text('字号 −')),
              OutlinedButton(onPressed: () => ov.changeFont(1), child: const Text('字号 +')),
              TextButton.icon(onPressed: ov.resetLayout, icon: const Icon(Icons.restart_alt, size: 18), label: const Text('恢复默认位置')),
            ],
          ),
          const SizedBox(height: 6),
          Hint(
            '浮窗默认可以直接拖动、拖边缘改大小；需要鼠标穿过浮窗去点下面的会议软件时再锁定（${app.settings.str('hotkeys.toggle_lock', 'Ctrl+Alt+L')}）。'
            '一键隐藏会收起浮窗、主界面和输入框，识别、翻译和手机推送照常进行，再按一次快捷键或点托盘图标恢复。',
          ),
        ],
      ),
    );
  }
}

// ==================================================================== 实时
class LivePage extends StatefulWidget {
  const LivePage(this.app, {super.key});

  final AppServices app;

  @override
  State<LivePage> createState() => _LivePageState();
}

class _LivePageState extends State<LivePage> {
  final _ex = TextEditingController();

  @override
  void dispose() {
    _ex.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final app = widget.app;
    return ListenableBuilder(
      listenable: Listenable.merge([app.state, app.settings]),
      builder: (context, _) {
        final b = PanelBuilder(app.settings, app.state, glossary: app.ctl.glossary);
        return Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            children: [
              Expanded(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(flex: 3, child: DarkPanel(b.history())),
                    const SizedBox(width: 10),
                    Expanded(
                      flex: 5,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Expanded(flex: 2, child: DarkPanel(b.assistant())),
                          const SizedBox(height: 10),
                          Expanded(flex: 3, child: DarkPanel(b.translation(lines: 3))),
                        ],
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(flex: 3, child: DarkPanel(b.answer())),
                  ],
                ),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  FilledButton.tonalIcon(onPressed: app.ctl.answerNow, icon: const Icon(Icons.bolt, size: 18), label: const Text('AI 回答')),
                  const SizedBox(width: 6),
                  IconButton(tooltip: '回溯上一个', onPressed: () => app.ctl.moveSelection(1), icon: const Icon(Icons.arrow_upward)),
                  IconButton(tooltip: '回溯下一个', onPressed: () => app.ctl.moveSelection(-1), icon: const Icon(Icons.arrow_downward)),
                  OutlinedButton(onPressed: () => app.ctl.fireHint('我主动求助', force: true), child: const Text('求助')),
                  const SizedBox(width: 6),
                  OutlinedButton(onPressed: app.ctl.quickPhrases, child: const Text('应急表达')),
                  if (app.linkhub.canSend('hydrospeak', 'sentence'))
                    IconButton(
                      tooltip: '收藏当前表达到 HydroSpeak 句子本（Ctrl+Alt+K）',
                      onPressed: () => toast(context, app.saveExpression()),
                      icon: const Icon(Icons.bookmark_add_outlined),
                    ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: TextField(
                      controller: _ex,
                      decoration: const InputDecoration(hintText: '中译英：输入想说的中文，回车获取英文表达'),
                      onSubmitted: (v) {
                        if (v.trim().isEmpty) return;
                        app.ctl.express(v);
                        _ex.clear();
                      },
                    ),
                  ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }
}

// ==================================================================== 手机
class PhonePage extends StatefulWidget {
  const PhonePage(this.app, {super.key});

  final AppServices app;

  @override
  State<PhonePage> createState() => _PhonePageState();
}

class _PhonePageState extends State<PhonePage> {
  StreamSubscription<void>? _sub;

  @override
  void initState() {
    super.initState();
    _sub = widget.app.lan?.changes.stream.listen((_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final app = widget.app;
    final lan = app.lan;
    final on = lan?.running == true;
    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        Row(
          children: [
            const Text('手机连接', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
            const SizedBox(width: 12),
            StatusPill(on ? '已开启' : '未开启', kind: on ? 'running' : 'idle'),
            const Spacer(),
            if (on)
              OutlinedButton(
                onPressed: () async {
                  await app.stopLan();
                  app.settings.set('lan.enabled', false);
                  await app.settings.commit();
                  if (mounted) setState(() {});
                },
                child: const Text('关闭'),
              )
            else
              FilledButton(
                onPressed: () async {
                  app.settings.set('lan.enabled', true);
                  await app.settings.commit();
                  await app.startLan();
                  if (mounted) setState(() {});
                },
                child: const Text('开启'),
              ),
          ],
        ),
        const SizedBox(height: 14),
        if (on)
          Wrap(
            spacing: 20,
            runSpacing: 20,
            children: [
              SectionCard(
                title: '用手机扫码',
                child: Column(
                  children: [
                    Container(
                      color: Colors.white,
                      padding: const EdgeInsets.all(8),
                      child: QrImageView(data: lan!.connectUrl, size: 230),
                    ),
                    const SizedBox(height: 8),
                    SizedBox(width: 260, child: Hint('InterviewMate 手机 App 扫码直接连接；用手机相机或微信扫码会在浏览器里打开网页版（苹果手机也能用）。')),
                  ],
                ),
              ),
              SizedBox(
                width: 460,
                child: SectionCard(
                  title: '手动连接',
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SelectableText('电脑地址：${lan.ips.isEmpty ? '没有找到局域网地址（请连接 Wi-Fi 或网线）' : lan.ips.join('  或  ')}', style: const TextStyle(fontSize: 15)),
                      const SizedBox(height: 4),
                      SelectableText('端口：${lan.port}', style: const TextStyle(fontSize: 15)),
                      const SizedBox(height: 4),
                      SelectableText('口令：${lan.token}', style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w700, letterSpacing: 3)),
                      const SizedBox(height: 4),
                      SelectableText('网页版：${lan.ips.isEmpty ? '' : 'http://${lan.ips.first}:${lan.port}/?t=${lan.token}'}'),
                      const SizedBox(height: 10),
                      const Hint('1. 手机和电脑连同一个 Wi-Fi（或手机开热点给电脑用）。\n'
                          '2. 第一次开启时 Windows 会询问防火墙，请勾选“专用网络”并允许。\n'
                          '3. 手机上打开 InterviewMate → 连接电脑 → 扫码；或自动查找后输入口令。\n'
                          '4. 手机横过来全屏看翻译，左右滑动切换 AI 回答、表达助手、对话记录。'),
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          OutlinedButton.icon(
                            onPressed: lan.ips.isEmpty ? null : () => openUrl('http://${lan.ips.first}:${lan.port}/?t=${lan.token}'),
                            icon: const Icon(Icons.open_in_browser, size: 18),
                            label: const Text('在电脑浏览器里预览'),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
              SizedBox(
                width: 460,
                child: SectionCard(
                  title: '已连接的设备（${lan.clients.length}）',
                  child: lan.clients.isEmpty
                      ? const Hint('还没有手机连接')
                      : Column(
                          children: [
                            for (final c in lan.clients)
                              ListTile(
                                dense: true,
                                leading: Icon(c.name == '浏览器' ? Icons.language : Icons.phone_android),
                                title: Text(c.name),
                                subtitle: Text('${c.address} · ${c.since.hour.toString().padLeft(2, '0')}:${c.since.minute.toString().padLeft(2, '0')} 连接'),
                              ),
                          ],
                        ),
                ),
              ),
            ],
          )
        else
          Hint(lan?.error.isNotEmpty == true ? lan!.error : '开启后，手机可以在局域网里实时看到电脑上的识别、翻译、AI 回答和提示。'),
      ],
    );
  }
}
