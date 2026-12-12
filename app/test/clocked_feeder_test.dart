// 补静音：声音停了才补；程序卡一下（定时器和声音都晚到）时不能把静音插进一句话中间。
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:interviewmate/audio/capture.dart';
import 'package:interviewmate/audio/wav.dart';

void main() {
  late double now;
  late List<Float32List> got;
  late ClockedFeeder f;

  setUp(() {
    now = 0;
    got = [];
    f = ClockedFeeder(got.add, clock: () => now);
  });

  Float32List voice(double seconds) => Float32List((seconds * sampleRate).round())..fillRange(0, (seconds * sampleRate).round(), 0.5);
  int zeros() => got.fold(0, (a, x) => a + x.where((v) => v == 0).length);
  double outSeconds() => got.fold(0, (a, x) => a + x.length) / sampleRate;

  /// 正常情况：每 50 毫秒来一块声音，定时器每 100 毫秒一拍。
  void run(double until, {bool voiceOn = true}) {
    while (now < until - 1e-9) {
      now += 0.05;
      if (voiceOn) f.add(voice(0.05));
      if ((now * 20).round().isEven) f.tick();
    }
  }

  test('一直有声音：不补静音', () {
    run(2.0);
    expect(zeros(), 0);
    expect(outSeconds(), closeTo(2.0, 0.01));
  });

  test('程序卡了 0.6 秒，卡完先到定时器再到积压的声音：不插静音', () {
    run(0.4);
    now = 1.0; // 卡住
    f.tick(); // 来晚的一拍
    f.add(voice(0.6)); // 卡住期间积压的声音
    run(2.0);
    expect(zeros(), 0, reason: '一句话中间不能插静音');
    expect(outSeconds(), closeTo(2.0, 0.01));
  });

  test('程序卡了，卡完声音一小块一小块地到：也不插静音', () {
    run(0.4);
    now = 1.0;
    f.tick();
    for (var i = 0; i < 12; i++) {
      f.add(voice(0.05));
    }
    run(2.0);
    expect(zeros(), 0);
  });

  test('系统声音停了（不给数据）：补静音跟上会话时间', () {
    run(0.5);
    run(3.0, voiceOn: false);
    expect(zeros(), greaterThan(0));
    // 补到比会话时间少 0.1 秒左右
    expect(outSeconds(), closeTo(2.9, 0.15));
    // 声音回来后接着走，不再补
    final z = zeros();
    run(4.0);
    expect(zeros(), z);
  });

  test('没有声音时程序又卡了：这一拍不补，下一拍补上', () {
    run(0.5);
    run(0.8, voiceOn: false);
    now = 2.5; // 卡住
    f.tick();
    final before = outSeconds();
    now = 2.6;
    f.tick();
    expect(outSeconds(), greaterThan(before + 1.5));
    expect(outSeconds(), closeTo(2.5, 0.05));
  });
}
