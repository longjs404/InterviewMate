import 'dart:async';
import 'dart:typed_data';

import '../win/native.dart';
import 'capture.dart';

/// Windows：im_native.dll 里的 WASAPI 采集（系统声音环回 + 麦克风），每 40 毫秒取一次数据。
class WinCapture extends AudioCapture {
  WinCapture(this.native) {
    _sub = native.events.where((e) => e.kind == NativeEvent.audio).listen(_onDeviceLost);
  }

  final WinNative native;
  final Map<String, _Ch> _chans = {};
  StreamSubscription<NativeEvent>? _sub;

  static int _index(String ch) => ch == 'me' ? 1 : 0;

  @override
  Future<void> start(String ch, String kind, String device, void Function(Float32List) onData, void Function(String) onError) async {
    await stop(ch);
    final c = _Ch(ch, kind == 'loopback' ? 0 : 1, device, onData, onError);
    _chans[ch] = c;
    _open(c);
  }

  void _open(_Ch c) {
    final r = native.audioStart(_index(c.ch), c.kind, c.device);
    if (r != 1) {
      c.onError('${c.kind == 0 ? '系统声音' : '麦克风'}打开失败（代码 $r），3 秒后重试');
      c.retry = Timer(const Duration(seconds: 3), () => _open(c));
      return;
    }
    c.timer?.cancel();
    c.timer = Timer.periodic(const Duration(milliseconds: 40), (_) {
      final x = native.audioRead(_index(c.ch));
      if (x.isNotEmpty) c.onData(x);
    });
  }

  void _onDeviceLost(NativeEvent e) {
    for (final c in _chans.values) {
      if (_index(c.ch) == e.a) {
        c.onError('${c.kind == 0 ? '系统声音' : '麦克风'}设备断开，3 秒后重新打开');
        c.retry?.cancel();
        c.retry = Timer(const Duration(seconds: 3), () => _open(c));
      }
    }
  }

  @override
  Future<void> stop(String ch) async {
    final c = _chans.remove(ch);
    if (c == null) return;
    c.timer?.cancel();
    c.retry?.cancel();
    native.audioStop(_index(ch));
  }

  @override
  Future<void> stopAll() async {
    for (final ch in [..._chans.keys]) {
      await stop(ch);
    }
  }

  @override
  Future<List<String>> devices(String kind) async {
    final list = native.audioDevices(kind == 'loopback' ? 0 : 1);
    return [for (final d in list) d.$1];
  }

  double peak(String ch) => native.audioPeak(_index(ch));

  void dispose() => _sub?.cancel();
}

class _Ch {
  _Ch(this.ch, this.kind, this.device, this.onData, this.onError);

  final String ch;
  final int kind;
  final String device;
  final void Function(Float32List) onData;
  final void Function(String) onError;
  Timer? timer;
  Timer? retry;
}
