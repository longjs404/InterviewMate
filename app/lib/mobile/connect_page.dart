import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../app/services.dart';
import '../lan/lan_client.dart';
import '../ui/common.dart';
import 'import_config.dart';
import 'viewer_page.dart';

/// 连接电脑：扫码、自动查找、手动输入。
class ConnectPage extends StatefulWidget {
  const ConnectPage(this.app, {super.key});

  final AppServices app;

  @override
  State<ConnectPage> createState() => _ConnectPageState();
}

class _ConnectPageState extends State<ConnectPage> {
  List<PcAddress> _found = [];
  bool _searching = false;
  bool _connecting = false;
  String _error = '';
  late final _host = TextEditingController(text: _last?.hosts.first ?? '');
  late final _port = TextEditingController(text: '${_last?.port ?? 8796}');
  late final _token = TextEditingController(text: _last?.token ?? '');

  AppServices get app => widget.app;

  PcAddress? get _last => PcAddress.parse(app.settings.str('mobile.last_host'), token: app.settings.str('mobile.last_token'));

  @override
  void initState() {
    super.initState();
    _discover();
  }

  @override
  void dispose() {
    _host.dispose();
    _port.dispose();
    _token.dispose();
    super.dispose();
  }

  Future<void> _discover() async {
    setState(() => _searching = true);
    final r = await discoverPcs();
    if (!mounted) return;
    setState(() {
      _found = r;
      _searching = false;
    });
  }

  Future<void> _connect(PcAddress a, {bool importAfter = false}) async {
    if (a.token.isEmpty) {
      final t = await promptText(context, '输入电脑上显示的口令', hint: '6 位数字（电脑 InterviewMate → 手机 页面）');
      if (t == null || t.trim().isEmpty) return;
      a = PcAddress(hosts: a.hosts, port: a.port, token: t.trim(), name: a.name);
    }
    setState(() {
      _connecting = true;
      _error = '';
    });
    final old = app.lanClient;
    await old?.close();
    final client = LanClient(app.remote, deviceName: '${Platform.isAndroid ? 'Android' : '手机'} 手机');
    app.lanClient = client;
    final ok = await client.connect(a);
    if (!mounted) return;
    setState(() => _connecting = false);
    if (!ok) {
      await client.close();
      setState(() => _error = client.message.isEmpty ? '连接失败' : client.message);
      return;
    }
    app.settings.set('mobile.last_host', a.toUrl());
    app.settings.set('mobile.last_token', a.token);
    await app.settings.commit();
    if (importAfter) {
      try {
        final msg = await importConfigFromPc(app, a);
        if (mounted) toast(context, msg);
      } catch (e) {
        if (mounted) toast(context, '$e', error: true);
      }
    }
    if (!mounted) return;
    await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => ViewerPage(app, remote: true)));
  }

  Future<void> _scan() async {
    final v = await Navigator.of(context).push<String>(MaterialPageRoute(builder: (_) => const ScanPage()));
    if (v == null || !mounted) return;
    final a = PcAddress.parse(v);
    if (a == null) {
      setState(() => _error = '这个二维码不是 InterviewMate 的连接码');
      return;
    }
    if (a.port < 1 || a.port > 65535 || a.hosts.isEmpty || a.hosts.first.contains('/')) {
      setState(() => _error = '请核对电脑地址和端口');
      return;
    }
    setState(() {
      _host.text = a.hosts.first;
      _port.text = a.port.toString();
      _token.text = a.token;
      _error = '';
    });
    final ok = await showDialog<bool>(context: context, builder: (c) => AlertDialog(
      title: const Text('已填写电脑和端口'),
      content: Text(a.label),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('仅填写')),
        FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('确认连接')),
      ],
    ));
    if (ok == true && mounted) await _connect(a);
  }

  PcAddress? _manual() {
    final h = _host.text.trim();
    if (h.isEmpty) return null;
    return PcAddress(hosts: [h], port: int.tryParse(_port.text.trim()) ?? 8796, token: _token.text.trim());
  }

  @override
  Widget build(BuildContext context) {
    final last = _last;
    return Scaffold(
      appBar: AppBar(title: const Text('连接电脑')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          FilledButton.icon(
            style: FilledButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 16)),
            onPressed: _connecting ? null : _scan,
            icon: const Icon(Icons.qr_code_scanner),
            label: const Text('扫码填写地址和端口', style: TextStyle(fontSize: 16)),
          ),
          const SizedBox(height: 6),
          const Hint('电脑上打开 InterviewMate → 左边“手机” → 扫屏幕上的二维码。手机和电脑要连同一个 Wi-Fi。'),
          if (_connecting) const Padding(padding: EdgeInsets.all(16), child: Center(child: CircularProgressIndicator())),
          if (_error.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 10), child: Text(_error, style: const TextStyle(color: AppColors.danger))),
          if (last != null) ...[
            const SizedBox(height: 16),
            SectionCard(
              title: '上次连接',
              child: ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.computer),
                title: Text(last.label),
                trailing: const Icon(Icons.chevron_right),
                onTap: _connecting ? null : () => _connect(last),
              ),
            ),
          ],
          const SizedBox(height: 16),
          SectionCard(
            title: '局域网里的电脑',
            trailing: _searching
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : IconButton(onPressed: _discover, icon: const Icon(Icons.refresh), tooltip: '重新查找'),
            child: _found.isEmpty
                ? Hint(_searching ? '正在查找…' : '没有找到。确认电脑上 InterviewMate 正在运行，并且和手机在同一个 Wi-Fi；也可以扫码或手动输入。')
                : Column(
                    children: [
                      for (final a in _found)
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: const Icon(Icons.computer),
                          title: Text(a.name.isEmpty ? a.hosts.first : a.name),
                          subtitle: Text('${a.hosts.first}:${a.port}'),
                          trailing: const Icon(Icons.chevron_right),
                          onTap: _connecting
                              ? null
                              : () {
                                  final tok = last != null && last.hosts.any(a.hosts.contains) ? last.token : '';
                                  _connect(PcAddress(hosts: a.hosts, port: a.port, token: tok, name: a.name));
                                },
                        ),
                    ],
                  ),
          ),
          const SizedBox(height: 16),
          SectionCard(
            title: '手动输入',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextField(controller: _host, decoration: const InputDecoration(labelText: '电脑地址', hintText: '例如 192.168.1.5'), keyboardType: TextInputType.url),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(child: TextField(controller: _port, decoration: const InputDecoration(labelText: '端口'), keyboardType: TextInputType.number)),
                    const SizedBox(width: 10),
                    Expanded(child: TextField(controller: _token, decoration: const InputDecoration(labelText: '口令'), keyboardType: TextInputType.number)),
                  ],
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: FilledButton.tonal(
                        onPressed: _connecting
                            ? null
                            : () {
                                final a = _manual();
                                if (a != null) _connect(a);
                              },
                        child: const Text('连接'),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: OutlinedButton(
                        onPressed: _connecting
                            ? null
                            : () {
                                final a = _manual();
                                if (a != null) _connect(a, importAfter: true);
                              },
                        child: const Text('连接并导入设置'),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                const Hint('“导入设置”会把电脑上的大模型 Key、术语表、面试资料复制到手机，手机独立同传时也能用。'),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// 扫二维码。
class ScanPage extends StatefulWidget {
  const ScanPage({super.key});

  @override
  State<ScanPage> createState() => _ScanPageState();
}

class _ScanPageState extends State<ScanPage> {
  bool _done = false;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('扫描电脑上的二维码')),
    body: Stack(
      children: [
        MobileScanner(
          onDetect: (cap) {
            if (_done) return;
            for (final b in cap.barcodes) {
              final v = b.rawValue;
              if (v != null && v.isNotEmpty) {
                _done = true;
                Navigator.of(context).pop(v);
                return;
              }
            }
          },
        ),
        const Positioned(
          left: 0,
          right: 0,
          bottom: 40,
          child: Text('对准电脑 InterviewMate“手机”页面上的二维码', textAlign: TextAlign.center, style: TextStyle(color: Colors.white, fontSize: 15, shadows: [Shadow(blurRadius: 4)])),
        ),
      ],
    ),
  );
}
