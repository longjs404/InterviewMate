import 'dart:async';
import 'dart:typed_data';

import 'package:record/record.dart';

import 'capture.dart';
import 'wav.dart';

/// 安卓：麦克风 16 kHz 单声道 PCM 流（record 插件）。
class MobileCapture extends AudioCapture {
  final Map<String, AudioRecorder> _rec = {};
  final Map<String, StreamSubscription<Uint8List>> _subs = {};

  @override
  Future<void> start(String ch, String kind, String device, void Function(Float32List) onData, void Function(String) onError) async {
    await stop(ch);
    final r = AudioRecorder();
    if (!await r.hasPermission()) {
      onError('没有麦克风权限，请在系统设置里允许 InterviewMate 使用麦克风');
      await r.dispose();
      return;
    }
    final stream = await r.startStream(const RecordConfig(
      encoder: AudioEncoder.pcm16bits,
      sampleRate: sampleRate,
      numChannels: 1,
      autoGain: true,
      noiseSuppress: true,
    ));
    _rec[ch] = r;
    var carry = Uint8List(0);
    _subs[ch] = stream.listen((bytes) {
      // PCM16 两个字节一个样本：不完整的字节留到下一块
      var b = bytes;
      if (carry.isNotEmpty) {
        b = Uint8List(carry.length + bytes.length)
          ..setAll(0, carry)
          ..setAll(carry.length, bytes);
      }
      final even = b.length & ~1;
      carry = Uint8List.fromList(b.sublist(even));
      if (even > 0) onData(pcm16ToFloat(Uint8List.sublistView(b, 0, even)));
    }, onError: (Object e) => onError('麦克风出错：$e'));
  }

  @override
  Future<void> stop(String ch) async {
    await _subs.remove(ch)?.cancel();
    final r = _rec.remove(ch);
    if (r != null) {
      try {
        await r.stop();
      } catch (_) {}
      await r.dispose();
    }
  }

  @override
  Future<void> stopAll() async {
    for (final ch in [..._rec.keys]) {
      await stop(ch);
    }
  }
}
