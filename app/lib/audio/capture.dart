import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

import 'wav.dart';

/// 采集一路声音（系统声音 loopback 或麦克风 mic），输出 16 kHz 单声道 float。
abstract class AudioCapture {
  /// kind：loopback 系统声音（会议软件里对方的声音）| mic 麦克风
  Future<void> start(String ch, String kind, String device, void Function(Float32List) onData, void Function(String) onError);

  Future<void> stop(String ch);

  Future<void> stopAll();

  /// 可选设备：名称列表（第一项是默认设备）。
  Future<List<String>> devices(String kind) async => const [];
}

/// 按墙上时间补静音：系统声音没人说话时 Windows 不给数据，补上静音后音频位置就等于会话时间。
class ClockedFeeder {
  ClockedFeeder(this.out, {this.maxLagSeconds = 0.25});

  final void Function(Float32List) out;
  final double maxLagSeconds;
  final _sw = Stopwatch();
  int fed = 0;
  Timer? _timer;

  void start() {
    fed = 0;
    _sw
      ..reset()
      ..start();
    _timer = Timer.periodic(const Duration(milliseconds: 100), (_) => _pad());
  }

  double get elapsed => _sw.elapsedMicroseconds / 1e6;

  void add(Float32List x) {
    _pad();
    fed += x.length;
    out(x);
  }

  void _pad() {
    final expected = (elapsed * sampleRate).floor();
    final lag = expected - fed;
    if (lag > maxLagSeconds * sampleRate) {
      final n = lag - (0.1 * sampleRate).floor();
      if (n > 0) {
        fed += n;
        out(Float32List(min(n, sampleRate * 30)));
      }
    }
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
    _sw.stop();
  }
}

/// 从 WAV 文件按实时速度读出（测试、演示用）。
class FileCapture extends AudioCapture {
  FileCapture(this.files, {this.speed = 1.0, this.offsets = const {}});

  /// ch -> wav 路径
  final Map<String, String> files;
  final double speed;

  /// ch -> 开始前等待秒数
  final Map<String, double> offsets;
  final Map<String, Timer> _timers = {};

  @override
  Future<void> start(String ch, String kind, String device, void Function(Float32List) onData, void Function(String) onError) async {
    final path = files[ch];
    if (path == null) return;
    final Float32List x;
    try {
      x = readWav(path);
    } catch (e) {
      onError('读取 $path 失败：$e');
      return;
    }
    final startAt = DateTime.now().add(Duration(milliseconds: ((offsets[ch] ?? 0) * 1000).round()));
    var pos = 0;
    _timers[ch] = Timer.periodic(const Duration(milliseconds: 50), (t) {
      final ms = DateTime.now().difference(startAt).inMilliseconds;
      if (ms < 0) return;
      final want = min(x.length, (ms / 1000 * sampleRate * speed).floor());
      if (want > pos) {
        onData(Float32List.fromList(x.sublist(pos, want)));
        pos = want;
      }
      if (pos >= x.length) t.cancel();
    });
  }

  @override
  Future<void> stop(String ch) async => _timers.remove(ch)?.cancel();

  @override
  Future<void> stopAll() async {
    for (final t in _timers.values) {
      t.cancel();
    }
    _timers.clear();
  }
}
