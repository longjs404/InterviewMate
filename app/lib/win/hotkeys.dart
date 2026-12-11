/// 快捷键字符串解析：'Ctrl+Alt+T' → (修饰键, 虚拟键码)，与原版相同的写法。
const modAlt = 0x1, modControl = 0x2, modShift = 0x4, modWin = 0x8;

const _vk = <String, int>{
  'SPACE': 0x20, 'PGUP': 0x21, 'PAGEUP': 0x21, 'PRIOR': 0x21, 'PGDOWN': 0x22, 'PGDN': 0x22, 'PAGEDOWN': 0x22,
  'NEXT': 0x22, 'END': 0x23, 'HOME': 0x24, 'LEFT': 0x25, 'UP': 0x26, 'RIGHT': 0x27, 'DOWN': 0x28,
  'INS': 0x2D, 'INSERT': 0x2D, 'DEL': 0x2E, 'DELETE': 0x2E, 'RETURN': 0x0D, 'ENTER': 0x0D, 'ESC': 0x1B,
  'ESCAPE': 0x1B, 'TAB': 0x09, 'BACKSPACE': 0x08, '`': 0xC0, '-': 0xBD, '=': 0xBB, '[': 0xDB, ']': 0xDD,
  '\\': 0xDC, ';': 0xBA, "'": 0xDE, ',': 0xBC, '.': 0xBE, '/': 0xBF,
};
const _mods = {'CTRL': modControl, 'CONTROL': modControl, 'ALT': modAlt, 'SHIFT': modShift, 'WIN': modWin, 'META': modWin};

/// 常见软件的全局快捷键（RegisterHotKey 不一定能检测到，用于额外提醒）。
const knownShortcuts = <String, String>{
  'CTRL+ALT+A': 'QQ 截图',
  'ALT+A': '微信截图 / Zoom 静音',
  'CTRL+ALT+Z': 'QQ 提取消息',
  'CTRL+ALT+UP': '部分 Intel 显卡驱动：旋转屏幕',
  'CTRL+ALT+DOWN': '部分 Intel 显卡驱动：旋转屏幕',
  'CTRL+ALT+LEFT': '部分 Intel 显卡驱动：旋转屏幕',
  'CTRL+ALT+RIGHT': '部分 Intel 显卡驱动：旋转屏幕',
  'CTRL+ALT+DEL': '系统保留',
  'CTRL+SHIFT+ESC': '任务管理器',
  'ALT+V': 'Zoom 开关视频', 'ALT+S': 'Zoom 共享屏幕', 'ALT+R': 'Zoom 录制', 'ALT+H': 'Zoom 聊天',
  'ALT+U': 'Zoom 参会者', 'ALT+Y': 'Zoom 举手', 'ALT+F': 'Zoom 全屏', 'ALT+SHIFT+T': 'Zoom 截图',
  'CTRL+SPACE': '输入法切换', 'CTRL+SHIFT': '输入法切换',
};

List<String> _parts(String spec) => spec.replaceAll(' ', '').split('+').where((p) => p.isNotEmpty).toList();

String normalizeHotkey(String spec) {
  var parts = _parts(spec);
  if (spec.endsWith('++')) parts = [...parts, '+'];
  if (parts.isEmpty) return '';
  const order = ['CTRL', 'ALT', 'SHIFT', 'WIN'];
  final mods = {
    for (final m in parts.sublist(0, parts.length - 1))
      m.toUpperCase() == 'CONTROL' ? 'CTRL' : (m.toUpperCase() == 'META' ? 'WIN' : m.toUpperCase()),
  }.toList()
    ..sort((a, b) => (order.contains(a) ? order.indexOf(a) : 9).compareTo(order.contains(b) ? order.indexOf(b) : 9));
  return [...mods, parts.last.toUpperCase()].join('+');
}

/// 解析失败抛 FormatException（消息给用户看）。
(int, int) parseHotkey(String spec) {
  if (spec.trim().isEmpty) throw const FormatException('空快捷键');
  final parts = _parts(spec);
  if (parts.length < 2) throw const FormatException('快捷键至少需要一个修饰键（Ctrl/Alt/Shift/Win）');
  var mods = 0;
  for (final m in parts.sublist(0, parts.length - 1)) {
    final v = _mods[m.toUpperCase()];
    if (v == null) throw FormatException('未知修饰键：$m');
    mods |= v;
  }
  final key = parts.last.toUpperCase();
  int vk;
  if (key.length == 1 && RegExp(r'[A-Z0-9]').hasMatch(key)) {
    vk = key.codeUnitAt(0);
  } else if (_vk.containsKey(key)) {
    vk = _vk[key]!;
  } else if (RegExp(r'^F([1-9]|1[0-9]|2[0-4])$').hasMatch(key)) {
    vk = 0x70 + int.parse(key.substring(1)) - 1;
  } else {
    throw FormatException('未知按键：${parts.last}');
  }
  return (mods, vk);
}
