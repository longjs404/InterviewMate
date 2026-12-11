import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../../core/glossary.dart';
import '../common.dart';

/// 术语表编辑：英文 ↔ 中文。用于翻译统一译名、识别热词、翻译框高亮。单独保存到 glossary.yaml。
class GlossaryEditor extends StatefulWidget {
  const GlossaryEditor({super.key, required this.path, this.onSaved});

  final String path;
  final Future<void> Function()? onSaved;

  @override
  State<GlossaryEditor> createState() => _GlossaryEditorState();
}

class _Row {
  _Row(String en, String zh) : en = TextEditingController(text: en), zh = TextEditingController(text: zh);

  final TextEditingController en;
  final TextEditingController zh;
}

class _GlossaryEditorState extends State<GlossaryEditor> {
  final List<_Row> _rows = [];
  final _search = TextEditingController();
  bool _dirty = false;
  bool _loaded = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final g = await Glossary.load(widget.path);
    for (final r in _rows) {
      r.en.dispose();
      r.zh.dispose();
    }
    _rows
      ..clear()
      ..addAll([for (final e in g.terms.entries) _Row(e.key, e.value)]);
    if (mounted) {
      setState(() {
        _loaded = true;
        _dirty = false;
      });
    }
  }

  @override
  void dispose() {
    for (final r in _rows) {
      r.en.dispose();
      r.zh.dispose();
    }
    _search.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final terms = <String, String>{};
    for (final r in _rows) {
      final en = r.en.text.trim(), zh = r.zh.text.trim();
      if (en.isNotEmpty && zh.isNotEmpty) terms[en] = zh;
    }
    await File(widget.path).writeAsString(Glossary.toYaml(terms));
    await widget.onSaved?.call();
    if (!mounted) return;
    setState(() => _dirty = false);
    toast(context, '术语表已保存（${terms.length} 条），下次开始会话时用于识别热词');
  }

  @override
  Widget build(BuildContext context) {
    if (!_loaded) return const Center(child: CircularProgressIndicator());
    final q = _search.text.trim().toLowerCase();
    final shown = [
      for (final r in _rows)
        if (q.isEmpty || r.en.text.toLowerCase().contains(q) || r.zh.text.toLowerCase().contains(q)) r,
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Hint('术语表同时用于：大模型和本地模型翻译统一译名、语音识别热词、翻译框里高亮专业词。人名、地名、模型名、对方课题组的项目名都可以加进来。'),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: _search,
                decoration: const InputDecoration(prefixIcon: Icon(Icons.search, size: 18), hintText: '搜索'),
                onChanged: (_) => setState(() {}),
              ),
            ),
            const SizedBox(width: 8),
            OutlinedButton.icon(
              onPressed: () => setState(() {
                _rows.add(_Row('', ''));
                _search.clear();
                _dirty = true;
              }),
              icon: const Icon(Icons.add, size: 18),
              label: const Text('添加'),
            ),
            const SizedBox(width: 8),
            FilledButton.icon(onPressed: _dirty ? _save : null, icon: const Icon(Icons.save_outlined, size: 18), label: const Text('保存术语表')),
          ],
        ),
        const SizedBox(height: 8),
        Text('共 ${_rows.length} 条${q.isEmpty ? '' : '，匹配 ${shown.length} 条'}', style: const TextStyle(color: AppColors.muted, fontSize: 12)),
        const SizedBox(height: 4),
        for (final r in shown)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 3),
            child: Row(
              children: [
                Expanded(
                  child: TextField(controller: r.en, decoration: const InputDecoration(hintText: '英文'), onChanged: (_) => setState(() => _dirty = true)),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: TextField(controller: r.zh, decoration: const InputDecoration(hintText: '中文'), onChanged: (_) => setState(() => _dirty = true)),
                ),
                IconButton(
                  tooltip: '删除',
                  icon: const Icon(Icons.delete_outline, size: 20),
                  onPressed: () => setState(() {
                    _rows.remove(r);
                    _dirty = true;
                  }),
                ),
              ],
            ),
          ),
      ],
    );
  }
}
