import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'util.dart';

typedef PdfTextReader = Future<String> Function(String path);

/// 个人知识库：knowledge 文件夹里的 md / txt / pdf，AI 回答、卡壳提示、模拟面试都会参考。
class KnowledgeBase {
  KnowledgeBase(this.folder, {this.pdfReader});

  final String folder;

  /// 读 PDF 文字（界面层注入 pdfrx；测试时可以不给）。
  final PdfTextReader? pdfReader;

  String _cacheKey = '';
  String _text = '';

  static const exts = ['.md', '.txt', '.pdf'];

  /// 别的软件（LinkHub）发来的资料放在这个子文件夹，排在自己的资料后面。
  static const linkHubSub = 'LinkHub';

  List<File> files() {
    List<File> list(String dir) {
      final d = Directory(dir);
      if (!d.existsSync()) return [];
      return d
          .listSync()
          .whereType<File>()
          .where((f) {
            final name = p.basename(f.path);
            final low = name.toLowerCase();
            return exts.any(low.endsWith) && !name.startsWith('~') && !name.startsWith('.') && low != 'readme.txt';
          })
          .toList()
        ..sort((a, b) => a.path.compareTo(b.path));
    }

    return [...list(folder), ...list(p.join(folder, linkHubSub))];
  }

  Future<String> text({int maxChars = 20000}) async {
    final fs = files();
    final key = [for (final f in fs) '${f.path}:${f.statSync().modified.millisecondsSinceEpoch}', '$maxChars'].join('|');
    if (key == _cacheKey) return _text;
    final parts = <String>[];
    for (final f in fs) {
      try {
        final t = (await _read(f.path)).trim();
        if (t.isNotEmpty) parts.add('### ${p.basename(f.path)}\n$t');
      } catch (_) {}
    }
    var text = parts.join('\n\n');
    if (text.length > maxChars) text = '${text.substring(0, maxChars)}\n…(truncated)';
    _cacheKey = key;
    _text = text;
    return text;
  }

  Future<String> _read(String path) async {
    if (path.toLowerCase().endsWith('.pdf')) {
      return pdfReader == null ? '' : await pdfReader!(path);
    }
    final bytes = await File(path).readAsBytes();
    try {
      return utf8.decode(bytes);
    } on FormatException {
      // GBK 等编码：尽量读出能读的部分
      return utf8.decode(bytes, allowMalformed: true);
    }
  }

  static const readme = '''把你的资料放在这个文件夹，AI 回答、卡壳提示和模拟面试都会参考它们（支持 md、txt、pdf；Word 请另存为 PDF 或 TXT）：

  简历.md / CV.pdf            个人经历、教育背景、论文列表
  研究概述.md                 每个研究方向用几句话写清：问题、方法、主要结论、意义
  论文摘要.md                 每篇论文的标题和摘要
  目标课题组.md               对方课题组的研究方向、代表论文、你想合作的点
  常见问题准备.md             自我介绍、为什么选这个组、未来计划等的英文答案草稿
  会议资料.md                 会议议程、报告摘要、要讨论的问题（会议模式）

建议写成英文或中英混合，越具体，AI 给的要点越贴合你本人。
文件总字数上限可在 设置 → 面试/会议信息 中调整（默认 2 万字符，超出部分会被截断）。
''';
}

/// 短板记录（profile/weaknesses.json，与原版格式相同）。复盘后由大模型更新，面试开始时提醒。
class WeaknessStore {
  WeaknessStore(this.path) {
    load();
  }

  final String path;
  List<Map<String, dynamic>> items = [];

  void load() {
    try {
      final f = File(path);
      if (!f.existsSync()) {
        items = [];
        return;
      }
      items = [for (final w in asList(asMap(jsonDecode(f.readAsStringSync()))['items'])) asMap(w)];
    } catch (_) {
      items = [];
    }
  }

  void save() {
    if (path.isEmpty) return;
    final f = File(path);
    f.parent.createSync(recursive: true);
    f.writeAsStringSync(const JsonEncoder.withIndent('  ').convert({'items': items}));
  }

  List<Map<String, dynamic>> top([int n = 6]) {
    final s = [...items]
      ..sort((a, b) {
        final c = asInt(b['count'], 1).compareTo(asInt(a['count'], 1));
        return c != 0 ? c : asDouble(b['last_seen']).compareTo(asDouble(a['last_seen']));
      });
    return s.take(n).toList();
  }

  void merge(List<dynamic> newItems) {
    final byKey = <String, Map<String, dynamic>>{
      for (final w in items)
        if (asStr(w['key']).isNotEmpty) asStr(w['key']): w,
    };
    final now = DateTime.now().millisecondsSinceEpoch / 1000;
    for (final raw in newItems) {
      final w = asMap(raw);
      final k = asStr(w['key']).trim();
      if (k.isEmpty) continue;
      final cur = byKey[k];
      if (cur != null) {
        cur['tip'] = asStr(w['tip'], asStr(cur['tip']));
        cur['detail'] = asStr(w['detail'], asStr(cur['detail']));
        cur['count'] = asInt(cur['count'], 1) + 1;
        cur['last_seen'] = now;
      } else {
        byKey[k] = {'key': k, 'tip': asStr(w['tip']), 'detail': asStr(w['detail']), 'count': 1, 'last_seen': now};
      }
    }
    items = byKey.values.toList();
    save();
  }

  void remove(String key) {
    items.removeWhere((w) => asStr(w['key']) == key);
    save();
  }

  void clear() {
    items = [];
    save();
  }
}
