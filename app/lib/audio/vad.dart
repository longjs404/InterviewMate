import 'dart:collection';
import 'dart:math';
import 'dart:typed_data';

import 'wav.dart';

const frameSamples = 480; // 30 ms
const frameSeconds = frameSamples / sampleRate;

/// VAD 事件的接收方。
abstract class SegmentListener {
  /// 说话状态变化（含 0.3 秒拖尾）。
  void onActivity(bool active);

  /// 一段话开始（会话内秒数）。
  void onSegmentStart(double t0) {}

  /// 说话进行中，每处理一块音频调用一次：从开头到现在的音频。
  void onSegmentUpdate(Float32List audio, double t0) {}

  /// 一段话结束。
  void onSegmentEnd(Float32List audio, double t0, double t1) {}
}

/// 基于能量和自适应噪声底的 VAD（与原版相同的算法）。
/// 用于：说话状态（判断对方是否说完、我是否卡壳），以及分段上传的云端识别。
class EnergySegmenter {
  EnergySegmenter(this.listener, {
    this.thresholdDb = 9.0,
    this.absFloorDb = -52.0,
    this.silenceEnd = 0.6,
    this.maxSegment = 12.0,
    this.minSpeech = 0.3,
    this.emitUpdates = false,
  });

  final SegmentListener listener;
  final double thresholdDb;
  final double absFloorDb;
  final double silenceEnd;
  final double maxSegment;
  final double minSpeech;

  /// 是否在说话过程中发 update（分段识别的临时结果要用）。
  final bool emitUpdates;

  double noise = -70;
  int n = 0;
  Float32List _left = Float32List(0);
  final _preroll = Queue<Float32List>();
  bool inSpeech = false;
  final List<Float32List> _buf = [];
  int _segStart = 0;
  int _lastVoice = 0;
  int _voiced = 0;
  int _consec = 0;
  bool active = false;
  double levelDb = -100;

  double get timeS => n * frameSeconds;

  Float32List _concat(List<Float32List> parts, [int? maxLen]) {
    var total = 0;
    for (final p in parts) {
      total += p.length;
    }
    if (maxLen != null) total = min(total, maxLen);
    final out = Float32List(total);
    var off = 0;
    for (final p in parts) {
      if (off >= total) break;
      final take = min(p.length, total - off);
      out.setRange(off, off + take, p);
      off += take;
    }
    return out;
  }

  void _endSegment({bool forceContinue = false}) {
    if (_buf.isEmpty) {
      inSpeech = false;
      return;
    }
    final keepTail = (0.2 / frameSeconds).round();
    final endFrame = forceContinue ? n : min(n, _lastVoice + keepTail);
    final nFrames = max(endFrame - _segStart, 1);
    final audio = _concat(_buf, nFrames * frameSamples);
    final t0 = _segStart * frameSeconds, t1 = endFrame * frameSeconds;
    if (_voiced * frameSeconds >= minSpeech) listener.onSegmentEnd(audio, t0, t1);
    _buf.clear();
    _voiced = 0;
    if (forceContinue) {
      _segStart = n;
      inSpeech = true;
    } else {
      inSpeech = false;
    }
  }

  void process(Float32List chunk) {
    var x = chunk;
    if (_left.isNotEmpty) {
      x = Float32List(_left.length + chunk.length)
        ..setRange(0, _left.length, _left)
        ..setRange(_left.length, _left.length + chunk.length, chunk);
    }
    final nfull = x.length ~/ frameSamples;
    _left = Float32List.fromList(x.sublist(nfull * frameSamples));
    for (var i = 0; i < nfull; i++) {
      final fr = Float32List.sublistView(x, i * frameSamples, (i + 1) * frameSamples);
      var s = 0.0;
      for (final v in fr) {
        s += v * v;
      }
      final rms = sqrt(s / frameSamples) + 1e-10;
      final db = max(20 * log(rms) / ln10, -100.0);
      levelDb = db;
      final voice = db > max(noise + thresholdDb, absFloorDb);
      if (!voice) {
        noise = db < noise ? 0.7 * noise + 0.3 * db : 0.98 * noise + 0.02 * db;
      }
      n++;
      if (voice) {
        _lastVoice = n;
        if (!active) {
          active = true;
          listener.onActivity(true);
        }
      } else if (active && (n - _lastVoice) * frameSeconds > 0.3) {
        active = false;
        listener.onActivity(false);
      }
      final frame = Float32List.fromList(fr);
      if (inSpeech) {
        _buf.add(frame);
        if (voice) _voiced++;
        if ((n - _lastVoice) * frameSeconds >= silenceEnd) {
          _endSegment();
        } else if ((n - _segStart) * frameSeconds >= maxSegment) {
          _endSegment(forceContinue: true);
          listener.onSegmentStart(_segStart * frameSeconds);
        }
      } else {
        _preroll.add(frame);
        // Keep 600 ms including the three confirmation frames for soft onsets.
        if (_preroll.length > 20) _preroll.removeFirst();
        _consec = voice ? _consec + 1 : 0;
        if (_consec >= 3) {
          inSpeech = true;
          _buf
            ..clear()
            ..addAll(_preroll);
          _segStart = n - _buf.length;
          _voiced = _consec;
          _preroll.clear();
          _consec = 0;
          listener.onSegmentStart(_segStart * frameSeconds);
        }
      }
    }
    if (emitUpdates && inSpeech && _buf.isNotEmpty) {
      listener.onSegmentUpdate(_concat(_buf), _segStart * frameSeconds);
    }
  }

  void flush() {
    if (inSpeech) _endSegment();
    if (active) {
      active = false;
      listener.onActivity(false);
    }
  }
}
