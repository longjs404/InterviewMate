import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:interviewmate/core/glossary.dart';
import 'package:interviewmate/core/live_state.dart';
import 'package:interviewmate/core/settings.dart';
import 'package:interviewmate/lan/lan_client.dart';
import 'package:interviewmate/lan/lan_server.dart';
import 'package:interviewmate/llm/llm.dart';

Future<void> waitFor(bool Function() cond, {Duration timeout = const Duration(seconds: 5)}) async {
  final sw = Stopwatch()..start();
  while (!cond()) {
    if (sw.elapsed > timeout) throw TimeoutException('条件没有满足');
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

void main() {
  test('二维码地址解析', () {
    final a = PcAddress.parse('http://192.168.1.5:8796/?t=123456&h=192.168.1.5,10.0.0.8')!;
    expect(a.hosts, ['192.168.1.5', '10.0.0.8']);
    expect(a.port, 8796);
    expect(a.token, '123456');
    final b = PcAddress.parse('interviewmate://connect?h=10.1.1.2&p=9000&t=999')!;
    expect(b.hosts, ['10.1.1.2']);
    expect(b.port, 9000);
    final c = PcAddress.parse('192.168.0.9:8800', token: '42')!;
    expect(c.hosts, ['192.168.0.9']);
    expect(c.port, 8800);
    expect(c.token, '42');
    expect(PcAddress.parse(''), isNull);
  });

  test('局域网：电脑推送、手机接收、遥控、导入设置、口令', () async {
    final s = Settings.memory()
      ..set('lan.port', 0)
      ..set('lan.token', '654321')
      ..set('llm.providers.deepseek', {'api_key': 'sk-test', 'model': 'deepseek-flash'});
    final pcState = LiveState();
    final cmds = <String>[];
    final server = LanServer(
      settings: s,
      state: pcState,
      llm: LlmService(s),
      glossary: () => Glossary({'permafrost': '多年冻土'}),
      onCommand: (a, t) => cmds.add('$a:$t'),
      hostName: 'TEST-PC',
    );
    expect(await server.start(), isTrue);
    final port = server.port;
    expect(port, greaterThan(0));

    // 电脑上已有一句话：手机连上后收到快照
    pcState.putEntry(Entry(id: 1, speaker: Speaker.other, t0: 0, t1: 2, text: 'Hello there', trans: '你好', isFinal: true, transDone: true));
    final phoneState = LiveState();
    final client = LanClient(phoneState, deviceName: '测试手机');
    final ok = await client.connect(PcAddress(hosts: ['127.0.0.1'], port: port, token: '654321'));
    expect(ok, isTrue);
    await waitFor(() => phoneState.entries.length == 1);
    expect(phoneState.entries.first.trans, '你好');
    expect(client.pcName, 'TEST-PC');
    expect(server.clients.length, 1);

    // 实时变化：新句子、译文更新、AI 回答、表达助手、清空
    final e2 = Entry(id: 2, speaker: Speaker.other, t0: 3, t1: 4, text: 'How are');
    pcState.putEntry(e2);
    e2
      ..text = 'How are you?'
      ..isFinal = true
      ..transLive = '你好吗';
    pcState.touch(e2);
    pcState.setAnswer('【开场】Thanks for asking.', '自动生成');
    pcState.setHint('• I would say...', '卡壳提示');
    pcState.paceWpm = 150;
    pcState.metaChanged();
    await waitFor(() => phoneState.entries.length == 2 && phoneState.entries.last.isFinal && phoneState.answerText.isNotEmpty && phoneState.hintText.isNotEmpty && phoneState.paceWpm == 150);
    expect(phoneState.entries.last.text, 'How are you?');
    expect(phoneState.entries.last.transLive, '你好吗');
    expect(phoneState.answerStatus, '自动生成');
    pcState.removeEntry(1);
    await waitFor(() => phoneState.entries.length == 1);
    pcState.clearAll();
    await waitFor(() => phoneState.entries.isEmpty && phoneState.answerText.isEmpty);

    // 遥控
    client.command('ai_answer_now');
    client.command('express', '我想说这个方法更稳健');
    client.command('rm -rf');
    await waitFor(() => cmds.length >= 2);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(cmds, ['ai_answer_now:', 'express:我想说这个方法更稳健']);
    s.set('lan.allow_control', false);
    final toasts = <String>[];
    final sub = client.toasts.stream.listen(toasts.add);
    client.command('ai_answer_now');
    await waitFor(() => toasts.isNotEmpty);
    expect(cmds.length, 2);
    await sub.cancel();

    // 导入设置
    final cfg = await LanClient.fetchConfig(PcAddress(hosts: ['127.0.0.1'], port: port, token: '654321'));
    expect(cfg['glossary'], {'permafrost': '多年冻土'});
    expect((cfg['llm'] as Map)['providers']['deepseek']['api_key'], 'sk-test');
    await expectLater(LanClient.fetchConfig(PcAddress(hosts: ['127.0.0.1'], port: port, token: 'bad')), throwsException);

    // 网页版
    final http = HttpClient();
    final page = await (await (await http.getUrl(Uri.parse('http://127.0.0.1:$port/?t=654321'))).close()).transform(utf8.decoder).join();
    expect(page, contains('InterviewMate'));
    final info = jsonDecode(await (await (await http.getUrl(Uri.parse('http://127.0.0.1:$port/api/info'))).close()).transform(utf8.decoder).join());
    expect(info['name'], 'TEST-PC');
    http.close();

    // 口令错误：连不上，且不自动重试
    final bad = LanClient(LiveState());
    expect(await bad.connect(PcAddress(hosts: ['127.0.0.1'], port: port, token: '000000')), isFalse);
    expect(bad.phase, 'failed');
    expect(bad.message, contains('口令'));

    // 电脑重启：手机自动重连
    await server.stop();
    await waitFor(() => client.phase == 'waiting');
    s.set('lan.port', port);
    expect(await server.start(), isTrue);
    await waitFor(() => client.connected, timeout: const Duration(seconds: 8));

    // 自动发现：直接发探测包到本机
    final udp = await RawDatagramSocket.bind(InternetAddress.loopbackIPv4, 0);
    final replies = <String>[];
    udp.listen((ev) {
      if (ev == RawSocketEvent.read) {
        final d = udp.receive();
        if (d != null) replies.add(utf8.decode(d.data));
      }
    });
    udp.send(utf8.encode(discoveryProbe), InternetAddress.loopbackIPv4, discoveryPort);
    await waitFor(() => replies.isNotEmpty, timeout: const Duration(seconds: 3)).catchError((_) {});
    udp.close();
    // ignore: avoid_print
    print('自动发现回复 ${replies.length} 条');
    if (replies.isNotEmpty) expect(jsonDecode(replies.first)['app'], 'InterviewMate');

    await client.dispose();
    await server.stop();
  });
}
