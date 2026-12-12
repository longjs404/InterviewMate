import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../core/controller.dart';
import '../core/glossary.dart';
import '../core/knowledge.dart';
import '../core/linkhub.dart';
import '../core/live_state.dart';
import '../core/paths.dart';
import '../core/session_store.dart';
import '../core/settings.dart';
import '../core/util.dart';

/// 和 LitDesk、ResearchNote、HydroSpeak、ReviewMe 联动（电脑上，LinkHub 联动目录）：
/// - 收：LitDesk 的生词表（带中文的术语进术语表）、别的软件发来的资料（进知识库）
/// - 发：会议逐句记录 → ResearchNote；好的表达 → HydroSpeak 句子本；复盘 → ReviewMe
/// - 活动：每次会话写进 activity/interviewmate，ReviewMe 复盘时汇总
class LinkHubService extends ChangeNotifier {
  LinkHubService({required this.settings, required this.paths, required this.ctl, required this.appVersion, this.desktop = true});

  final Settings settings;
  final AppPaths paths;
  final Controller ctl;
  final String appVersion;
  final bool desktop;

  LinkHub? hub;
  Timer? _timer;
  bool _polling = false;

  /// 最近一条联动消息（设置页显示）。
  String message = '';

  bool get enabled => desktop && settings.flag('linkhub.enabled', true);

  String get dir {
    final d = settings.str('linkhub.dir').trim();
    return d.isEmpty ? defaultLinkHubDir() : d;
  }

  bool get running => hub != null;

  /// 开始联动：登记自己，每 60 秒看一次收件箱。设置改了再调一次。
  void start() {
    stop();
    if (!enabled) return;
    final h = LinkHub(dir);
    try {
      Directory(h.root).createSync(recursive: true);
      h.register(appVersion);
      h.cleanDone();
    } catch (e) {
      _say('联动目录不能写（$dir）：${errText(e)}');
      return;
    }
    hub = h;
    unawaited(poll());
    _timer = Timer.periodic(const Duration(seconds: 60), (_) => poll());
    notifyListeners();
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
    hub = null;
  }

  @override
  void dispose() {
    stop();
    super.dispose();
  }

  void _say(String msg) {
    message = '[${clockText(DateTime.now())}] $msg';
    ctl.status(msg);
    notifyListeners();
  }

  /// 登记过的其他软件。
  Map<String, Map<String, dynamic>> apps() {
    try {
      return hub?.apps() ?? const {};
    } catch (_) {
      return const {};
    }
  }

  bool canSend(String to, String kind) {
    try {
      return hub?.accepts(to, kind) ?? false;
    } catch (_) {
      return false;
    }
  }

  LinkHub _need(String to, String kind) {
    final h = hub;
    if (h == null) throw Exception('联动没有打开（设置 → 联动）');
    if (!h.accepts(to, kind)) {
      throw Exception('${linkAppNames[to] ?? to} 还没在联动目录登记，或者不接收这种内容。请先打开一次 ${linkAppNames[to] ?? to}，并确认它的联动目录是 $dir');
    }
    return h;
  }

  // ---------------------------------------------------------------- 收
  /// 处理收件箱，返回处理成功的条数。
  Future<int> poll() async {
    final h = hub;
    if (h == null || _polling) return 0;
    _polling = true;
    var n = 0;
    var glossaryChanged = false;
    try {
      for (final it in h.inbox()) {
        try {
          switch (it.kind) {
            case 'vocab':
              final added = await importVocab(it);
              if (added > 0) glossaryChanged = true;
              _say('从 ${it.fromName} 收到“${it.title}”：$added 个新术语加入术语表');
            case 'note':
            case 'comparison':
              final f = importNote(it);
              _say('从 ${it.fromName} 收到资料“${it.title.isEmpty ? p.basename(f) : it.title}”，已放进知识库，AI 回答和表达助手会参考');
            default:
              h.finish(it.file, error: 'InterviewMate 不接收 ${it.kind}');
              continue;
          }
          h.finish(it.file);
          n++;
        } catch (e) {
          h.finish(it.file, error: errText(e));
        }
      }
    } catch (_) {
      // 联动目录暂时读不了（网络盘断开等），下次再试
    } finally {
      _polling = false;
    }
    if (glossaryChanged) await ctl.reloadGlossary();
    return n;
  }

  /// 生词表里带中文的术语、短语加进术语表（已有的不改），返回新加的个数。
  Future<int> importVocab(LinkItem it) async {
    final terms = vocabTerms(it.extra);
    if (terms.isEmpty) return 0;
    final g = await Glossary.load(paths.glossary);
    final have = {for (final k in g.terms.keys) k.toLowerCase()};
    final merged = Map<String, String>.of(g.terms);
    var added = 0;
    terms.forEach((en, zh) {
      if (have.contains(en.toLowerCase())) return;
      merged[en] = zh;
      have.add(en.toLowerCase());
      added++;
    });
    if (added > 0) {
      final f = File(paths.glossary);
      final tmp = File('${f.path}.tmp');
      tmp.writeAsStringSync(Glossary.toYaml(merged), flush: true);
      tmp.renameSync(f.path);
    }
    return added;
  }

  /// 资料放进知识库 knowledge/LinkHub。同一条资料再发来（同一个 id，或 LitDesk 同一个对比）时覆盖原来那份，
  /// 标题改了也不留旧的；比如 ResearchNote 同一场会的会前背景（id researchnote-meeting-<会议 id>）。
  String importNote(LinkItem it) {
    final dir = Directory(p.join(paths.knowledge, KnowledgeBase.linkHubSub))..createSync(recursive: true);
    String clean(String s) => s.replaceAll(RegExp(r'[\\/:*?"<>|~\s]+'), '_');
    var key = asStr(it.extra['compare_id']).isNotEmpty ? 'compare-${it.extra['compare_id']}' : (it.id.isEmpty ? randomHex(8) : it.id);
    if (key.startsWith('${it.from}-')) key = key.substring(it.from.length + 1);
    final prefix = '${it.from}-${clean(key)}';
    var slug = clean(it.title);
    if (slug.length > 40) slug = slug.substring(0, 40);
    slug = slug.replaceAll(RegExp(r'^_+|_+$'), '');
    // 文件名：<来源>-<编号>~<标题>.md；编号里没有 ~，按“<来源>-<编号>~”找同一条的旧文件
    final name = slug.isEmpty ? '$prefix.md' : '$prefix~$slug.md';
    for (final old in dir.listSync().whereType<File>()) {
      final b = p.basename(old.path);
      if (b != name && (b == '$prefix.md' || b.startsWith('$prefix~'))) {
        try {
          old.deleteSync();
        } catch (_) {}
      }
    }
    final b = StringBuffer();
    if (it.title.isNotEmpty) b.writeln('# ${it.title}\n');
    b.writeln('来自 ${it.fromName}${it.link.isNotEmpty ? '（${it.link}）' : ''}，${dateTimeText(DateTime.now())} 收到。\n');
    b.writeln(it.text);
    final f = File(p.join(dir.path, name));
    f.writeAsStringSync(b.toString());
    return f.path;
  }

  // ---------------------------------------------------------------- 发
  String _langs(SessionInfo s) {
    final l = s.langs;
    if (l.isNotEmpty) return l;
    return '${settings.str('general.source_lang', 'en')}>${settings.str('general.target_lang', 'zh')}';
  }

  String titleOf(SessionInfo s) => s.title.isNotEmpty ? s.title : '${s.kindText} ${dateTimeText(s.started)}';

  /// 逐句记录（Markdown）：说话人、原文、译文；有纪要或复盘时附在后面。
  String transcriptMarkdown(SessionInfo s, {bool withReview = true}) {
    final es = s.entries().where((e) => e.isFinal && e.text.trim().isNotEmpty).toList();
    final other = s.meeting ? '发言人' : (s.phone ? '对方' : '面试官');
    final b = StringBuffer();
    for (final e in es) {
      b.writeln('**[${fmtTs(e.t0)}] ${e.speaker == Speaker.me ? '我' : other}**：${e.text}');
      if (e.shownTrans.isNotEmpty) b.writeln('> ${e.shownTrans}');
      b.writeln();
    }
    final review = withReview ? s.review().trim() : '';
    if (review.isNotEmpty) {
      b
        ..writeln('---')
        ..writeln()
        ..writeln(review);
    }
    return b.toString().trim();
  }

  /// 一次会话的逐句记录发到 ResearchNote（放进时间重叠的会议，或者开始时指定的会议）。
  String sendTranscript(SessionInfo s) {
    final h = _need('researchnote', 'transcript');
    final text = transcriptMarkdown(s);
    if (text.isEmpty) throw Exception('这次记录没有识别到对话');
    final ended = s.started.add(Duration(milliseconds: (s.duration * 1000).round()));
    final id = h.send(
      to: 'researchnote',
      kind: 'transcript',
      title: titleOf(s),
      text: text,
      link: sessionLink(s.name),
      extra: {
        'started': isoLocal(s.started),
        'ended': isoLocal(ended),
        'lang': _langs(s),
        if (asStr(s.meta['rn_meeting']).isNotEmpty) 'meeting': asStr(s.meta['rn_meeting']),
      },
    );
    _markSent(s, 'researchnote');
    return id;
  }

  /// 复盘或纪要记进 ReviewMe 那天的复盘。
  String sendReviewNote(SessionInfo s) {
    final h = _need('reviewme', 'review_note');
    final review = s.review().trim();
    final minutes = s.meeting || s.phone;
    final text = review.isNotEmpty ? review : transcriptMarkdown(s, withReview: false);
    if (text.isEmpty) throw Exception('这次记录没有内容');
    final id = h.send(
      to: 'reviewme',
      kind: 'review_note',
      title: '${titleOf(s)}${review.isEmpty ? '' : (minutes ? ' · 纪要' : ' · 复盘')}',
      text: text,
      link: sessionLink(s.name),
      extra: {'date': dayText(s.started), 'period': 'day'},
    );
    _markSent(s, 'reviewme');
    return id;
  }

  /// 一句英文进 HydroSpeak 句子本（附中文）。
  String sendSentence(String en, {String zh = '', String note = '', String section = '', String link = ''}) {
    final h = _need('hydrospeak', 'sentence');
    en = en.trim();
    if (en.isEmpty) throw Exception('没有可收藏的英文句子');
    return h.send(
      to: 'hydrospeak',
      kind: 'sentence',
      title: en.length > 60 ? '${en.substring(0, 60)}…' : en,
      text: en,
      link: link,
      extra: {'translation': zh, 'note': note, 'section': section},
    );
  }

  /// 收藏表达助手当前的结果（第一句英文和它的中文说明）。返回给用户看的结果。
  String saveExpression() {
    final (text, title) = ctl.lastExpression;
    final (en, zh) = firstExpression(text);
    if (en.isEmpty || hasCjk(en)) return '表达助手里还没有英文表达可以收藏';
    try {
      sendSentence(
        en,
        zh: zh,
        note: 'InterviewMate ${title.isEmpty ? '表达助手' : title}',
        section: ctl.meeting ? '会议表达' : '面试表达',
      );
      return '已收藏到 HydroSpeak 句子本：$en';
    } catch (e) {
      return '收藏失败：${errText(e)}';
    }
  }

  void _markSent(SessionInfo s, String to) {
    final sent = asMap(s.meta['linkhub_sent']);
    sent[to] = isoLocal(DateTime.now());
    s.updateMeta({'linkhub_sent': sent});
  }

  DateTime? sentAt(SessionInfo s, String to) => DateTime.tryParse(asStr(asMap(s.meta['linkhub_sent'])[to]));

  // ---------------------------------------------------------------- 活动和会话结束
  /// 一次会话记进活动（ReviewMe 复盘时汇总）。
  void recordSession(SessionInfo s) {
    final h = hub;
    if (h == null) return;
    final n = s.entries().where((e) => e.isFinal).length;
    final kind = s.mock ? 'mock' : (s.f2f ? 'f2f' : (s.meeting ? 'meeting' : (s.phone ? 'phone' : 'interview')));
    h.addActivity({
      'id': 'session-${s.name}',
      'time': isoLocal(s.started),
      'kind': kind,
      'title': titleOf(s),
      'detail': [s.kindText, '$n 句', _langs(s), if (s.hasReview) (s.meeting || s.phone ? '有纪要' : '有复盘')].join(' · '),
      'minutes': (s.duration / 60).round(),
      'count': n,
      'refs': const [],
      'link': sessionLink(s.name),
    }, s.started);
  }

  /// 会话结束：记活动；会议（或从 ResearchNote 开始的会话）自动把逐句记录发到 ResearchNote；按设置把复盘记进 ReviewMe。
  void sessionFinished(SessionInfo s) {
    if (hub == null) return;
    final n = s.entries().where((e) => e.isFinal).length;
    if (n == 0) return;
    try {
      if (settings.flag('linkhub.activity', true)) recordSession(s);
    } catch (e) {
      _say('写联动活动出错：${errText(e)}');
    }
    final fromRn = asStr(s.meta['rn_meeting']).isNotEmpty;
    if (settings.flag('linkhub.auto_transcript', true) && !s.mock && (s.meeting || fromRn) && n >= 2 && canSend('researchnote', 'transcript')) {
      try {
        sendTranscript(s);
        _say('逐句记录已发到 ResearchNote（${titleOf(s)}）');
      } catch (e) {
        _say('发到 ResearchNote 失败：${errText(e)}');
      }
    }
    if (settings.flag('linkhub.auto_review_note') && s.hasReview && canSend('reviewme', 'review_note')) {
      try {
        sendReviewNote(s);
        _say('${s.meeting ? '纪要' : '复盘'}已记进 ReviewMe');
      } catch (e) {
        _say('记进 ReviewMe 失败：${errText(e)}');
      }
    }
  }
}

/// interviewmate:// 链接。
class AppLink {
  AppLink(this.action, this.params);

  /// session 打开记录 | records 记录页 | start 开始会话
  final String action;
  final Map<String, String> params;

  static AppLink? parse(String s) {
    final u = Uri.tryParse(s.trim());
    if (u == null || u.scheme.toLowerCase() != 'interviewmate') return null;
    final action = u.host.isNotEmpty ? u.host : (u.pathSegments.isEmpty ? '' : u.pathSegments.first);
    return AppLink(action.toLowerCase(), u.queryParameters);
  }
}
