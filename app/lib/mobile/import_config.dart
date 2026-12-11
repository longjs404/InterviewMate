import 'dart:io';

import '../app/services.dart';
import '../core/glossary.dart';
import '../core/util.dart';
import '../lan/lan_client.dart';

/// 从电脑导入设置：大模型服务商、云识别 Key、术语表、语言和面试资料。
/// 电脑上本机地址（localhost，例如 Ollama）换成电脑的局域网地址。
Future<String> importConfigFromPc(AppServices app, PcAddress a) async {
  final cfg = await LanClient.fetchConfig(a);
  final host = asStr(cfg['_host'], a.hosts.first);
  final s = app.settings;
  final llm = asMap(cfg['llm']);
  final providers = asMap(llm['providers']);
  for (final e in providers.entries) {
    final m = asMap(e.value);
    final base = asStr(m['base_url']);
    if (base.contains('localhost') || base.contains('127.0.0.1')) {
      m['base_url'] = base.replaceAll('localhost', host).replaceAll('127.0.0.1', host);
    }
    providers[e.key] = m;
  }
  final n = app.llm.importProviders({...llm, 'providers': providers});
  final asr = asMap(cfg['asr_cloud']);
  for (final k in ['dashscope', 'openai_compat']) {
    final m = asMap(asr[k]);
    if (asStr(m['api_key']).isNotEmpty) {
      for (final f in m.entries) {
        s.set('asr.$k.${f.key}', f.value);
      }
    }
  }
  final g = asMap(cfg['general']);
  for (final k in ['mode', 'source_lang', 'target_lang', 'domain']) {
    if (g[k] != null) s.set('general.$k', g[k]);
  }
  for (final sec in ['interview', 'meeting']) {
    final m = asMap(cfg[sec]);
    for (final f in m.entries) {
      s.set('$sec.${f.key}', f.value);
    }
  }
  final terms = {for (final e in asMap(cfg['glossary']).entries) e.key: asStr(e.value)};
  if (terms.isNotEmpty) {
    await File(app.paths.glossary).writeAsString(Glossary.toYaml(terms));
    await app.ctl.reloadGlossary();
  }
  await s.commit();
  await app.applySettings();
  return '已导入：$n 家大模型服务商、${terms.length} 条术语${asStr(asMap(asr['dashscope'])['api_key']).isNotEmpty ? '、百炼识别 Key' : ''}';
}
