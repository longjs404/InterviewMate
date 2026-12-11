import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../core/live_state.dart';
import '../core/util.dart';
import 'lan_server.dart' show discoveryPort, discoveryProbe;

/// 电脑的地址：扫码或自动发现得到，可能有多个 IP（有线、无线）。
class PcAddress {
  const PcAddress({required this.hosts, required this.port, required this.token, this.name = ''});

  final List<String> hosts;
  final int port;
  final String token;
  final String name;

  String get label => '${name.isEmpty ? '' : '$name · '}${hosts.isEmpty ? '?' : hosts.first}:$port';

  /// 解析扫码内容：http://IP:端口/?t=口令&h=IP1,IP2  或  interviewmate://connect?h=..&p=..&t=..  或  IP:端口
  static PcAddress? parse(String raw, {String token = ''}) {
    final s = raw.trim();
    if (s.isEmpty) return null;
    final uri = Uri.tryParse(s.contains('://') ? s : 'http://$s');
    if (uri == null) return null;
    final q = uri.queryParameters;
    final hosts = <String>[];
    if (uri.scheme.startsWith('http') && uri.host.isNotEmpty) hosts.add(uri.host);
    for (final h in (q['h'] ?? '').split(',')) {
      if (h.trim().isNotEmpty && !hosts.contains(h.trim())) hosts.add(h.trim());
    }
    if (hosts.isEmpty) return null;
    final port = int.tryParse(q['p'] ?? '') ?? (uri.hasPort ? uri.port : 8796);
    return PcAddress(hosts: hosts, port: port, token: q['t'] ?? token, name: q['n'] ?? '');
  }

  String toUrl() => 'http://${hosts.first}:$port/?t=$token&h=${hosts.join(',')}';
}

/// 在局域网里广播找电脑（电脑端开着 InterviewMate 时回复）。
Future<List<PcAddress>> discoverPcs({Duration wait = const Duration(milliseconds: 1500)}) async {
  final found = <String, PcAddress>{};
  RawDatagramSocket? sock;
  try {
    sock = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
    sock.broadcastEnabled = true;
    sock.listen((ev) {
      if (ev != RawSocketEvent.read) return;
      final d = sock?.receive();
      if (d == null) return;
      try {
        final m = asMap(jsonDecode(utf8.decode(d.data)));
        if (m['app'] != 'InterviewMate') return;
        final ips = [for (final v in asList(m['ips'])) asStr(v)];
        final from = d.address.address;
        final hosts = [from, ...ips.where((x) => x != from)];
        found[from] = PcAddress(hosts: hosts, port: asInt(m['port'], 8796), token: '', name: asStr(m['name']));
      } catch (_) {}
    });
    final probe = utf8.encode(discoveryProbe);
    final targets = {'255.255.255.255', ...await _subnetBroadcasts()};
    for (var i = 0; i < 3; i++) {
      for (final t in targets) {
        try {
          sock.send(probe, InternetAddress(t), discoveryPort);
        } catch (_) {}
      }
      await Future<void>.delayed(Duration(milliseconds: wait.inMilliseconds ~/ 3));
    }
  } catch (_) {
  } finally {
    sock?.close();
  }
  return found.values.toList();
}

/// 各网卡的 /24 广播地址（有些路由器不转发 255.255.255.255）。
Future<Set<String>> _subnetBroadcasts() async {
  final out = <String>{};
  try {
    for (final nic in await NetworkInterface.list(type: InternetAddressType.IPv4)) {
      for (final a in nic.addresses) {
        final p = a.address.split('.');
        if (p.length == 4 && !a.isLoopback) out.add('${p[0]}.${p[1]}.${p[2]}.255');
      }
    }
  } catch (_) {}
  return out;
}

/// 手机端：连接电脑，把收到的内容写进 LiveState；断线自动重连。
class LanClient {
  LanClient(this.state, {this.deviceName = '手机'});

  final LiveState state;
  final String deviceName;
  PcAddress? address;
  WebSocket? _ws;
  bool _closed = true;
  int _retry = 0;
  Timer? _retryTimer;

  /// connecting | connected | waiting（等待重连）| failed | closed
  String phase = 'closed';
  String message = '';
  String pcName = '';
  bool control = false;
  String connectedHost = '';
  final changes = StreamController<void>.broadcast();
  final toasts = StreamController<String>.broadcast();

  bool get connected => phase == 'connected';

  void _set(String p, [String msg = '']) {
    phase = p;
    message = msg;
    if (!changes.isClosed) changes.add(null);
  }

  Future<bool> connect(PcAddress a) async {
    await close();
    address = a;
    _closed = false;
    _retry = 0;
    return _open();
  }

  Future<bool> _open() async {
    final a = address;
    if (a == null || _closed) return false;
    _set('connecting', '正在连接 ${a.label}…');
    final name = Uri.encodeQueryComponent(deviceName);
    // 多个 IP 同时试，先连上的用
    final c = Completer<(WebSocket, String)?>();
    var pending = a.hosts.length;
    final errors = <String>[];
    for (final h in a.hosts) {
      WebSocket.connect('ws://$h:${a.port}/ws?t=${Uri.encodeQueryComponent(a.token)}&name=$name')
          .timeout(const Duration(seconds: 4))
          .then((ws) {
            if (c.isCompleted) {
              ws.close();
            } else {
              c.complete((ws, h));
            }
          })
          .catchError((Object e) {
            errors.add(_explain(e));
            if (--pending == 0 && !c.isCompleted) c.complete(null);
          });
    }
    final r = await c.future;
    if (_closed) {
      await r?.$1.close();
      return false;
    }
    if (r == null) {
      final msg = errors.isEmpty ? '连不上电脑' : errors.first;
      if (_retry == 0 && errors.any((e) => e.contains('口令'))) {
        _set('failed', msg);
        _closed = true;
        return false;
      }
      _scheduleRetry(msg);
      return false;
    }
    final (ws, host) = r;
    _ws = ws;
    connectedHost = host;
    ws.pingInterval = const Duration(seconds: 8);
    _retry = 0;
    _set('connected', '已连接 ${pcName.isEmpty ? host : pcName}');
    ws.listen(_onMessage, onDone: _onDone, onError: (Object _) => _onDone(), cancelOnError: true);
    return true;
  }

  String _explain(Object e) {
    final s = '$e';
    if (s.contains('403') || s.contains('not upgraded')) return '口令不对，请重新扫码或输入电脑上显示的口令';
    if (e is TimeoutException) return '连接超时：确认手机和电脑在同一个 Wi-Fi，电脑防火墙允许 InterviewMate';
    if (s.contains('refused')) return '电脑拒绝连接：确认电脑上 InterviewMate 正在运行并开启了手机连接';
    if (s.contains('unreachable') || s.contains('No route')) return '找不到电脑：确认手机和电脑在同一个局域网';
    return '连接失败：$s';
  }

  void _onDone() {
    _ws = null;
    if (_closed) return;
    _scheduleRetry('连接断开');
  }

  void _scheduleRetry(String why) {
    _retry++;
    final secs = [1, 2, 3, 5, 8, 10][(_retry - 1).clamp(0, 5)];
    _set('waiting', '$why，$secs 秒后重连（第 $_retry 次）');
    _retryTimer?.cancel();
    _retryTimer = Timer(Duration(seconds: secs), _open);
  }

  /// 立即重连（界面上的“重连”按钮）。
  void reconnectNow() {
    if (address == null) return;
    _closed = false;
    _retryTimer?.cancel();
    _open();
  }

  void _onMessage(Object? data) {
    if (data is! String) return;
    Map<String, dynamic> m;
    try {
      m = asMap(jsonDecode(data));
    } catch (_) {
      return;
    }
    switch (asStr(m['type'])) {
      case 'hello':
        pcName = asStr(m['name']);
        control = asBool(m['control']);
        _set('connected', '已连接 ${pcName.isEmpty ? connectedHost : pcName}');
      case 'snapshot':
        state.applySnapshot(m);
        state.changed();
      case 'entry':
        state.upsert(Entry.fromJson(asMap(m['entry'])));
        state.changed();
      case 'remove':
        state.remove(asInt(m['id']));
        state.changed();
      case 'clear':
        state.clear();
        state.changed();
      case 'answer':
        state.answerText = asStr(m['text']);
        state.answerStatus = asStr(m['status']);
        state.changed();
      case 'hint':
        state.hintText = asStr(m['text']);
        state.hintTitle = asStr(m['title']);
        state.changed();
      case 'meta':
        state.applyMeta(m);
        state.changed();
      case 'toast':
        if (!toasts.isClosed) toasts.add(asStr(m['text']));
    }
  }

  /// 遥控电脑：AI 立即回答、回溯、求助、中译英……
  void command(String action, [String text = '']) {
    try {
      _ws?.add(jsonEncode({'type': 'cmd', 'action': action, 'text': text}));
    } catch (_) {}
  }

  Future<void> close() async {
    _closed = true;
    _retryTimer?.cancel();
    final ws = _ws;
    _ws = null;
    try {
      await ws?.close(WebSocketStatus.normalClosure);
    } catch (_) {}
    _set('closed');
  }

  Future<void> dispose() async {
    await close();
    await changes.close();
    await toasts.close();
  }

  /// 从电脑导入设置（大模型、云识别、术语表、面试资料）。
  static Future<Map<String, dynamic>> fetchConfig(PcAddress a) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 4);
    try {
      Object? last;
      for (final h in a.hosts) {
        try {
          final req = await client.getUrl(Uri.parse('http://$h:${a.port}/api/config?t=${Uri.encodeQueryComponent(a.token)}'));
          final res = await req.close().timeout(const Duration(seconds: 6));
          final body = await res.transform(utf8.decoder).join();
          final m = asMap(jsonDecode(body));
          if (res.statusCode != 200) throw Exception(asStr(m['error'], 'HTTP ${res.statusCode}'));
          return {...m, '_host': h};
        } catch (e) {
          last = e;
        }
      }
      throw Exception('导入失败：$last');
    } finally {
      client.close(force: true);
    }
  }
}
