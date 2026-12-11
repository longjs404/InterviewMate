import 'dart:convert';
import 'dart:math';

/// 宽松的 JSON 取值工具：类型不对时给默认值，不抛异常。
Map<String, dynamic> asMap(Object? v) {
  if (v is Map<String, dynamic>) return v;
  if (v is Map) return {for (final e in v.entries) '${e.key}': e.value};
  return <String, dynamic>{};
}

List<dynamic> asList(Object? v) => v is List ? v : const [];

String asStr(Object? v, [String def = '']) => v == null ? def : (v is String ? v : '$v');

int asInt(Object? v, [int def = 0]) {
  if (v is int) return v;
  if (v is num) return v.round();
  if (v is String) return int.tryParse(v.trim()) ?? double.tryParse(v.trim())?.round() ?? def;
  return def;
}

double asDouble(Object? v, [double def = 0]) {
  if (v is num) return v.toDouble();
  if (v is String) return double.tryParse(v.trim()) ?? def;
  return def;
}

bool asBool(Object? v, [bool def = false]) {
  if (v is bool) return v;
  if (v is num) return v != 0;
  if (v is String) {
    final s = v.trim().toLowerCase();
    if (s == 'true' || s == '1' || s == 'yes') return true;
    if (s == 'false' || s == '0' || s == 'no') return false;
  }
  return def;
}

/// 深拷贝 JSON 结构（Map / List / 基本类型）。
Object? deepCopy(Object? v) {
  if (v is Map) return {for (final e in v.entries) '${e.key}': deepCopy(e.value)};
  if (v is List) return [for (final x in v) deepCopy(x)];
  return v;
}

/// override 覆盖 base，嵌套 Map 逐层合并。
Map<String, dynamic> deepMerge(Map<String, dynamic> base, Map<String, dynamic> override) {
  final out = asMap(deepCopy(base));
  for (final e in override.entries) {
    final cur = out[e.key];
    if (e.value is Map && cur is Map) {
      out[e.key] = deepMerge(asMap(cur), asMap(e.value));
    } else {
      out[e.key] = deepCopy(e.value);
    }
  }
  return out;
}

final _wordRe = RegExp(r"[A-Za-z']+");

/// 英文单词（小写）。
List<String> words(String text) => [for (final m in _wordRe.allMatches(text.toLowerCase())) m.group(0)!];

int wordCount(String text) => _wordRe.allMatches(text).length;

final _cjkRe = RegExp(r'[㐀-鿿豈-﫿]');

bool hasCjk(String s) => _cjkRe.hasMatch(s);

/// 汉字个数。
int cjkCount(String s) => _cjkRe.allMatches(s).length;

/// 句子的“长度”：英文按词数，中文按汉字数的一半（用于判断够不够长、要不要翻译）。
int utteranceSize(String s) => wordCount(s) + (cjkCount(s) / 2).ceil();

const _punct = {',': '，', '?': '？', '!': '！', ':': '：', ';': '；'};
const _cjkClass = r'[㐀-鿿豈-﫿]';

/// 中文语境下的半角标点改为全角，去掉汉字之间多余的空格。
String fixPunct(String text) {
  var t = text.trim();
  _punct.forEach((a, b) {
    final ea = RegExp.escape(a);
    t = t.replaceAllMapped(RegExp('(?<=$_cjkClass)\\s*$ea\\s*'), (_) => b);
    t = t.replaceAllMapped(RegExp('\\s*$ea\\s*(?=$_cjkClass)'), (_) => b);
  });
  t = t.replaceAll(RegExp('(?<=$_cjkClass)\\s+(?=$_cjkClass)'), '');
  t = t.replaceAll(RegExp(r'\s*⁇\s*'), '');
  return t;
}

/// 00:12 或 01:02:03
String fmtTs(double t) {
  final s = max(0, t.floor());
  final h = s ~/ 3600, m = s % 3600 ~/ 60, sec = s % 60;
  String two(int v) => v.toString().padLeft(2, '0');
  return h > 0 ? '${two(h)}:${two(m)}:${two(sec)}' : '${two(m)}:${two(sec)}';
}

/// SRT 时间戳 00:00:01,250
String srtTs(double t) {
  final ms = (max(t, 0) * 1000).round();
  String p(int v, int n) => v.toString().padLeft(n, '0');
  return '${p(ms ~/ 3600000, 2)}:${p(ms % 3600000 ~/ 60000, 2)}:${p(ms % 60000 ~/ 1000, 2)},${p(ms % 1000, 3)}';
}

String firstLine(String s, {int max = 60}) {
  final line = s.trim().split('\n').first.trim();
  return line.length > max ? '${line.substring(0, max)}…' : line;
}

/// 从模型输出里取出 JSON 对象（容忍 ```json 代码块和前后多余文字）。失败返回 null。
Map<String, dynamic>? extractJsonObject(String text) {
  var t = text.trim();
  final fence = RegExp(r'```(?:json)?\s*(\{[\s\S]*\})\s*```').firstMatch(t);
  if (fence != null) t = fence.group(1)!;
  final start = t.indexOf('{'), end = t.lastIndexOf('}');
  if (start < 0 || end <= start) return null;
  try {
    final v = jsonDecode(t.substring(start, end + 1));
    return v is Map ? asMap(v) : null;
  } catch (_) {
    return null;
  }
}

/// 32 位十六进制随机 ID（阿里云实时识别的 task_id 要求这种格式）。
String randomHex(int n) {
  final r = Random.secure();
  const hex = '0123456789abcdef';
  return List.generate(n, (_) => hex[r.nextInt(16)]).join();
}

/// 6 位数字令牌。
String randomDigits(int n) {
  final r = Random.secure();
  return List.generate(n, (_) => r.nextInt(10)).join();
}

String twoDigits(int v) => v.toString().padLeft(2, '0');

String stamp(DateTime t) =>
    '${t.year}${twoDigits(t.month)}${twoDigits(t.day)}_${twoDigits(t.hour)}${twoDigits(t.minute)}${twoDigits(t.second)}';

String clockText(DateTime t) => '${twoDigits(t.hour)}:${twoDigits(t.minute)}:${twoDigits(t.second)}';

/// 异常的说明文字：去掉 Dart 自动加的 “Exception: ” 前缀（可能套了好几层）。
String errText(Object e) {
  var s = '$e';
  while (true) {
    final t = s.replaceFirst(RegExp(r'^(Exception|_Exception|HttpException|FileSystemException|StateError|Bad state):\s*'), '');
    if (t == s) return s.trim();
    s = t;
  }
}
