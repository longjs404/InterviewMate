import 'dart:io';

import 'package:path/path.dart' as p;

/// 数据文件夹：
///   Windows：exe 旁边有 userdata 文件夹（便携版）就用它，否则 %LOCALAPPDATA%\InterviewMate
///   安卓：应用私有目录
/// 里面有 settings.json、glossary.yaml、knowledge/、profile/、sessions/、models/、logs/
class AppPaths {
  AppPaths(this.root, {String? modelsOverride}) : _models = modelsOverride;

  final String root;
  final String? _models;

  String get settings => p.join(root, 'settings.json');
  String get glossary => p.join(root, 'glossary.yaml');
  String get knowledge => p.join(root, 'knowledge');
  String get profile => p.join(root, 'profile');
  String get weaknesses => p.join(profile, 'weaknesses.json');
  String get sessions => p.join(root, 'sessions');
  String get models => (_models != null && _models.trim().isNotEmpty) ? _models : p.join(root, 'models');
  String get logs => p.join(root, 'logs');
  String get vadModel => p.join(root, 'models', 'silero_vad.onnx');

  void ensure() {
    for (final d in [root, knowledge, profile, sessions, models, logs, p.join(root, 'models')]) {
      Directory(d).createSync(recursive: true);
    }
  }

  /// Windows：便携版（exe 旁边有 userdata 文件夹）或 %LOCALAPPDATA%\InterviewMate。
  /// exe 旁边的 data 文件夹是 Flutter 自己的资源，不能用来放用户数据。
  static String windowsRoot() {
    final exeDir = File(Platform.resolvedExecutable).parent.path;
    final portable = Directory(p.join(exeDir, portableFolder));
    if (portable.existsSync()) return portable.path;
    final local = Platform.environment['LOCALAPPDATA'];
    if (local != null && local.isNotEmpty) return p.join(local, 'InterviewMate');
    return portable.path;
  }

  static const portableFolder = 'userdata';
}
