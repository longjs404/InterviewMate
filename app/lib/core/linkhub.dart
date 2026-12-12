import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'util.dart';

/// LinkHub 联动协议 v1（见 docs/LINKAGE.md）：同一台电脑上的 InterviewMate、LitDesk、ResearchNote、
/// HydroSpeak、ReviewMe 通过一个本机文件夹交换数据。这里是读写这个文件夹的底层部分，不依赖界面。

const linkAppId = 'interviewmate';

const linkAppNames = {
  'litdesk': 'LitDesk',
  'researchnote': 'ResearchNote',
  'hydrospeak': 'HydroSpeak',
  'reviewme': 'ReviewMe',
  'interviewmate': 'InterviewMate',
};

/// 收件箱接受的条目：vocab（带中文的术语进术语表）、note 和 comparison（资料进知识库，AI 回答和表达助手参考）。
const interviewMateAccepts = ['vocab', 'note', 'comparison'];

/// 默认联动目录：%USERPROFILE%\Documents\LinkHub（和其他几个软件一致）。
String defaultLinkHubDir() {
  final env = Platform.environment;
  final home = env['USERPROFILE'] ?? env['HOME'] ?? Directory.systemTemp.path;
  return p.join(home, 'Documents', 'LinkHub');
}

/// 带时区的本地时间：2026-12-11T12:06:00+08:00。
String isoLocal(DateTime t) {
  final d = t.toLocal();
  final off = d.timeZoneOffset;
  final m = off.inMinutes.abs();
  return '${dayText(d)}T${twoDigits(d.hour)}:${twoDigits(d.minute)}:${twoDigits(d.second)}'
      '${off.isNegative ? '-' : '+'}${twoDigits(m ~/ 60)}:${twoDigits(m % 60)}';
}

/// 本地日期 YYYY-MM-DD。
String dayText(DateTime t) => '${t.year}-${twoDigits(t.month)}-${twoDigits(t.day)}';

/// 会话记录的链接（ResearchNote 等点回来打开这次记录）。
String sessionLink(String id) => 'interviewmate://session?id=${Uri.encodeQueryComponent(id)}';

/// 收件箱里的一条。
class LinkItem {
  LinkItem(this.file, this.data);

  final File file;
  final Map<String, dynamic> data;

  String get kind => asStr(data['kind']);
  String get from => asStr(data['from']);
  String get id => asStr(data['id']);
  String get title => asStr(data['title']);
  String get text => asStr(data['text']);
  String get link => asStr(data['link']);
  Map<String, dynamic> get extra => asMap(data['extra']);
  String get fromName => linkAppNames[from] ?? from;
}

class LinkHub {
  LinkHub(this.root);

  final String root;

  String path(String rel) => p.joinAll([root, ...rel.split('/')]);

  bool get exists => Directory(root).existsSync();

  /// 先写 .tmp 再改名覆盖。
  void writeJson(String rel, Object data) {
    final f = File(path(rel));
    f.parent.createSync(recursive: true);
    final tmp = File('${f.path}.tmp');
    tmp.writeAsStringSync(const JsonEncoder.withIndent(' ').convert(data), flush: true);
    try {
      tmp.renameSync(f.path);
    } on FileSystemException {
      if (f.existsSync()) f.deleteSync();
      tmp.renameSync(f.path);
    }
  }

  Map<String, dynamic>? readJson(String rel) {
    try {
      final f = File(path(rel));
      if (!f.existsSync()) return null;
      final v = jsonDecode(f.readAsStringSync());
      return v is Map ? asMap(v) : null;
    } catch (_) {
      return null;
    }
  }

  /// 启动时登记自己。
  void register(String appVersion) => writeJson('apps/$linkAppId.json', {
    'format': 'linkhub-app',
    'version': 1,
    'app': linkAppId,
    'name': 'InterviewMate',
    'app_version': appVersion,
    'scheme': 'interviewmate',
    'updated': isoLocal(DateTime.now()),
    'accepts': interviewMateAccepts,
  });

  /// 登记过的其他软件：编号 → 登记内容。
  Map<String, Map<String, dynamic>> apps() {
    final out = <String, Map<String, dynamic>>{};
    final d = Directory(path('apps'));
    if (!d.existsSync()) return out;
    for (final f in d.listSync().whereType<File>()) {
      if (!f.path.endsWith('.json')) continue;
      final m = readJson('apps/${p.basename(f.path)}');
      if (m == null || m['format'] != 'linkhub-app' || asInt(m['version']) != 1) continue;
      final id = asStr(m['app']);
      if (id.isNotEmpty && id != linkAppId) out[id] = m;
    }
    return out;
  }

  bool accepts(String app, String kind) => asList(apps()[app]?['accepts']).map((x) => '$x').contains(kind);

  /// 发一条到别的软件的收件箱，返回条目 id。
  String send({
    required String to,
    required String kind,
    String title = '',
    String text = '',
    List<Map<String, dynamic>> refs = const [],
    String link = '',
    Map<String, dynamic> extra = const {},
  }) {
    final now = DateTime.now();
    final id = randomHex(12);
    final name = '${stamp(now).replaceAll('_', '-')}-$linkAppId-${randomHex(6)}.json';
    writeJson('inbox/$to/$name', {
      'format': 'linkhub-item',
      'version': 1,
      'id': id,
      'from': linkAppId,
      'to': to,
      'created': isoLocal(now),
      'kind': kind,
      'title': title,
      'text': text,
      'refs': refs,
      'link': link,
      'extra': extra,
    });
    return id;
  }

  /// 记一条活动到当月文件（按 id 合并，同一条再写不会重复）。
  void addActivity(Map<String, dynamic> act, DateTime when) {
    final month = '${when.year}-${twoDigits(when.month)}';
    final rel = 'activity/$linkAppId/$month.json';
    final cur = readJson(rel);
    final days = <String, dynamic>{};
    if (cur != null && cur['format'] == 'linkhub-activity') days.addAll(asMap(cur['days']));
    final id = asStr(act['id']);
    for (final k in [...days.keys]) {
      final l = [for (final x in asList(days[k])) asMap(x)]..removeWhere((x) => asStr(x['id']) == id);
      days[k] = l;
    }
    final day = dayText(when);
    days[day] = [...asList(days[day]), act];
    days.removeWhere((_, v) => asList(v).isEmpty);
    writeJson(rel, {
      'format': 'linkhub-activity',
      'version': 1,
      'app': linkAppId,
      'month': month,
      'updated': isoLocal(DateTime.now()),
      'days': days,
    });
  }

  /// 自己收件箱里还没处理的条目（格式不对的直接移到 failed/）。
  List<LinkItem> inbox() {
    final d = Directory(path('inbox/$linkAppId'));
    if (!d.existsSync()) return [];
    final files = d.listSync().whereType<File>().where((f) => f.path.endsWith('.json')).toList()
      ..sort((a, b) => a.path.compareTo(b.path));
    final out = <LinkItem>[];
    for (final f in files) {
      Map<String, dynamic>? m;
      try {
        final v = jsonDecode(f.readAsStringSync());
        if (v is Map) m = asMap(v);
      } catch (_) {}
      if (m == null || m['format'] != 'linkhub-item') {
        finish(f, error: '不是 LinkHub 条目（format 不是 linkhub-item）');
        continue;
      }
      if (asInt(m['version']) != 1) {
        finish(f, error: '不认识的版本 ${m['version']}');
        continue;
      }
      out.add(LinkItem(f, m));
    }
    return out;
  }

  /// 处理完的移到 done/，失败的移到 failed/ 并写 .error.txt。
  void finish(File f, {String? error}) {
    final dest = Directory(p.join(f.parent.path, error == null ? 'done' : 'failed'))..createSync(recursive: true);
    final target = p.join(dest.path, p.basename(f.path));
    try {
      if (File(target).existsSync()) File(target).deleteSync();
      f.renameSync(target);
      if (error != null) File(p.setExtension(target, '.error.txt')).writeAsStringSync(error);
    } catch (_) {
      try {
        f.deleteSync();
      } catch (_) {}
    }
  }

  /// done/ 里超过 30 天的删掉。
  void cleanDone() {
    final d = Directory(path('inbox/$linkAppId/done'));
    if (!d.existsSync()) return;
    final cutoff = DateTime.now().subtract(const Duration(days: 30));
    for (final f in d.listSync().whereType<File>()) {
      try {
        if (f.statSync().modified.isBefore(cutoff)) f.deleteSync();
      } catch (_) {}
    }
  }
}

/// 生词表条目里带中文的术语、短语（vocab 的 items）：英文 → 中文。
Map<String, String> vocabTerms(Map<String, dynamic> extra) {
  final out = <String, String>{};
  for (final x in asList(extra['items'])) {
    final m = asMap(x);
    final kind = asStr(m['kind'], 'term');
    if (kind == 'word') continue; // 普通单词不进术语表
    final en = asStr(m['text'], asStr(m['key'])).trim();
    final zh = asStr(m['zh']).trim();
    if (en.isEmpty || zh.isEmpty || en.length > 80) continue;
    out[en] = zh.split(RegExp(r'[；;]')).first.trim();
  }
  return out;
}

/// 表达助手的结果里取第一句英文和它下面的中文说明（收藏到 HydroSpeak 用）。
(String, String) firstExpression(String text) {
  final lines = text.split('\n').map((l) => l.trimRight()).toList();
  for (var i = 0; i < lines.length; i++) {
    final m = RegExp(r'^\s*1[.、)）]\s*(.+)$').firstMatch(lines[i]);
    if (m == null) continue;
    final en = m.group(1)!.trim();
    var zh = '';
    if (i + 1 < lines.length && !RegExp(r'^\s*\d[.、)）]').hasMatch(lines[i + 1]) && hasCjk(lines[i + 1])) zh = lines[i + 1].trim();
    return (en, zh);
  }
  final first = lines.firstWhere((l) => l.trim().isNotEmpty && !l.trim().startsWith('【'), orElse: () => '').trim();
  return (first, '');
}
