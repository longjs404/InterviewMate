import 'dart:typed_data';

/// 识别结果的接收方（Controller）。
abstract class AsrSink {
  /// 临时结果（一句话还没说完）。text 为空表示这句作废。
  void asrPartial(String ch, String text);

  /// 一句话的最终结果；t0、t1 是会话内秒数。
  void asrFinal(String ch, String text, double t0, double t1);

  void asrError(String ch, String msg);

  void asrStatus(String msg);

  /// 没有真实音频的引擎（演示）自己报告说话状态。
  void voiceActivity(String ch, bool active);
}

/// 语音识别引擎。feed 收到的是连续的 16 kHz 单声道音频（没有声音时补静音），
/// 所以音频里的样本位置就是会话时间。
abstract class AsrEngine {
  /// 显示用名称，例如“本地 Parakeet”。
  String get name;

  /// cpu / 云端
  String get device;

  /// 是否需要真实音频（演示引擎不需要）。
  bool get needsAudio => true;

  /// 加载模型或检查配置（可能耗时）。失败时抛异常，消息给用户看。
  Future<void> prepare(void Function(String) status);

  Future<void> start(List<String> channels, AsrSink sink);

  void feed(String ch, Float32List samples);

  /// 停止：把正在说的那句话识别完再返回。
  Future<void> stop();

  Future<void> dispose();
}

/// 本地识别模型加载失败。stage：library 运行库 | recognizer 识别模型 | decode 试识别；
/// native 是底层库写出的原因（Windows 上从 logs/native.log 取），files 是每个模型文件的情况。
class AsrLoadError implements Exception {
  AsrLoadError(this.stage, this.message, {this.native = '', this.files = const []});

  final String stage;
  final String message;
  final String native;
  final List<String> files;

  @override
  String toString() => native.isEmpty ? message : '$message（$native）';
}
