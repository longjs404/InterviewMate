import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:interviewmate/app/linkhub_service.dart';
import 'package:interviewmate/core/controller.dart';
import 'package:interviewmate/core/glossary.dart';
import 'package:interviewmate/core/knowledge.dart';
import 'package:interviewmate/core/linkhub.dart';
import 'package:interviewmate/core/live_state.dart';
import 'package:interviewmate/core/paths.dart';
import 'package:interviewmate/core/session_store.dart';
import 'package:interviewmate/core/settings.dart';
import 'package:interviewmate/core/util.dart';
import 'package:interviewmate/llm/llm.dart';
import 'package:path/path.dart' as p;

Map<String, dynamic> readJson(String path) => asMap(jsonDecode(File(path).readAsStringSync()));

List<File> jsonFiles(String dir) {
  final d = Directory(dir);
  if (!d.existsSync()) return [];
  return d.listSync().whereType<File>().where((f) => f.path.endsWith('.json')).toList();
}

void main() {
  late Directory tmp;
  late String hubDir;
  late AppPaths paths;
  late Settings s;
  late Controller ctl;
  late LinkHubService svc;

  /// 假装另一个软件登记过。
  void registerApp(String app, List<String> accepts) => LinkHub(hubDir).writeJson('apps/$app.json', {
    'format': 'linkhub-app',
    'version': 1,
    'app': app,
    'name': linkAppNames[app],
    'app_version': '1.0',
    'scheme': app,
    'updated': isoLocal(DateTime.now()),
    'accepts': accepts,
  });

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('im_linkhub_');
    hubDir = p.join(tmp.path, 'LinkHub');
    paths = AppPaths(p.join(tmp.path, 'data'))..ensure();
    File(paths.glossary).writeAsStringSync('terms:\n  permafrost: 多年冻土\n');
    s = Settings.memory()
      ..set('linkhub.dir', hubDir)
      ..set('translation.live_engine', 'off');
    ctl = Controller(settings: s, paths: paths, state: LiveState(), llm: LlmService(s))..demoSpeed = 8;
    svc = LinkHubService(settings: s, paths: paths, ctl: ctl, appVersion: '9.9.9');
    ctl.onSessionFinished = svc.sessionFinished;
  });

  tearDown(() async {
    svc.stop();
    await ctl.shutdown();
    tmp.deleteSync(recursive: true);
  });

  test('登记自己；看得到别的软件接收什么；发条目写进对方收件箱', () {
    svc.start();
    expect(svc.running, isTrue);
    final me = readJson(p.join(hubDir, 'apps', 'interviewmate.json'));
    expect(me['format'], 'linkhub-app');
    expect(me['scheme'], 'interviewmate');
    expect(me['accepts'], interviewMateAccepts);
    expect(svc.canSend('researchnote', 'transcript'), isFalse);
    registerApp('researchnote', ['note', 'transcript']);
    expect(svc.canSend('researchnote', 'transcript'), isTrue);
    expect(svc.canSend('researchnote', 'sentence'), isFalse);
    expect(svc.apps().keys, ['researchnote']);
    final id = svc.hub!.send(to: 'researchnote', kind: 'note', title: 't', text: 'x');
    final files = jsonFiles(p.join(hubDir, 'inbox', 'researchnote'));
    expect(files.length, 1);
    expect(p.basename(files.first.path), matches(RegExp(r'^\d{8}-\d{6}-interviewmate-[0-9a-f]{6}\.json$')));
    final m = readJson(files.first.path);
    expect(m['id'], id);
    expect(m['from'], 'interviewmate');
    expect(m['created'], matches(RegExp(r'^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d[+-]\d\d:\d\d$')));
    // 没有登记的软件：发送时说清楚原因
    expect(() => svc.sendSentence('Hello'), throwsA(isA<Exception>()));
  });

  test('收件箱：生词表的术语进术语表（已有的不改）、资料进知识库、格式不对的移到 failed', () async {
    svc.start();
    final inbox = Directory(p.join(hubDir, 'inbox', 'interviewmate'))..createSync(recursive: true);
    void put(String name, Object m) => File(p.join(inbox.path, name)).writeAsStringSync(jsonEncode(m));
    put('20261212-090000-litdesk-aaaaaa.json', {
      'format': 'linkhub-item',
      'version': 1,
      'id': 'v1',
      'from': 'litdesk',
      'to': 'interviewmate',
      'kind': 'vocab',
      'title': '生词表：Permafrost hydrology',
      'extra': {
        'list_id': 'paper-12',
        'items': [
          {'key': 'evapotranspiration', 'kind': 'term', 'text': 'evapotranspiration', 'zh': '蒸散发'},
          {'key': 'active layer', 'kind': 'phrase', 'text': 'active layer', 'zh': '活动层；活跃层'},
          {'key': 'permafrost', 'kind': 'term', 'text': 'Permafrost', 'zh': '永久冻土'},
          {'key': 'thaw', 'kind': 'word', 'text': 'thaw', 'zh': '融化'},
          {'key': 'albedo', 'kind': 'term', 'text': 'albedo', 'zh': ''},
        ],
      },
    });
    put('20261212-090001-litdesk-bbbbbb.json', {
      'format': 'linkhub-item',
      'version': 1,
      'id': 'c1',
      'from': 'litdesk',
      'to': 'interviewmate',
      'kind': 'comparison',
      'title': '冻土水文模型对比',
      'text': '| 模型 | 冻土 |\n|---|---|\n| A | 有 |',
      'link': 'litdesk://compare?id=3',
      'extra': {'compare_id': 3},
    });
    put('20261212-090002-reviewme-cccccc.json', {'format': 'something-else'});
    put('20261212-090003-reviewme-dddddd.json', {'format': 'linkhub-item', 'version': 1, 'id': 'x', 'from': 'reviewme', 'kind': 'task', 'title': '不该发给我'});
    final n = await svc.poll();
    expect(n, 2);
    final g = await Glossary.load(paths.glossary);
    expect(g.terms['evapotranspiration'], '蒸散发');
    expect(g.terms['active layer'], '活动层');
    expect(g.terms['permafrost'], '多年冻土', reason: '已有的术语不改');
    expect(g.terms.containsKey('Permafrost'), isFalse);
    expect(g.terms.containsKey('thaw'), isFalse, reason: '普通单词不进术语表');
    expect(ctl.glossary.terms['evapotranspiration'], '蒸散发', reason: '收到后重新加载术语表');
    final kb = KnowledgeBase(paths.knowledge);
    final notes = kb.files().where((f) => f.path.contains(KnowledgeBase.linkHubSub)).toList();
    expect(notes.length, 1);
    expect(p.basename(notes.first.path), 'litdesk-compare-3~冻土水文模型对比.md');
    expect(await kb.text(), contains('冻土水文模型对比'));
    expect(jsonFiles(inbox.path), isEmpty);
    expect(jsonFiles(p.join(inbox.path, 'done')).length, 2);
    expect(jsonFiles(p.join(inbox.path, 'failed')).length, 2);
    expect(Directory(p.join(inbox.path, 'failed')).listSync().where((f) => f.path.endsWith('.error.txt')).length, 2);
  });

  test('ResearchNote 同一场会的会前背景再发一次：覆盖原来那份（标题改了也不留旧的）', () async {
    svc.start();
    final inbox = Directory(p.join(hubDir, 'inbox', 'interviewmate'))..createSync(recursive: true);
    Map<String, Object> note(String title, String text, {String id = 'researchnote-meeting-m42'}) => {
          'format': 'linkhub-item',
          'version': 1,
          'id': id,
          'from': 'researchnote',
          'to': 'interviewmate',
          'kind': 'note',
          'title': title,
          'text': text,
          'link': 'researchnote://meeting?id=m42',
          'extra': {'meeting': 'm42'},
        };
    File(p.join(inbox.path, '20261212-100000-researchnote-aaaaaa.json')).writeAsStringSync(jsonEncode(note('会前背景：组会', '要谈的问题：降水订正')));
    File(p.join(inbox.path, '20261212-100001-researchnote-bbbbbb.json')).writeAsStringSync(jsonEncode(note('会前背景：别的会', '另一场会', id: 'researchnote-meeting-m4')));
    expect(await svc.poll(), 2);
    File(p.join(inbox.path, '20261212-110000-researchnote-cccccc.json')).writeAsStringSync(jsonEncode(note('会前背景：组会（改期）', '要谈的问题：降水订正和雪深')));
    expect(await svc.poll(), 1);
    final dir = Directory(p.join(paths.knowledge, KnowledgeBase.linkHubSub));
    final names = dir.listSync().map((f) => p.basename(f.path)).toList()..sort();
    expect(names, ['researchnote-meeting-m42~会前背景：组会（改期）.md', 'researchnote-meeting-m4~会前背景：别的会.md']);
    final text = File(p.join(dir.path, names.first)).readAsStringSync();
    expect(text, contains('雪深'));
    expect(text, contains('researchnote://meeting?id=m42'));
  });

  test('会议结束：逐句记录发到 ResearchNote（带会议 id）、记活动；收藏表达到 HydroSpeak', () async {
    svc.start();
    registerApp('researchnote', ['note', 'comparison', 'question', 'action', 'transcript']);
    registerApp('hydrospeak', ['sentence', 'vocab']);
    s.set('general.mode', 'meeting');
    s.set('meeting.topic', '组会');
    // 从 ResearchNote 的会议开始（interviewmate://start?mode=meeting&title=…&meeting=…）
    final link = AppLink.parse('interviewmate://start?mode=meeting&title=%E5%91%A8%E4%BA%94%E7%BB%84%E4%BC%9A&meeting=m-42')!;
    expect(link.action, 'start');
    expect(link.params['title'], '周五组会');
    ctl.nextTitle = link.params['title']!;
    ctl.nextMeta = {'rn_meeting': link.params['meeting']};
    expect(await ctl.start(demo: true), isTrue);
    await Future<void>.delayed(const Duration(seconds: 8));
    await ctl.stop();
    final sessions = SessionStore(paths.sessions).list();
    expect(sessions.length, 1);
    final info = sessions.first;
    expect(info.title, '周五组会');
    expect(info.meta['rn_meeting'], 'm-42');
    expect(info.langs, 'en>zh');

    final items = jsonFiles(p.join(hubDir, 'inbox', 'researchnote'));
    expect(items.length, 1, reason: '会议结束后自动发送');
    final t = readJson(items.first.path);
    expect(t['kind'], 'transcript');
    expect(t['title'], '周五组会');
    expect(t['link'], sessionLink(info.name));
    expect(asStr(t['text']), contains('**[00:00] 发言人**：'));
    final extra = asMap(t['extra']);
    expect(extra['meeting'], 'm-42');
    expect(extra['lang'], 'en>zh');
    expect(DateTime.parse(asStr(extra['ended'])).isAfter(DateTime.parse(asStr(extra['started']))), isTrue);
    expect(svc.sentAt(SessionStore(paths.sessions).list().first, 'researchnote'), isNotNull);

    final month = '${info.started.year}-${twoDigits(info.started.month)}';
    final act = readJson(p.join(hubDir, 'activity', 'interviewmate', '$month.json'));
    expect(act['format'], 'linkhub-activity');
    final day = asList(asMap(act['days'])[dayText(info.started)]);
    expect(day.length, 1);
    expect(asMap(day.first)['kind'], 'meeting');
    expect(asMap(day.first)['title'], '周五组会');
    // 同一次会话再记一次不会重复
    svc.recordSession(info);
    final act2 = readJson(p.join(hubDir, 'activity', 'interviewmate', '$month.json'));
    expect(asList(asMap(act2['days'])[dayText(info.started)]).length, 1);

    // 表达助手的结果收藏到 HydroSpeak
    ctl.lastExpression = ('1. This method is more robust at high altitudes.\n   这个方法在高海拔地区更稳健。\n2. It works better up high.\n   口语一些', '中译英 · 这个方法在高海拔地区更稳健');
    expect(svc.saveExpression(), startsWith('已收藏'));
    final hs = jsonFiles(p.join(hubDir, 'inbox', 'hydrospeak'));
    expect(hs.length, 1);
    final sent = readJson(hs.first.path);
    expect(sent['kind'], 'sentence');
    expect(sent['text'], 'This method is more robust at high altitudes.');
    expect(asMap(sent['extra'])['translation'], '这个方法在高海拔地区更稳健。');
    expect(asMap(sent['extra'])['section'], '会议表达');
    ctl.lastExpression = ('', '');
    expect(svc.saveExpression(), contains('还没有'));
  }, timeout: const Timeout(Duration(seconds: 60)));

  test('复盘记进 ReviewMe；面试不自动发 ResearchNote；联动关掉时什么都不写', () async {
    s.set('linkhub.enabled', false);
    svc.start();
    expect(svc.running, isFalse);
    expect(Directory(hubDir).existsSync(), isFalse);
    s.set('linkhub.enabled', true);
    svc.start();
    registerApp('researchnote', ['transcript']);
    registerApp('reviewme', ['review_note', 'task']);
    expect(await ctl.start(demo: true), isTrue);
    await Future<void>.delayed(const Duration(seconds: 8));
    await ctl.stop();
    expect(jsonFiles(p.join(hubDir, 'inbox', 'researchnote')), isEmpty, reason: '面试记录只手动发');
    final info = SessionStore(paths.sessions).list().first;
    svc.sendReviewNote(info);
    final r = readJson(jsonFiles(p.join(hubDir, 'inbox', 'reviewme')).single.path);
    expect(r['kind'], 'review_note');
    expect(asMap(r['extra'])['date'], dayText(info.started));
    expect(asMap(r['extra'])['period'], 'day');
    expect(asStr(r['text']), contains('面试官'));
    // 手动发到 ResearchNote 也可以
    svc.sendTranscript(info);
    expect(jsonFiles(p.join(hubDir, 'inbox', 'researchnote')).length, 1);
  }, timeout: const Timeout(Duration(seconds: 60)));

  test('取表达、生词表术语、链接解析', () {
    expect(firstExpression('【接着说】\n1. deepens the active layer.\n   使活动层加深。\n2. ...'), ('deepens the active layer.', '使活动层加深。'));
    expect(firstExpression('This method is more robust.\n\n（本地翻译模型给出）'), ('This method is more robust.', ''));
    expect(firstExpression(''), ('', ''));
    expect(vocabTerms({
      'items': [
        {'kind': 'term', 'text': 'runoff', 'zh': '径流'},
        {'kind': 'word', 'text': 'river', 'zh': '河'},
      ],
    }), {'runoff': '径流'});
    expect(AppLink.parse('interviewmate://session?id=20261211_190731_meeting')!.params['id'], '20261211_190731_meeting');
    expect(AppLink.parse('interviewmate://records')!.action, 'records');
    expect(AppLink.parse('https://example.com'), isNull);
  });
}
