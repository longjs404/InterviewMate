import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/settings.dart';
import '../../core/util.dart';
import '../common.dart';

/// 设置表单：绑定到草稿（Settings.memory），改动后调用 onChanged，保存时统一写回。
class Draft extends ChangeNotifier {
  Draft(Settings src) : s = Settings.memory(mobile: src.mobile) {
    s.data = asMap(deepCopy(src.data));
  }

  final Settings s;
  bool dirty = false;

  /// 撤销修改时加一，界面据此重建全部输入框。
  int gen = 0;

  void set(String key, Object? v) {
    s.set(key, v);
    dirty = true;
    notifyListeners();
  }

  void reset(Settings src) {
    s.data = asMap(deepCopy(src.data));
    dirty = false;
    gen++;
    notifyListeners();
  }
}

/// 一行：左边标签（和说明），右边控件。窄屏时上下排。
class FieldRow extends StatelessWidget {
  const FieldRow({super.key, required this.label, this.help, required this.child, this.labelWidth = 210});

  final String label;
  final String? help;
  final Widget child;
  final double labelWidth;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, c) {
      final narrow = c.maxWidth < 560;
      final lab = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(label, style: const TextStyle(fontSize: 14)),
          if (help != null) Padding(padding: const EdgeInsets.only(top: 2), child: Hint(help!)),
        ],
      );
      if (narrow) {
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [lab, const SizedBox(height: 6), child]),
        );
      }
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [SizedBox(width: labelWidth, child: lab), const SizedBox(width: 12), Expanded(child: child)],
        ),
      );
    },
  );
}

class SwitchField extends StatelessWidget {
  const SwitchField(this.d, this.k, this.label, {super.key, this.help, this.def = false});

  final Draft d;
  final String k;
  final String label;
  final String? help;
  final bool def;

  @override
  Widget build(BuildContext context) => SwitchListTile(
    contentPadding: EdgeInsets.zero,
    dense: true,
    title: Text(label, style: const TextStyle(fontSize: 14)),
    subtitle: help == null ? null : Hint(help!),
    value: d.s.flag(k, def),
    onChanged: (v) => d.set(k, v),
  );
}

class ChoiceField extends StatelessWidget {
  const ChoiceField(this.d, this.k, this.label, this.options, {super.key, this.help, this.def = ''});

  final Draft d;
  final String k;
  final String label;
  final Map<String, String> options;
  final String? help;
  final String def;

  @override
  Widget build(BuildContext context) {
    final cur = d.s.str(k, def);
    final opts = {...options};
    if (!opts.containsKey(cur)) opts[cur] = cur.isEmpty ? '（未选择）' : cur;
    return FieldRow(
      label: label,
      help: help,
      child: DropdownButtonFormField<String>(
        initialValue: cur,
        isExpanded: true,
        items: [for (final e in opts.entries) DropdownMenuItem(value: e.key, child: Text(e.value, overflow: TextOverflow.ellipsis))],
        onChanged: (v) {
          if (v != null) d.set(k, v);
        },
      ),
    );
  }
}

class IntChoiceField extends StatelessWidget {
  const IntChoiceField(this.d, this.k, this.label, this.options, {super.key, this.help});

  final Draft d;
  final String k;
  final String label;
  final Map<int, String> options;
  final String? help;

  @override
  Widget build(BuildContext context) {
    var cur = d.s.integer(k);
    if (!options.containsKey(cur)) cur = options.keys.first;
    return FieldRow(
      label: label,
      help: help,
      child: DropdownButtonFormField<int>(
        initialValue: cur,
        isExpanded: true,
        items: [for (final e in options.entries) DropdownMenuItem(value: e.key, child: Text(e.value, overflow: TextOverflow.ellipsis))],
        onChanged: (v) {
          if (v != null) d.set(k, v);
        },
      ),
    );
  }
}

/// 文本框（失焦或回车时写入草稿）。
class TextSetting extends StatefulWidget {
  const TextSetting(this.d, this.k, this.label, {super.key, this.help, this.hint, this.password = false, this.lines = 1, this.trailing});

  final Draft d;
  final String k;
  final String label;
  final String? help;
  final String? hint;
  final bool password;
  final int lines;
  final Widget? trailing;

  @override
  State<TextSetting> createState() => _TextSettingState();
}

class _TextSettingState extends State<TextSetting> {
  late final TextEditingController _c = TextEditingController(text: widget.d.s.str(widget.k));
  bool _hide = true;

  @override
  void didUpdateWidget(TextSetting old) {
    super.didUpdateWidget(old);
    final v = widget.d.s.str(widget.k);
    if (v != _c.text && !widget.d.dirty) _c.text = v;
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FieldRow(
    label: widget.label,
    help: widget.help,
    child: Row(
      children: [
        Expanded(
          child: TextField(
            controller: _c,
            obscureText: widget.password && _hide,
            minLines: widget.lines > 1 ? 2 : 1,
            maxLines: widget.lines,
            decoration: InputDecoration(
              hintText: widget.hint,
              suffixIcon: widget.password
                  ? IconButton(
                      icon: Icon(_hide ? Icons.visibility_outlined : Icons.visibility_off_outlined, size: 18),
                      onPressed: () => setState(() => _hide = !_hide),
                    )
                  : null,
            ),
            onChanged: (v) => widget.d.set(widget.k, widget.lines > 1 ? v : v.trim()),
          ),
        ),
        if (widget.trailing != null) ...[const SizedBox(width: 8), widget.trailing!],
      ],
    ),
  );
}

/// 数字输入（带上下限）。
class NumberSetting extends StatefulWidget {
  const NumberSetting(this.d, this.k, this.label, {super.key, this.help, required this.min, required this.max, this.decimals = 0, this.suffix});

  final Draft d;
  final String k;
  final String label;
  final String? help;
  final double min;
  final double max;
  final int decimals;
  final String? suffix;

  @override
  State<NumberSetting> createState() => _NumberSettingState();
}

class _NumberSettingState extends State<NumberSetting> {
  late final TextEditingController _c = TextEditingController(text: _fmt(widget.d.s.number(widget.k)));
  String? _err;

  String _fmt(double v) => widget.decimals == 0 ? v.round().toString() : v.toStringAsFixed(widget.decimals);

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  void _apply(String t) {
    final v = double.tryParse(t.trim());
    if (v == null || v < widget.min || v > widget.max) {
      setState(() => _err = '${_fmt(widget.min)} ~ ${_fmt(widget.max)}');
      return;
    }
    setState(() => _err = null);
    widget.d.set(widget.k, widget.decimals == 0 ? v.round() : double.parse(v.toStringAsFixed(widget.decimals)));
  }

  void _step(int dir) {
    final stepSize = widget.decimals == 0 ? 1.0 : (widget.decimals == 1 ? 0.1 : 0.05);
    final cur = double.tryParse(_c.text) ?? widget.d.s.number(widget.k);
    final v = (cur + dir * stepSize).clamp(widget.min, widget.max).toDouble();
    _c.text = _fmt(v);
    _apply(_c.text);
  }

  @override
  Widget build(BuildContext context) => FieldRow(
    label: widget.label,
    help: widget.help,
    child: Row(
      children: [
        SizedBox(
          width: 120,
          child: TextField(
            controller: _c,
            keyboardType: const TextInputType.numberWithOptions(decimal: true, signed: true),
            inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[-0-9.]'))],
            decoration: InputDecoration(errorText: _err, suffixText: widget.suffix),
            onChanged: _apply,
          ),
        ),
        IconButton(visualDensity: VisualDensity.compact, icon: const Icon(Icons.remove, size: 18), onPressed: () => _step(-1)),
        IconButton(visualDensity: VisualDensity.compact, icon: const Icon(Icons.add, size: 18), onPressed: () => _step(1)),
      ],
    ),
  );
}

/// 多行文本 ↔ 字符串列表（每行一个）。
class LinesSetting extends StatefulWidget {
  const LinesSetting(this.d, this.k, this.label, {super.key, this.help, this.hint});

  final Draft d;
  final String k;
  final String label;
  final String? help;
  final String? hint;

  @override
  State<LinesSetting> createState() => _LinesSettingState();
}

class _LinesSettingState extends State<LinesSetting> {
  late final TextEditingController _c = TextEditingController(text: widget.d.s.strings(widget.k).join('\n'));

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FieldRow(
    label: widget.label,
    help: widget.help,
    child: TextField(
      controller: _c,
      minLines: 3,
      maxLines: 6,
      decoration: InputDecoration(hintText: widget.hint),
      onChanged: (v) => widget.d.set(widget.k, [for (final l in v.split('\n')) if (l.trim().isNotEmpty) l.trim()]),
    ),
  );
}

class GroupTitle extends StatelessWidget {
  const GroupTitle(this.text, {super.key, this.top = 14});

  final String text;
  final double top;

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.only(top: top, bottom: 4),
    child: Text(text, style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14.5, color: Theme.of(context).colorScheme.primary)),
  );
}
