import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/settings.dart';
import '../../win/desktop_shell.dart';
import '../../win/hotkeys.dart';
import '../common.dart';
import 'fields.dart';

/// 快捷键：点按钮后按下新组合键；显示冲突检测结果。
class HotkeySection extends StatefulWidget {
  const HotkeySection(this.d, {super.key, this.shell, required this.saved});

  final Draft d;
  final DesktopShell? shell;

  /// 已保存的设置（判断哪些快捷键是本程序正在用的）。
  final Settings saved;

  @override
  State<HotkeySection> createState() => _HotkeySectionState();
}

class _HotkeySectionState extends State<HotkeySection> {
  Draft get d => widget.d;

  (String, Color) _status(String action, Map<String, List<String>> seen) {
    final spec = d.s.str('hotkeys.$action').trim();
    if (spec.isEmpty) return ('未设置', AppColors.muted);
    try {
      parseHotkey(spec);
    } on FormatException catch (e) {
      return (e.message, AppColors.danger);
    }
    final norm = normalizeHotkey(spec);
    if ((seen[norm]?.length ?? 0) > 1) return ('与本程序其他功能重复', AppColors.danger);
    final known = knownShortcuts[norm];
    final savedSpec = widget.saved.str('hotkeys.$action').trim();
    final shell = widget.shell;
    if (shell == null) return known == null ? ('', AppColors.muted) : ('可能与 $known 冲突', AppColors.amber);
    if (normalizeHotkey(savedSpec) != norm) {
      return (known == null ? '保存后生效' : '保存后生效；可能与 $known 冲突', known == null ? AppColors.primary : AppColors.amber);
    }
    final st = shell.hotkeyStatus[action] ?? '';
    if (st.isNotEmpty) return (st, AppColors.danger);
    if (known != null) return ('已注册，但可能与 $known 冲突', AppColors.amber);
    return ('可用', AppColors.ok);
  }

  Future<void> _record(String action) async {
    final shell = widget.shell;
    shell?.native.hotkeyUnregisterAll();
    try {
      final r = await showDialog<String>(context: context, builder: (_) => _RecordDialog(title: actionNames[action] ?? action));
      if (r != null) d.set('hotkeys.$action', r);
    } finally {
      shell?.registerHotkeys();
    }
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final seen = <String, List<String>>{};
    for (final a in actionNames.keys) {
      final s = d.s.str('hotkeys.$a').trim();
      if (s.isNotEmpty) seen.putIfAbsent(normalizeHotkey(s), () => []).add(a);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Hint('点快捷键按钮后按下新的组合键（至少带一个 Ctrl / Alt / Shift / Win）。绿色可用，橙色可能与常见软件冲突，红色已被占用或重复。'),
        const SizedBox(height: 8),
        for (final e in actionNames.entries)
          Builder(
            builder: (context) {
              final (text, color) = _status(e.key, seen);
              final spec = d.s.str('hotkeys.${e.key}');
              return Padding(
                padding: const EdgeInsets.symmetric(vertical: 3),
                child: Row(
                  children: [
                    SizedBox(width: 250, child: Text(e.value)),
                    SizedBox(
                      width: 170,
                      child: OutlinedButton(
                        onPressed: () => _record(e.key),
                        child: Text(spec.isEmpty ? '点此设置' : spec, style: const TextStyle(fontFamily: 'Consolas', fontFamilyFallback: ['monospace'])),
                      ),
                    ),
                    IconButton(
                      tooltip: '清除',
                      icon: const Icon(Icons.close, size: 16),
                      onPressed: spec.isEmpty ? null : () => setState(() => d.set('hotkeys.${e.key}', '')),
                    ),
                    Expanded(child: Text(text, style: TextStyle(color: color, fontSize: 13))),
                  ],
                ),
              );
            },
          ),
        const SizedBox(height: 8),
        Row(
          children: [
            OutlinedButton.icon(
              onPressed: () {
                final defs = defaultSettings()['hotkeys'] as Map<String, dynamic>;
                for (final e in defs.entries) {
                  d.set('hotkeys.${e.key}', e.value);
                }
                setState(() {});
              },
              icon: const Icon(Icons.restore, size: 18),
              label: const Text('恢复默认快捷键'),
            ),
          ],
        ),
      ],
    );
  }
}

class _RecordDialog extends StatefulWidget {
  const _RecordDialog({required this.title});

  final String title;

  @override
  State<_RecordDialog> createState() => _RecordDialogState();
}

class _RecordDialogState extends State<_RecordDialog> {
  final _focus = FocusNode();
  String _hint = '请按下组合键…';

  static final _names = <LogicalKeyboardKey, String>{
    LogicalKeyboardKey.space: 'Space',
    LogicalKeyboardKey.pageUp: 'PgUp',
    LogicalKeyboardKey.pageDown: 'PgDown',
    LogicalKeyboardKey.home: 'Home',
    LogicalKeyboardKey.end: 'End',
    LogicalKeyboardKey.insert: 'Insert',
    LogicalKeyboardKey.delete: 'Delete',
    LogicalKeyboardKey.arrowUp: 'Up',
    LogicalKeyboardKey.arrowDown: 'Down',
    LogicalKeyboardKey.arrowLeft: 'Left',
    LogicalKeyboardKey.arrowRight: 'Right',
    LogicalKeyboardKey.enter: 'Enter',
    LogicalKeyboardKey.tab: 'Tab',
    LogicalKeyboardKey.backspace: 'Backspace',
    LogicalKeyboardKey.minus: '-',
    LogicalKeyboardKey.equal: '=',
    LogicalKeyboardKey.bracketLeft: '[',
    LogicalKeyboardKey.bracketRight: ']',
    LogicalKeyboardKey.backslash: '\\',
    LogicalKeyboardKey.semicolon: ';',
    LogicalKeyboardKey.quote: "'",
    LogicalKeyboardKey.comma: ',',
    LogicalKeyboardKey.period: '.',
    LogicalKeyboardKey.slash: '/',
    LogicalKeyboardKey.backquote: '`',
  };

  static final _modifierKeys = {
    LogicalKeyboardKey.controlLeft, LogicalKeyboardKey.controlRight, LogicalKeyboardKey.altLeft, LogicalKeyboardKey.altRight,
    LogicalKeyboardKey.shiftLeft, LogicalKeyboardKey.shiftRight, LogicalKeyboardKey.metaLeft, LogicalKeyboardKey.metaRight,
    LogicalKeyboardKey.control, LogicalKeyboardKey.alt, LogicalKeyboardKey.shift, LogicalKeyboardKey.meta,
  };

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  KeyEventResult _onKey(FocusNode _, KeyEvent ev) {
    if (ev is! KeyDownEvent) return KeyEventResult.handled;
    final k = ev.logicalKey;
    if (k == LogicalKeyboardKey.escape) {
      Navigator.pop(context);
      return KeyEventResult.handled;
    }
    if (_modifierKeys.contains(k)) return KeyEventResult.handled;
    final hw = HardwareKeyboard.instance;
    final mods = [if (hw.isControlPressed) 'Ctrl', if (hw.isAltPressed) 'Alt', if (hw.isShiftPressed) 'Shift', if (hw.isMetaPressed) 'Win'];
    String? name = _names[k];
    final label = k.keyLabel.toUpperCase();
    if (name == null && RegExp(r'^[A-Z0-9]$').hasMatch(label)) name = label;
    if (name == null && RegExp(r'^F([1-9]|1[0-9]|2[0-4])$').hasMatch(label)) name = label;
    if (name == null) {
      setState(() => _hint = '不支持这个按键：${k.keyLabel}');
      return KeyEventResult.handled;
    }
    if (mods.isEmpty) {
      setState(() => _hint = '需要同时按住 Ctrl / Alt / Shift / Win 之一');
      return KeyEventResult.handled;
    }
    Navigator.pop(context, [...mods, name].join('+'));
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text('设置快捷键：${widget.title}'),
    content: Focus(
      focusNode: _focus,
      autofocus: true,
      onKeyEvent: _onKey,
      child: SizedBox(width: 380, height: 70, child: Center(child: Text(_hint, style: const TextStyle(fontSize: 16)))),
    ),
    actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('取消（Esc）'))],
  );
}
