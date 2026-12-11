import 'dart:io';

import 'package:flutter/services.dart';

/// 安卓音量键遥控：打开后按音量键不改音量，交给 onKey（'down' / 'up'）。离开页面时关掉。
class VolumeKeys {
  VolumeKeys._();

  static const _ch = MethodChannel('interviewmate/keys');
  static void Function(String key)? _onKey;

  static Future<void> enable(void Function(String key) onKey) async {
    if (!Platform.isAndroid) return;
    _onKey = onKey;
    _ch.setMethodCallHandler((call) async {
      if (call.method == 'volumeKey') _onKey?.call('${call.arguments}');
    });
    try {
      await _ch.invokeMethod<void>('volumeKeys', true);
    } catch (_) {}
  }

  static Future<void> disable() async {
    _onKey = null;
    if (!Platform.isAndroid) return;
    try {
      await _ch.invokeMethod<void>('volumeKeys', false);
    } catch (_) {}
  }
}
