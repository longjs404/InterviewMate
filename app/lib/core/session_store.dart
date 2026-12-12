import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../audio/wav.dart';
import 'live_state.dart';
import 'util.dart';

String speakerZh(String speaker, {bool meeting = false}) =>
    speaker == Speaker.me ? '我' : (meeting ? '发言人' : '面试官');

/// 一次会话的记录文件夹（与原版文件名相同）：
///   interviewer.wav / me.wav / recording_stereo.wav  录音
///   transcript.md / .srt / .json                      原文与译文
///   events.jsonl                                      过程记录（识别、翻译、AI 回答、提示）
///   review.md                                         复盘或会议纪要
///   meta.json                                         模式、开始时间、时长
class SessionWriter {
  SessionWriter(this.root, {this.mock = false, this.meeting = false, this.phone = false, this.f2f = false, this.langs = '', DateTime? started})
    : started = started ?? DateTime.now() {
    final suffix = mock ? '_mock' : (f2f ? '_f2f' : (phone ? '_phone' : (meeting ? '_meeting' : '')));
    folder = p.join(root, '${stamp(this.started)}$suffix');
    Directory(folder).createSync(recursive: true);
    _events = File(p.join(folder, 'events.jsonl')).openSync(mode: FileMode.append);
    writeMeta();
  }

  final String root;
  final bool mock;
  final bool meeting;
  final bool phone;

  /// 面对面翻译（手机竖屏，双方轮流说）。
  final bool f2f;

  /// 语言，例如 en>zh（面对面翻译是 我的语言<>对方的语言）。
  final String langs;
  final DateTime started;
  late final String folder;
  RandomAccessFile? _events;
  final Map<String, WavWriter> recorders = {};
  double duration = 0;
  String title = '';

  /// 其他写进 meta.json 的内容（例如 ResearchNote 会议 id）。
  final Map<String, dynamic> extraMeta = {};

  String path(String name) => p.join(folder, name);

  WavWriter openRecorder(String channel) => recorders[channel] ??= WavWriter(path('$channel.wav'));

  Map<String, dynamic> get meta => {
    'started': started.toIso8601String(),
    'mock': mock,
    'meeting': meeting,
    'phone': phone,
    if (f2f) 'f2f': true,
    if (langs.isNotEmpty) 'langs': langs,
    'duration': duration,
    'title': title,
    ...extraMeta,
  };

  void writeMeta() => File(path('meta.json')).writeAsStringSync(const JsonEncoder.withIndent(' ').convert(meta));

  void logEvent(String kind, [Map<String, dynamic> data = const {}]) {
    final raf = _events;
    if (raf == null) return;
    final rec = {'type': kind, 'time': DateTime.now().toIso8601String().split('.').first, ...data};
    raf.writeStringSync('${jsonEncode(rec)}\n');
  }

  void logEntry(Entry e) => logEvent('utterance', e.toJson());

  /// 停止后写出：双声道录音、transcript.md / .srt / .json。
  void finalize(List<Entry> entries) {
    for (final r in recorders.values) {
      r.close();
    }
    try {
      if (recorders.containsKey(Speaker.other) && recorders.containsKey(Speaker.me)) {
        mergeStereo(path('${Speaker.other}.wav'), path('${Speaker.me}.wav'), path('recording_stereo.wav'));
      }
    } catch (_) {}
    final finals = entries.where((e) => e.isFinal && e.text.trim().isNotEmpty).toList();
    if (finals.isNotEmpty) duration = finals.last.t1;
    writeTranscript(folder, finals, started: started, mock: mock, meeting: meeting || phone, otherName: f2f || phone ? '对方' : null);
    writeMeta();
    _events?.closeSync();
    _events = null;
  }
}

void writeTranscript(String folder, List<Entry> finals, {required DateTime started, bool mock = false, bool meeting = false, String? otherName}) {
  String who(Entry e) => e.speaker == Speaker.other && otherName != null ? otherName : speakerZh(e.speaker, meeting: meeting);
  File(p.join(folder, 'transcript.json')).writeAsStringSync(
    const JsonEncoder.withIndent(' ').convert([for (final e in finals) e.toJson()]),
  );
  final md = StringBuffer('# 会话记录 ${dateTimeText(started)}${mock ? '（模拟面试）' : ''}\n\n');
  for (final e in finals) {
    md.write('**[${fmtTs(e.t0)}] ${who(e)}**：${e.text}\n\n');
    if (e.shownTrans.isNotEmpty) md.write('> ${e.shownTrans}\n\n');
  }
  File(p.join(folder, 'transcript.md')).writeAsStringSync(md.toString());
  final srt = StringBuffer();
  for (var i = 0; i < finals.length; i++) {
    final e = finals[i];
    final t1 = e.t1 > e.t0 + 0.5 ? e.t1 : e.t0 + 0.5;
    srt.write('${i + 1}\n${srtTs(e.t0)} --> ${srtTs(t1)}\n[${who(e)}] ${e.text}\n');
    if (e.shownTrans.isNotEmpty) srt.write('${e.shownTrans}\n');
    srt.write('\n');
  }
  File(p.join(folder, 'transcript.srt')).writeAsStringSync(srt.toString());
}

String dateTimeText(DateTime t) =>
    '${t.year}-${twoDigits(t.month)}-${twoDigits(t.day)} ${twoDigits(t.hour)}:${twoDigits(t.minute)}';

/// 给大模型的对话文本（复盘、纪要、短板分析）。
String transcriptText(List<Entry> entries, {String otherLabel = 'INTERVIEWER', String meLabel = 'CANDIDATE', int maxChars = 40000}) {
  final lines = [
    for (final e in entries)
      if (e.isFinal && e.text.trim().isNotEmpty)
        '[${fmtTs(e.t0)}] ${e.speaker == Speaker.me ? meLabel : otherLabel}: ${e.text}',
  ];
  final text = lines.join('\n');
  return text.length > maxChars ? text.substring(text.length - maxChars) : text;
}

/// 记录列表里的一项。
class SessionInfo {
  SessionInfo(this.folder, this.started, this.meta);

  final String folder;
  final DateTime started;
  final Map<String, dynamic> meta;

  String get name => p.basename(folder);
  bool get mock => asBool(meta['mock']) || name.endsWith('_mock');
  bool get meeting => asBool(meta['meeting']) || name.endsWith('_meeting');
  bool get phone => asBool(meta['phone']) || name.endsWith('_phone') || f2f;
  bool get f2f => asBool(meta['f2f']) || name.endsWith('_f2f');
  double get duration => asDouble(meta['duration']);
  String get title => asStr(meta['title']);

  String get kindText => mock ? '模拟面试' : (f2f ? '面对面翻译' : (phone ? '手机同传' : (meeting ? '会议' : '面试')));

  File file(String n) => File(p.join(folder, n));

  bool get hasReview => file('review.md').existsSync();

  /// 语言，例如 en>zh。
  String get langs => asStr(meta['langs']);

  /// 改 meta.json 里的几项（改名、记下发到了哪个软件）。
  void updateMeta(Map<String, dynamic> patch) {
    meta.addAll(patch);
    try {
      final f = file('meta.json');
      final cur = f.existsSync() ? asMap(jsonDecode(f.readAsStringSync())) : <String, dynamic>{};
      cur.addAll(patch);
      f.writeAsStringSync(const JsonEncoder.withIndent(' ').convert(cur));
    } catch (_) {}
  }

  bool get hasRecording =>
      file('recording_stereo.wav').existsSync() || file('${Speaker.other}.wav').existsSync() || file('${Speaker.me}.wav').existsSync();

  List<Entry> entries() {
    try {
      return [for (final e in asList(jsonDecode(file('transcript.json').readAsStringSync()))) Entry.fromJson(asMap(e))];
    } catch (_) {
      return [];
    }
  }

  String review() {
    try {
      return file('review.md').readAsStringSync();
    } catch (_) {
      return '';
    }
  }

  /// 会话过程中出现的 AI 回答和提示。
  List<Map<String, dynamic>> events({Set<String>? types}) {
    try {
      return [
        for (final line in file('events.jsonl').readAsLinesSync())
          if (line.trim().isNotEmpty) asMap(jsonDecode(line)),
      ].where((m) => types == null || types.contains(asStr(m['type']))).toList();
    } catch (_) {
      return [];
    }
  }
}

class SessionStore {
  SessionStore(this.root);

  final String root;

  static final _nameRe = RegExp(r'^(\d{8})_(\d{6})');

  List<SessionInfo> list() {
    final d = Directory(root);
    if (!d.existsSync()) return [];
    final out = <SessionInfo>[];
    for (final f in d.listSync().whereType<Directory>()) {
      final m = _nameRe.firstMatch(p.basename(f.path));
      if (m == null) continue;
      final a = m.group(1)!, b = m.group(2)!;
      final started = DateTime(
        int.parse(a.substring(0, 4)),
        int.parse(a.substring(4, 6)),
        int.parse(a.substring(6, 8)),
        int.parse(b.substring(0, 2)),
        int.parse(b.substring(2, 4)),
        int.parse(b.substring(4, 6)),
      );
      Map<String, dynamic> meta = {};
      try {
        meta = asMap(jsonDecode(File(p.join(f.path, 'meta.json')).readAsStringSync()));
      } catch (_) {}
      out.add(SessionInfo(f.path, started, meta));
    }
    out.sort((x, y) => y.started.compareTo(x.started));
    return out;
  }

  void delete(SessionInfo s) {
    final d = Directory(s.folder);
    if (d.existsSync() && p.isWithin(root, d.path)) d.deleteSync(recursive: true);
  }
}
