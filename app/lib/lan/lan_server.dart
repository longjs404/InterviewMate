import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../core/glossary.dart';
import '../core/live_state.dart';
import '../core/settings.dart';
import '../core/util.dart';
import '../llm/llm.dart';
import 'web_viewer.dart';

const appVersion = '2.0.1';
const discoveryPort = 8797;
const discoveryProbe = 'INTERVIEWMATE_DISCOVER_V1';

/// 手机能遥控的动作（设置里允许遥控时）。
const remoteActions = {
  'ai_answer_now', 'toggle_auto_answer', 'history_prev', 'history_next', 'assistant_help_now', 'quick_phrases', 'toggle_running', 'mock_next',
  'hide_ui', 'save_expression',
};

/// 本机的局域网 IPv4 地址，常用网卡（WLAN、以太网、192.168.*）排前面，虚拟网卡排后面。
Future<List<String>> localIps() async {
  final out = <(int, String)>[];
  try {
    final ifs = await NetworkInterface.list(type: InternetAddressType.IPv4, includeLoopback: false, includeLinkLocal: false);
    for (final nic in ifs) {
      final name = nic.name.toLowerCase();
      final virtual = RegExp(r'vmware|virtualbox|vbox|hyper-v|vethernet|wsl|docker|loopback|tailscale|zerotier|vpn|tap|tun|utun|br-|virbr').hasMatch(name);
      for (final a in nic.addresses) {
        final ip = a.address;
        if (ip.startsWith('169.254.') || ip.startsWith('127.')) continue;
        var rank = virtual ? 50 : 10;
        if (ip.startsWith('192.168.')) rank -= 5;
        if (RegExp(r'wi-?fi|wlan|wireless|无线|ethernet|以太网|^en|^eth|^wl').hasMatch(name)) rank -= 3;
        out.add((rank, ip));
      }
    }
  } catch (_) {}
  out.sort((a, b) => a.$1.compareTo(b.$1));
  return [for (final e in out) e.$2];
}

class LanClientInfo {
  LanClientInfo(this.socket, this.address, this.name);

  final WebSocket socket;
  final String address;
  final String name;
  final DateTime since = DateTime.now();
}

/// 电脑端：把识别、翻译、AI 回答、表达助手实时推给手机。
/// 网页：http://电脑IP:8796/?t=口令 （手机浏览器直接看）；手机 App 走 /ws；自动发现走 UDP 8797。
class LanServer {
  LanServer({required this.settings, required this.state, this.llm, this.glossary, this.onCommand, this.onStatus, this.hostName});

  final Settings settings;
  final LiveState state;
  final LlmService? llm;
  final Glossary Function()? glossary;

  /// 手机发来的遥控命令（action，text）。
  final void Function(String action, String text)? onCommand;
  final void Function(String)? onStatus;
  final String? hostName;

  HttpServer? _http;
  RawDatagramSocket? _udp;
  StreamSubscription<LiveEvent>? _sub;
  final List<LanClientInfo> clients = [];
  final Map<int, Entry> _pendingEntries = {};
  final Set<int> _pendingRemoves = {};
  bool _pendingClear = false, _pendingAnswer = false, _pendingHint = false, _pendingMeta = false;
  Timer? _flush;
  final Map<String, (int, DateTime)> _badTokens = {};
  List<String> ips = [];
  String error = '';
  final changes = StreamController<void>.broadcast();

  bool get running => _http != null;

  int get port => _http?.port ?? settings.integer('lan.port', 8796);

  String get token => settings.str('lan.token');

  String get name => hostName ?? Platform.localHostname;

  /// 扫码地址：普通相机扫出来能直接在浏览器里打开网页版；InterviewMate App 扫码直接连接。
  String get connectUrl {
    final h = ips.isEmpty ? '127.0.0.1' : ips.first;
    return 'http://$h:$port/?t=$token&h=${ips.join(',')}';
  }

  Future<bool> start() async {
    if (running) return true;
    error = '';
    final p = settings.integer('lan.port', 8796);
    try {
      _http = await HttpServer.bind(InternetAddress.anyIPv4, p, shared: false);
    } catch (e) {
      error = '端口 $p 被占用或没有权限（$e）。可在设置里换一个端口。';
      onStatus?.call('手机连接服务启动失败：$error');
      _changed();
      return false;
    }
    _http!.listen(_onRequest, onError: (Object e) {});
    ips = await localIps();
    try {
      _udp = await RawDatagramSocket.bind(InternetAddress.anyIPv4, discoveryPort, reuseAddress: true);
      _udp!.broadcastEnabled = true;
      _udp!.listen(_onUdp);
    } catch (_) {
      // 自动发现不可用时仍可扫码或手动输入地址
    }
    _sub = state.events.listen(_onEvent);
    _flush = Timer.periodic(const Duration(milliseconds: 100), (_) => _flushPending());
    onStatus?.call('手机连接已开启：${ips.isEmpty ? '没有找到局域网地址' : '${ips.first}:$port'}，请在手机连接页查看配对信息');
    _changed();
    return true;
  }

  Future<void> stop() async {
    _flush?.cancel();
    await _sub?.cancel();
    _sub = null;
    for (final c in [...clients]) {
      try {
        await c.socket.close(WebSocketStatus.goingAway);
      } catch (_) {}
    }
    clients.clear();
    _udp?.close();
    _udp = null;
    await _http?.close(force: true);
    _http = null;
    _changed();
  }

  Future<void> restart() async {
    await stop();
    await start();
  }

  void _changed() {
    if (!changes.isClosed) changes.add(null);
  }

  // ---------------------------------------------------------------- 自动发现
  void _onUdp(RawSocketEvent ev) {
    if (ev != RawSocketEvent.read) return;
    final d = _udp?.receive();
    if (d == null) return;
    if (utf8.decode(d.data, allowMalformed: true).trim() != discoveryProbe) return;
    final reply = jsonEncode({'app': 'InterviewMate', 'version': appVersion, 'name': name, 'port': port, 'ips': ips});
    try {
      _udp?.send(utf8.encode(reply), d.address, d.port);
    } catch (_) {}
  }

  // ---------------------------------------------------------------- HTTP / WebSocket
  bool _checkToken(HttpRequest req) {
    final ip = req.connectionInfo?.remoteAddress.address ?? '';
    final bad = _badTokens[ip];
    if (bad != null && bad.$1 >= 5 && DateTime.now().difference(bad.$2).inSeconds < 60) return false;
    final ok = req.uri.queryParameters['t'] == token && token.isNotEmpty;
    if (!ok) {
      _badTokens[ip] = ((bad?.$1 ?? 0) + 1, DateTime.now());
    } else {
      _badTokens.remove(ip);
    }
    return ok;
  }

  Future<void> _onRequest(HttpRequest req) async {
    final res = req.response;
    res.headers.set('Access-Control-Allow-Origin', '*');
    res.headers.set('Cache-Control', 'no-store');
    try {
      switch (req.uri.path) {
        case '/ws':
          if (!WebSocketTransformer.isUpgradeRequest(req)) {
            res.statusCode = HttpStatus.badRequest;
            break;
          }
          if (!_checkToken(req)) {
            res.statusCode = HttpStatus.forbidden;
            res.write('口令不对');
            break;
          }
          final ws = await WebSocketTransformer.upgrade(req);
          _addClient(ws, req.connectionInfo?.remoteAddress.address ?? '?', req.uri.queryParameters['name'] ?? '浏览器');
          return;
        case '/api/info':
          res.headers.contentType = ContentType.json;
          res.write(jsonEncode({'app': 'InterviewMate', 'version': appVersion, 'name': name, 'port': port, 'ips': ips}));
        case '/api/config':
          res.headers.contentType = ContentType.json;
          if (!_checkToken(req)) {
            res.statusCode = HttpStatus.forbidden;
            res.write(jsonEncode({'error': '口令不对'}));
          } else if (!settings.flag('lan.share_settings', true)) {
            res.statusCode = HttpStatus.forbidden;
            res.write(jsonEncode({'error': '电脑端没有允许导入设置（设置 → 手机连接）'}));
          } else {
            res.write(jsonEncode(exportConfig()));
            onStatus?.call('手机 ${req.connectionInfo?.remoteAddress.address ?? ''} 导入了大模型和术语表设置');
          }
        case '/':
        case '/index.html':
          res.headers.contentType = ContentType.html;
          res.write(webViewerHtml);
        default:
          res.statusCode = HttpStatus.notFound;
      }
    } catch (e) {
      res.statusCode = HttpStatus.internalServerError;
    }
    try {
      await res.close();
    } catch (_) {}
  }

  /// 给手机导入：大模型服务商、语音识别云服务、术语表、面试资料。
  Map<String, dynamic> exportConfig() => {
    'app': 'InterviewMate',
    'version': appVersion,
    'llm': llm?.exportProviders() ?? {},
    'asr_cloud': {
      'dashscope': settings.section('asr.dashscope'),
      'openai_compat': settings.section('asr.openai_compat'),
    },
    'general': {
      for (final k in ['mode', 'source_lang', 'target_lang', 'domain']) k: settings.get('general.$k'),
    },
    'interview': settings.section('interview'),
    'meeting': settings.section('meeting'),
    'glossary': glossary?.call().terms ?? const {},
  };

  void _addClient(WebSocket ws, String address, String name) {
    ws.pingInterval = const Duration(seconds: 10);
    final c = LanClientInfo(ws, address, name);
    clients.add(c);
    onStatus?.call('手机已连接：$name（$address）');
    _changed();
    _send(c, {'type': 'hello', 'app': 'InterviewMate', 'version': appVersion, 'name': this.name, 'control': settings.flag('lan.allow_control', true)});
    _send(c, {'type': 'snapshot', ...state.snapshot()});
    ws.listen(
      (data) => _onClientMessage(c, data),
      onDone: () => _drop(c),
      onError: (Object _) => _drop(c),
      cancelOnError: true,
    );
  }

  void _drop(LanClientInfo c) {
    if (clients.remove(c)) {
      onStatus?.call('手机已断开：${c.name}（${c.address}）');
      _changed();
    }
  }

  void _onClientMessage(LanClientInfo c, Object? data) {
    if (data is! String) return;
    Map<String, dynamic> m;
    try {
      m = asMap(jsonDecode(data));
    } catch (_) {
      return;
    }
    switch (asStr(m['type'])) {
      case 'snapshot_request':
        _send(c, {'type': 'snapshot', ...state.snapshot()});
      case 'cmd':
        if (!settings.flag('lan.allow_control', true)) {
          _send(c, {'type': 'toast', 'text': '电脑端没有允许手机遥控（设置 → 手机连接）'});
          return;
        }
        final action = asStr(m['action']);
        final text = asStr(m['text']);
        if (action == 'express' && text.trim().isNotEmpty) {
          onCommand?.call('express', text.trim().length > 500 ? text.trim().substring(0, 500) : text.trim());
        } else if (remoteActions.contains(action)) {
          onCommand?.call(action, '');
        }
    }
  }

  void _send(LanClientInfo c, Map<String, dynamic> m) {
    try {
      c.socket.add(jsonEncode(m));
    } catch (_) {}
  }

  void _broadcast(Map<String, dynamic> m) {
    if (clients.isEmpty) return;
    final s = jsonEncode(m);
    for (final c in [...clients]) {
      try {
        c.socket.add(s);
      } catch (_) {
        _drop(c);
      }
    }
  }

  // ---------------------------------------------------------------- 状态变化合并后每 100 毫秒推一次
  void _onEvent(LiveEvent e) {
    if (clients.isEmpty) return;
    switch (e.type) {
      case 'entry':
        final en = e.entry;
        if (en != null) {
          _pendingEntries[en.id] = en;
          _pendingRemoves.remove(en.id);
        }
      case 'remove':
        _pendingEntries.remove(e.id);
        _pendingRemoves.add(e.id);
      case 'clear':
        _pendingClear = true;
        _pendingEntries.clear();
        _pendingRemoves.clear();
      case 'answer':
        _pendingAnswer = true;
      case 'hint':
        _pendingHint = true;
      case 'meta':
        _pendingMeta = true;
    }
  }

  void _flushPending() {
    if (clients.isEmpty) {
      _pendingEntries.clear();
      _pendingRemoves.clear();
      _pendingClear = _pendingAnswer = _pendingHint = _pendingMeta = false;
      return;
    }
    if (_pendingClear) {
      // 清空后直接发整份快照
      _pendingClear = false;
      _pendingEntries.clear();
      _pendingRemoves.clear();
      _pendingAnswer = _pendingHint = _pendingMeta = false;
      _broadcast({'type': 'snapshot', ...state.snapshot()});
      return;
    }
    for (final id in _pendingRemoves) {
      _broadcast({'type': 'remove', 'id': id});
    }
    _pendingRemoves.clear();
    for (final e in _pendingEntries.values) {
      _broadcast({'type': 'entry', 'entry': e.toJson()});
    }
    _pendingEntries.clear();
    if (_pendingAnswer) {
      _pendingAnswer = false;
      _broadcast({'type': 'answer', 'text': state.answerText, 'status': state.answerStatus});
    }
    if (_pendingHint) {
      _pendingHint = false;
      _broadcast({'type': 'hint', 'text': state.hintText, 'title': state.hintTitle});
    }
    if (_pendingMeta) {
      _pendingMeta = false;
      _broadcast({'type': 'meta', ...state.meta()});
    }
  }
}
