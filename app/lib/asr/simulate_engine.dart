import 'dart:async';
import 'dart:typed_data';

import 'asr.dart';

/// 演示脚本：不需要麦克风和模型，按时间逐词“说”出来，用来熟悉界面和测试大模型设置。
const demoInterview = <Map<String, Object>>[
  {'speaker': 'interviewer', 'at': 1.0, 'text': 'Thanks for joining us today. Could you briefly introduce yourself and your current research?'},
  {'speaker': 'me', 'at': 10.0, 'text': 'Sure. I am a PhD student at the Institute of Tibetan Plateau Research, and my work focuses on the'},
  {'speaker': 'me', 'at': 18.0, 'text': 'differentiable hydrological models for frozen ground.'},
  {'speaker': 'interviewer', 'at': 24.0, 'text': 'Interesting. How does your differentiable model represent permafrost thaw and its effect on runoff?'},
  {'speaker': 'me', 'at': 36.0, 'text': 'Um, we couple a, uh, a physical'},
  {'speaker': 'interviewer', 'at': 48.0, 'text': 'And if you joined our group, what would you like to work on in the first two years?'},
];

const demoMeeting = <Map<String, Object>>[
  {'speaker': 'interviewer', 'at': 1.0, 'text': "Okay, let's get started. Today we will review the snow cover results from the last field campaign."},
  {'speaker': 'interviewer', 'at': 9.0, 'text': 'The satellite product clearly underestimates snow depth above four thousand meters, especially in spring.'},
  {'speaker': 'me', 'at': 18.0, 'text': 'We saw a similar bias in our runoff simulations for the upper Yellow River.'},
  {'speaker': 'interviewer', 'at': 26.0, 'text': 'That is useful. Could you share how you corrected the precipitation input in your model?'},
  {'speaker': 'interviewer', 'at': 38.0, 'text': "Let's make that an action item. Please send the scripts to the group by next Friday."},
];

class SimulateEngine extends AsrEngine {
  SimulateEngine(this.script, {this.speed = 1.0, required this.clock});

  final List<Map<String, Object>> script;
  final double speed;

  /// 会话时间（秒）。
  final double Function() clock;
  final List<Timer> _timers = [];
  AsrSink? _sink;

  @override
  String get name => '演示';

  @override
  String get device => '演示';

  @override
  bool get needsAudio => false;

  @override
  Future<void> prepare(void Function(String) status) async {}

  @override
  Future<void> start(List<String> channels, AsrSink sink) async {
    _sink = sink;
    for (final item in script) {
      final ch = item['speaker'] as String;
      if (!channels.contains(ch)) continue;
      final at = (item['at'] as num).toDouble() / speed;
      final words = (item['text'] as String).split(' ');
      final perWord = 0.38 / speed;
      _after(at, () => _sink?.voiceActivity(ch, true));
      for (var i = 1; i <= words.length; i++) {
        final partial = words.take(i).join(' ');
        _after(at + i * perWord, () => _sink?.asrPartial(ch, partial));
      }
      final end = at + words.length * perWord + 0.3 / speed;
      _after(end, () {
        _sink?.voiceActivity(ch, false);
        _sink?.asrFinal(ch, item['text'] as String, at, end);
      });
    }
  }

  void _after(double t, void Function() fn) {
    final delay = t - clock();
    _timers.add(Timer(Duration(milliseconds: (delay * 1000).clamp(0, 1e9).round()), fn));
  }

  @override
  void feed(String ch, Float32List samples) {}

  @override
  Future<void> stop() async {
    for (final t in _timers) {
      t.cancel();
    }
    _timers.clear();
    _sink = null;
  }

  @override
  Future<void> dispose() => stop();
}
