import 'package:material_ui/material_ui.dart';
import 'package:longjs_linkhub/model_card.dart';

import '../../llm/llm.dart';
import '../../llm/providers.dart';
import '../../models/catalog.dart';
import '../common.dart';
import 'fields.dart';

Map<String, String> providerLabels(Draft d) => {
  for (final p in llmProviders) p.id: d.s.str('llm.providers.${p.id}.label').isNotEmpty ? d.s.str('llm.providers.${p.id}.label') : p.label,
};

/// 大模型：各用途用哪家，以及每家服务商的地址、Key、模型。
class LlmSection extends StatefulWidget {
  const LlmSection(this.d, {super.key});

  final Draft d;

  @override
  State<LlmSection> createState() => _LlmSectionState();
}

class _LlmSectionState extends State<LlmSection> {
  late String _pid = widget.d.s.str('llm.answer_provider', 'deepseek');
  List<String> _models = [];
  String _result = '';
  bool _busy = false;
  int _formGen = 0;

  Draft get d => widget.d;

  ProviderSpec get spec => providerById(_pid) ?? llmProviders.first;

  String _k(String f) => 'llm.providers.$_pid.$f';

  void _select(String id) => setState(() {
    _pid = id;
    _models = [];
    _result = '';
    _formGen++;
  });

  Future<void> _run(Future<String> Function(LlmService) fn) async {
    setState(() {
      _busy = true;
      _result = '请稍候…';
    });
    try {
      final r = await fn(LlmService(d.s));
      if (mounted) setState(() => _result = r);
    } catch (e) {
      if (mounted) setState(() => _result = '失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final labels = providerLabels(d);
    final configured = {for (final p in llmProviders) if (ProviderConfig(p.id, d.s.section('llm.providers.${p.id}')).usable) p.id};
    String mark(String id) => configured.contains(id) ? ' ✓' : '';
    final roleOpts = {for (final e in labels.entries) e.key: '${e.value}${mark(e.key)}'};
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const ModelCard(),
        const Hint('翻译每句话都会调用，建议选响应快的模型；回答和复盘可以选更强的模型。打 ✓ 的是已经填好 Key 和模型的服务商。'),
        const SizedBox(height: 6),
        ChoiceField(d, 'llm.translate_provider', '翻译 使用', roleOpts),
        ChoiceField(d, 'llm.answer_provider', 'AI 回答、复盘、纪要 使用', roleOpts),
        ChoiceField(d, 'llm.assistant_provider', '表达助手、模拟面试 使用', {'': '与 AI 回答相同', ...roleOpts}),
        ChoiceField(d, 'llm.fallback_provider', '备用（主服务商连不上时）', {'': '不用备用', ...roleOpts}),
        NumberSetting(d, 'llm.timeout_s', '请求超时', min: 5, max: 300, suffix: '秒'),
        const GroupTitle('服务商参数'),
        FieldRow(
          label: '服务商',
          child: DropdownButtonFormField<String>(
            initialValue: _pid,
            isExpanded: true,
            items: [
              for (final p in llmProviders)
                DropdownMenuItem(value: p.id, child: Text('${labels[p.id]}${mark(p.id)}  ·  ${p.group}', overflow: TextOverflow.ellipsis)),
            ],
            onChanged: (v) => v == null ? null : _select(v),
          ),
        ),
        if (spec.note.isNotEmpty) Padding(padding: const EdgeInsets.only(left: 222, bottom: 4), child: Hint(spec.note)),
        KeyedSubtree(
          key: ValueKey('$_pid/$_formGen/${d.gen}'),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (spec.custom) TextSetting(d, _k('label'), '显示名称', hint: spec.label),
              TextSetting(d, _k('base_url'), 'Base URL', hint: spec.baseUrl.isEmpty ? 'https://…/v1' : spec.baseUrl, help: '留空使用默认地址'),
              if (spec.needsKey) TextSetting(d, _k('api_key'), spec.keyHint, password: true),
              TextSetting(
                d,
                _k('model'),
                '模型',
                hint: spec.model.isEmpty ? '点右边按钮获取模型列表' : spec.model,
                help: spec.model.isEmpty ? null : '留空使用默认模型 ${spec.model}',
                trailing: _models.isEmpty
                    ? null
                    : PopupMenuButton<String>(
                        tooltip: '选择模型',
                        icon: const Icon(Icons.arrow_drop_down_circle_outlined),
                        itemBuilder: (_) => [for (final m in _models.take(300)) PopupMenuItem(value: m, child: Text(m))],
                        onSelected: (m) {
                          d.set(_k('model'), m);
                          setState(() => _formGen++);
                        },
                      ),
              ),
              TextSetting(d, _k('extra'), '额外参数（JSON）', hint: '例如 {"thinking": {"type": "disabled"}}，一般不用填'),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              OutlinedButton.icon(
                onPressed: _busy
                    ? null
                    : () => _run((llm) async {
                        final ms = await llm.models(_pid);
                        if (mounted) setState(() => _models = ms);
                        return ms.isEmpty ? '没有获取到模型（可以直接手动填写模型名）' : '获取到 ${ms.length} 个模型，点模型框右边的按钮选择';
                      }),
                icon: const Icon(Icons.list_alt, size: 18),
                label: const Text('获取模型列表'),
              ),
              FilledButton.tonalIcon(
                onPressed: _busy ? null : () => _run((llm) => llm.test(_pid)),
                icon: const Icon(Icons.network_check, size: 18),
                label: const Text('测试连接'),
              ),
            ],
          ),
        ),
        if (_result.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: SelectableText(_result, style: TextStyle(color: _result.startsWith('失败') ? AppColors.danger : AppColors.ok)),
          ),
        const GroupTitle('本地小模型（没有大模型时用）'),
        const Hint('没有填大模型、或大模型连不上时，勾选的用途改用本地小模型，完全离线。中译英会先用本地翻译模型（更快）。'),
        ChoiceField(d, 'llm.local_model', '本地小模型', {
          for (final m in modelCatalog)
            if (m.kind == 'llm') m.id: '${m.label} · ${m.sizeText}',
        }),
        for (final r in const [('assistant', '表达助手（卡壳提示、中译英）和模拟面试'), ('answer', 'AI 回答（小模型在 CPU 上较慢，会占用翻译的算力）')])
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            dense: true,
            controlAffinity: ListTileControlAffinity.leading,
            title: Text(r.$2, style: const TextStyle(fontSize: 14)),
            value: d.s.strings('llm.local_roles').contains(r.$1),
            onChanged: (v) {
              final cur = d.s.strings('llm.local_roles').toSet();
              if (v == true) {
                cur.add(r.$1);
              } else {
                cur.remove(r.$1);
              }
              d.set('llm.local_roles', cur.toList());
            },
          ),
        ChoiceField(d, 'llm.local_device', '运行设备', {'auto': '自动（有独显时用显卡）', 'cpu': '只用 CPU'}),
        SwitchField(d, 'llm.local_auto_download', '没配置大模型时，开始会话后自动下载本地小模型'),
      ],
    );
  }
}
