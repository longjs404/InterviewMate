import 'dart:io';

import 'package:yaml/yaml.dart';

import 'util.dart';

/// 术语表（与原版 glossary.yaml 格式相同）：
/// terms:
///   permafrost: 多年冻土
class Glossary {
  Glossary([Map<String, String>? terms]) : terms = terms ?? {} {
    _build();
  }

  final Map<String, String> terms;
  List<(RegExp, String, String)> _patterns = [];

  static Glossary parse(String yamlText) {
    final out = <String, String>{};
    try {
      final doc = loadYaml(yamlText);
      final m = doc is Map ? (doc['terms'] is Map ? doc['terms'] as Map : doc) : const {};
      for (final e in m.entries) {
        final k = '${e.key}'.trim(), v = '${e.value ?? ''}'.trim();
        if (k.isNotEmpty && v.isNotEmpty && k != 'terms') out[k] = v;
      }
    } catch (_) {}
    return Glossary(out);
  }

  static Future<Glossary> load(String path) async {
    try {
      final f = File(path);
      if (!await f.exists()) return Glossary();
      return parse(await f.readAsString());
    } catch (_) {
      return Glossary();
    }
  }

  /// 写回 YAML（保留开头的说明）。
  static String toYaml(Map<String, String> terms) {
    String q(String s) {
      final needs = s.isEmpty ||
          RegExp(r'''^[\s\-?:,\[\]{}#&*!|>'"%@`]|[:#]\s|\s$|^(true|false|yes|no|null|~)$''', caseSensitive: false).hasMatch(s) ||
          s.contains(': ') ||
          num.tryParse(s) != null;
      return needs ? '"${s.replaceAll(r'\', r'\\').replaceAll('"', r'\"')}"' : s;
    }

    final b = StringBuffer()
      ..writeln('# 专业术语表：英文: 中文')
      ..writeln('# 用于 1) 翻译时统一术语  2) 语音识别热词（提高专有名词识别率）')
      ..writeln('# 可随时增删，保存后下次开始会话时生效。人名、地名、模型名也可以加进来。')
      ..writeln('terms:');
    terms.forEach((k, v) => b.writeln('  ${q(k)}: ${q(v)}'));
    return b.toString();
  }

  void _build() {
    final items = terms.entries.where((e) => e.key.length >= 2).toList()
      ..sort((a, b) => b.key.length.compareTo(a.key.length));
    _patterns = [
      for (final e in items)
        (
          RegExp('(?<![A-Za-z])${RegExp.escape(e.key)}(?:s|es)?(?![A-Za-z])', caseSensitive: false),
          e.key,
          e.value,
        ),
    ];
  }

  bool get isEmpty => terms.isEmpty;

  /// 这句话里出现的术语（最长优先，最多 limit 个）。
  /// 中文里出现的术语：中文 → 英文（中译英时提示模型用对术语）。
  Map<String, String> zhTermsIn(String text, {int limit = 8}) {
    final out = <String, String>{};
    for (final e in terms.entries) {
      if (out.length >= limit) break;
      final zh = e.value.trim();
      if (zh.length >= 2 && text.contains(zh)) out[zh] = e.key;
    }
    return out;
  }

  Map<String, String> termsIn(String text, {int limit = 8}) {
    final out = <String, String>{};
    var rest = text;
    for (final (re, en, zh) in _patterns) {
      if (out.length >= limit) break;
      if (re.hasMatch(rest)) {
        out[en] = zh;
        rest = rest.replaceAll(re, ' ');
      }
    }
    return out;
  }

  /// 原文里术语出现的位置（浮窗高亮用），不重叠，按位置排序。
  List<(int, int, String)> spans(String text) {
    final taken = List<bool>.filled(text.length, false);
    final out = <(int, int, String)>[];
    for (final (re, _, zh) in _patterns) {
      for (final m in re.allMatches(text)) {
        var free = true;
        for (var i = m.start; i < m.end; i++) {
          if (taken[i]) {
            free = false;
            break;
          }
        }
        if (!free) continue;
        for (var i = m.start; i < m.end; i++) {
          taken[i] = true;
        }
        out.add((m.start, m.end, zh));
      }
    }
    out.sort((a, b) => a.$1.compareTo(b.$1));
    return out;
  }

  /// 识别热词（sherpa-onnx 的 hotwords 文件、云端识别的提示）。
  List<String> hotwords({int limit = 200}) =>
      terms.keys.where((k) => RegExp(r'^[A-Za-z][A-Za-z \-]*$').hasMatch(k)).take(limit).toList();

  Map<String, dynamic> toJson() => terms;

  static Glossary fromJson(Object? v) => Glossary({for (final e in asMap(v).entries) e.key: asStr(e.value)});
}
