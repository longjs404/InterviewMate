import 'dart:async';

import 'package:flutter/foundation.dart';

import 'util.dart';

/// 说话人：对方（面试官 / 会议发言人 / 手机同传时麦克风里的人）和我。
class Speaker {
  static const other = 'interviewer';
  static const me = 'me';
}

/// 一句话：原文、实时译文（灰色）、整句译文（黄色）。
class Entry {
  Entry({
    required this.id,
    required this.speaker,
    required this.t0,
    required this.t1,
    this.text = '',
    this.trans = '',
    this.transLive = '',
    this.isFinal = false,
    this.transDone = false,
    this.source = 'asr',
  });

  final int id;

  /// 面对面翻译时按说的语言改成我或对方，其他时候不变。
  String speaker;
  double t0;
  double t1;

  /// 识别出的原文。
  String text;

  /// 整句译文（大模型或本地模型的正式结果）。
  String trans;

  /// 本地模型的即时译文（灰色，随识别逐词更新）。
  String transLive;
  bool isFinal;
  bool transDone;

  /// asr 识别 | mock 模拟面试的提问 | typed 手动输入
  String source;

  bool get isOther => speaker == Speaker.other;

  String get shownTrans => trans.isNotEmpty ? trans : transLive;

  Map<String, dynamic> toJson() => {
    'id': id,
    'speaker': speaker,
    't0': double.parse(t0.toStringAsFixed(2)),
    't1': double.parse(t1.toStringAsFixed(2)),
    'text': text,
    'trans': trans,
    'trans_live': transLive,
    'final': isFinal,
    'trans_done': transDone,
    'source': source,
  };

  factory Entry.fromJson(Map<String, dynamic> m) => Entry(
    id: asInt(m['id']),
    speaker: asStr(m['speaker'], Speaker.other),
    t0: asDouble(m['t0']),
    t1: asDouble(m['t1']),
    text: asStr(m['text'] ?? m['en']),
    trans: asStr(m['trans'] ?? m['zh']),
    transLive: asStr(m['trans_live'] ?? m['zh_live']),
    isFinal: asBool(m['final']),
    transDone: asBool(m['trans_done'] ?? m['zh_done']),
    source: asStr(m['source'], 'asr'),
  );

  void updateFrom(Entry o) {
    speaker = o.speaker;
    t0 = o.t0;
    t1 = o.t1;
    text = o.text;
    trans = o.trans;
    transLive = o.transLive;
    isFinal = o.isFinal;
    transDone = o.transDone;
    source = o.source;
  }
}

/// 实时状态的变化（局域网转发给手机用）。
class LiveEvent {
  const LiveEvent(this.type, [this.entry, this.id = 0]);

  /// entry 新增或修改 | remove 删除 | clear 清空 | answer | hint | meta
  final String type;
  final Entry? entry;
  final int id;
}

/// 界面显示用的实时状态：对话、AI 回答、表达助手、语速。
/// 电脑端由 Controller 更新；手机连电脑时由局域网消息更新；手机同传时由手机上的 Controller 更新。
class LiveState extends ChangeNotifier {
  final List<Entry> entries = [];
  String answerText = '';
  String answerStatus = '';
  String hintText = '';
  String hintTitle = '';
  String info = '';
  int? paceWpm;
  bool running = false;
  bool starting = false;
  String mode = 'interview';
  String sourceLang = 'en';
  String targetLang = 'zh';
  Set<int> selectedIds = {};

  /// 电脑端界面已一键隐藏（手机据此显示“恢复电脑界面”）。
  bool pcHidden = false;

  /// 状态栏一行字（启动、出错等）。
  String status = '';

  /// 每次有变化时加一，界面据此判断是否需要重画。
  int revision = 0;

  final _events = StreamController<LiveEvent>.broadcast(sync: true);

  Stream<LiveEvent> get events => _events.stream;

  void changed() {
    revision++;
    notifyListeners();
  }

  void _emit(LiveEvent e) {
    if (_events.hasListener) _events.add(e);
  }

  /// 条目内容变了（Controller 直接改 Entry 字段后调用）。
  void touch(Entry e) {
    _emit(LiveEvent('entry', e));
    changed();
  }

  void putEntry(Entry e) {
    upsert(e);
    touch(e);
  }

  void removeEntry(int id) {
    remove(id);
    _emit(LiveEvent('remove', null, id));
    changed();
  }

  void clearAll() {
    clear();
    _emit(const LiveEvent('clear'));
    changed();
  }

  void setAnswer(String text, String status) {
    answerText = text;
    answerStatus = status;
    _emit(const LiveEvent('answer'));
    changed();
  }

  void setHint(String text, String title) {
    hintText = text;
    hintTitle = title;
    _emit(const LiveEvent('hint'));
    changed();
  }

  /// running、info、语速、回溯选中等。
  void metaChanged() {
    _emit(const LiveEvent('meta'));
    changed();
  }

  Map<String, dynamic> meta() => {
    'info': info,
    'pace': paceWpm,
    'running': running,
    'mode': mode,
    'source_lang': sourceLang,
    'target_lang': targetLang,
    'selected': selectedIds.toList(),
    'status': status,
    'pc_hidden': pcHidden,
  };

  void applyMeta(Map<String, dynamic> m) {
    info = asStr(m['info']);
    paceWpm = m['pace'] == null ? null : asInt(m['pace']);
    running = asBool(m['running']);
    mode = asStr(m['mode'], 'interview');
    sourceLang = asStr(m['source_lang'], 'en');
    targetLang = asStr(m['target_lang'], 'zh');
    selectedIds = {for (final v in asList(m['selected'])) asInt(v)};
    status = asStr(m['status']);
    pcHidden = asBool(m['pc_hidden']);
  }

  @override
  void dispose() {
    _events.close();
    super.dispose();
  }
  Entry? find(int id) {
    for (var i = entries.length - 1; i >= 0; i--) {
      if (entries[i].id == id) return entries[i];
    }
    return null;
  }

  void upsert(Entry e) {
    final cur = find(e.id);
    if (cur == null) {
      entries.add(e);
      entries.sort((a, b) => a.id.compareTo(b.id));
    } else {
      cur.updateFrom(e);
    }
  }

  void remove(int id) => entries.removeWhere((e) => e.id == id);

  void clear() {
    entries.clear();
    answerText = '';
    answerStatus = '';
    hintText = '';
    hintTitle = '';
    paceWpm = null;
    selectedIds = {};
  }

  Map<String, dynamic> snapshot({int maxEntries = 300}) => {
    'entries': [for (final e in entries.skip(entries.length > maxEntries ? entries.length - maxEntries : 0)) e.toJson()],
    'answer': {'text': answerText, 'status': answerStatus},
    'hint': {'text': hintText, 'title': hintTitle},
    ...meta(),
  };

  void applySnapshot(Map<String, dynamic> m) {
    entries
      ..clear()
      ..addAll([for (final e in asList(m['entries'])) Entry.fromJson(asMap(e))]);
    final a = asMap(m['answer']), h = asMap(m['hint']);
    answerText = asStr(a['text']);
    answerStatus = asStr(a['status']);
    hintText = asStr(h['text']);
    hintTitle = asStr(h['title']);
    applyMeta(m);
  }
}
