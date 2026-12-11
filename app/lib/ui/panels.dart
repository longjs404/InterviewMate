import 'package:flutter/painting.dart';

import '../core/glossary.dart';
import '../core/live_state.dart';
import '../core/settings.dart';
import '../core/util.dart';

/// 浮窗和手机页面共用的配色（沿用原版）。
class PanelColors {
  static const en = Color(0xFFF9FAFB);
  static const zh = Color(0xFFFCD34D);
  static const live = Color(0xFF9CA3AF);
  static const me = Color(0xFF93C5FD);
  static const dim = Color(0xFF9CA3AF);
  static const head = Color(0xFF5EEAD4);
  static const num = Color(0xFFFFFFFF);
  static const warn = Color(0xFFFDBA74);
  static const term = Color(0xFF7DD3FC);
  static const open = Color(0xFFE5E7EB);
  static const error = Color(0xFFFCA5A5);
  static const placeholder = Color(0xFF6B7280);
  static const selected = Color(0xFF5C4A12);
  static const chipOther = Color(0xFF0F766E);
  static const chipMe = Color(0xFF1D4ED8);
  static const amber = Color(0xFFFBBF24);
  static const good = Color(0xFF4ADE80);
  static const title = Color(0xFFE5E7EB);
  static const chip = Color(0xFF3B4252);
  static const chipText = Color(0xFFF3F4F6);
  static const background = Color(0xFF0F121A);
}

const panelKeys = ['translation', 'history', 'answer', 'assistant'];

const panelTitles = {'translation': '实时翻译', 'history': '对话记录', 'answer': 'AI 回答', 'assistant': '表达助手'};

const panelAccent = {
  'translation': Color(0xFFF59E0B),
  'history': Color(0xFF14B8A6),
  'answer': Color(0xFF60A5FA),
  'assistant': Color(0xFFA78BFA),
};

/// 每个浮窗标题下显示的快捷键。
const panelHotkeys = {
  'translation': [('toggle_translation', '隐藏'), ('font_bigger', '放大'), ('font_smaller', '缩小')],
  'history': [('toggle_history', '隐藏'), ('history_prev', '回溯'), ('history_next', '下一个')],
  'answer': [('ai_answer_now', '回答'), ('toggle_auto_answer', '自动开关'), ('toggle_answer', '隐藏')],
  'assistant': [('assistant_input', '中译英'), ('assistant_help_now', '求助'), ('quick_phrases', '应急'), ('toggle_assistant', '隐藏')],
};

/// 设置里的字号沿用原版的“磅”，画的时候换成像素（96 dpi 下 1 磅 = 4/3 像素）。
double pt(num v) => v * 4 / 3;

enum PanelScroll { top, bottom, anchor }

/// 一段文字（一行原文、一行译文、一条要点……）。
class PanelBlock {
  const PanelBlock(this.span, {this.align = TextAlign.left, this.indent = 0, this.gap = 0, this.background, this.anchor = false});

  final InlineSpan span;
  final TextAlign align;

  /// 左缩进（像素）。
  final double indent;

  /// 和上一段的间距（像素）。
  final double gap;

  /// 整段底色（对话记录里回溯选中的问题）。
  final Color? background;

  /// 滚动定位到这一段（回溯选中）。
  final bool anchor;

  String get plain => span.toPlainText();
}

/// 一个浮窗或手机页面的内容。
class PanelContent {
  const PanelContent({required this.key, required this.title, this.status, this.blocks = const [], this.scroll = PanelScroll.bottom});

  final String key;
  final String title;

  /// 标题栏右侧的状态（回答进度、语速等）。
  final InlineSpan? status;
  final List<PanelBlock> blocks;
  final PanelScroll scroll;

  Color get accent => panelAccent[key] ?? PanelColors.dim;

  /// 内容签名：没变就不重画。
  String get signature => '$key|$title|${status?.toPlainText() ?? ''}|${blocks.map((b) => '${b.plain}#${b.background?.toARGB32()}#${b.indent}').join('\n')}';
}

/// 把实时状态（LiveState）排版成浮窗内容。电脑浮窗、电脑预览、手机各页共用。
class PanelBuilder {
  PanelBuilder(this.settings, this.state, {Glossary? glossary, this.fontScale = 1.0, this.fontFamily, this.otherName})
    : glossary = glossary ?? Glossary();

  final Settings settings;
  final LiveState state;
  final Glossary glossary;

  /// 手机上整体放大缩小。
  final double fontScale;
  final String? fontFamily;

  /// 对方的称呼；留空按模式（面试官 / 发言人）。手机同传用“对方”。
  final String? otherName;

  static const fallbackFonts = ['Microsoft YaHei UI', 'Microsoft YaHei', 'Segoe UI', 'PingFang SC', 'Noto Sans CJK SC', 'Noto Sans SC', 'WenQuanYi Zen Hei', 'sans-serif'];

  String get _family => fontFamily ?? settings.str('display.font_family', 'Microsoft YaHei UI');

  bool get meeting => state.mode == 'meeting';

  TextStyle style(double sizePt, Color color, {bool bold = false, bool italic = false, Color? background}) => TextStyle(
    fontFamily: _family,
    fontFamilyFallback: fallbackFonts,
    fontSize: pt(sizePt) * fontScale,
    color: color,
    fontWeight: bold ? FontWeight.w700 : FontWeight.w400,
    fontStyle: italic ? FontStyle.italic : FontStyle.normal,
    height: 1.3,
    background: background == null ? null : (Paint()..color = background),
  );

  double get _fe => settings.number('display.translation_font_en', 17);

  double get _fz => settings.number('display.translation_font_zh', 20);

  double get _side => settings.number('display.side_font', 12);

  double get _assist => settings.number('display.assistant_font', 14);

  String get otherLabel => otherName ?? (meeting ? '发言人' : '面试官');

  PanelContent build(String key) => switch (key) {
    'translation' => translation(),
    'history' => history(),
    'answer' => answer(),
    _ => assistant(),
  };

  // ---------------------------------------------------------------- 术语高亮
  InlineSpan highlighted(String text, TextStyle base) {
    if (!settings.flag('translation.term_highlight', true) || glossary.isEmpty) return TextSpan(text: text, style: base);
    final spans = glossary.spans(text);
    if (spans.isEmpty) return TextSpan(text: text, style: base);
    final gloss = settings.flag('translation.term_gloss');
    final out = <InlineSpan>[];
    var pos = 0;
    for (final (s, e, zh) in spans) {
      if (s > pos) out.add(TextSpan(text: text.substring(pos, s)));
      out.add(TextSpan(text: text.substring(s, e), style: base.copyWith(color: PanelColors.term)));
      if (gloss && zh.isNotEmpty) {
        out.add(TextSpan(text: '($zh)', style: base.copyWith(color: PanelColors.dim, fontSize: (base.fontSize ?? 16) * 0.72, fontStyle: FontStyle.normal)));
      }
      pos = e;
    }
    if (pos < text.length) out.add(TextSpan(text: text.substring(pos)));
    return TextSpan(style: base, children: out);
  }

  // ---------------------------------------------------------------- 翻译框
  /// 最近几句对方的话：原文（未说完时灰色斜体）+ 译文（黄色；只有实时译文时灰色）；我正在说的话显示在最后。
  PanelContent translation({int? lines, bool center = true, bool showMe = true, bool? showSource}) {
    final n = lines ?? settings.integer('display.translation_lines', 2);
    var mode = settings.str('translation.display_mode', 'bilingual');
    if (showSource == false && mode == 'bilingual') mode = 'zh';
    final align = center ? TextAlign.center : TextAlign.left;
    final others = [for (final e in state.entries) if (e.speaker == Speaker.other && e.text.isNotEmpty) e];
    final shown = others.sublist(others.length > n ? others.length - n : 0);
    final blocks = <PanelBlock>[];
    for (final e in shown) {
      final first = blocks.isEmpty;
      if (mode == 'bilingual' || mode == 'en') {
        final st = e.isFinal ? style(_fe, PanelColors.en) : style(_fe, PanelColors.dim, italic: true);
        blocks.add(PanelBlock(highlighted(e.text, st), align: align, gap: first ? 0 : 8));
      }
      if (mode == 'bilingual' || mode == 'zh') {
        final tr = e.trans.isNotEmpty ? e.trans : e.transLive;
        if (tr.isNotEmpty) {
          final color = e.trans.isNotEmpty ? PanelColors.zh : PanelColors.live;
          blocks.add(PanelBlock(TextSpan(text: tr, style: style(_fz, color)), align: align, gap: blocks.isEmpty ? 0 : 2));
        }
      }
    }
    Entry? openMe;
    for (final e in state.entries.reversed) {
      if (e.speaker == Speaker.me) {
        if (!e.isFinal && e.text.isNotEmpty) openMe = e;
        break;
      }
    }
    if (openMe != null && showMe) {
      final fs = (_fe - 4).clamp(10, 99).toDouble();
      blocks.add(PanelBlock(TextSpan(text: '我：${openMe.text}', style: style(fs, PanelColors.me)), align: align, gap: 6));
    }
    if (blocks.isEmpty) {
      final hint = state.running
          ? '正在听…对方说话后这里显示原文和译文。'
          : (meeting ? '点“开始”后，这里显示发言人说的话和译文。' : '点“开始”后，这里显示面试官说的话和译文。');
      blocks.add(PanelBlock(TextSpan(text: hint, style: style(_side, PanelColors.placeholder)), align: align));
    }
    return PanelContent(key: 'translation', title: panelTitles['translation']!, blocks: blocks, scroll: PanelScroll.bottom);
  }

  // ---------------------------------------------------------------- 对话记录
  PanelContent history({int? maxEntries}) {
    final m = maxEntries ?? settings.integer('display.history_max_entries', 80);
    final fs = _side;
    final es = state.entries.sublist(state.entries.length > m ? state.entries.length - m : 0);
    final sel = state.selectedIds;
    final blocks = <PanelBlock>[];
    var anchored = false;
    for (final e in es) {
      if (e.text.isEmpty) continue;
      final other = e.speaker == Speaker.other;
      final who = other ? otherLabel : '我';
      final selected = sel.contains(e.id);
      final anchor = selected && !anchored;
      if (anchor) anchored = true;
      final small = (fs - 3).clamp(7, 99).toDouble();
      final color = other ? PanelColors.en : PanelColors.me;
      final textStyle = e.isFinal ? style(fs, color) : style(fs, color, italic: true);
      final tr = e.trans.isNotEmpty ? e.trans : e.transLive;
      blocks.add(
        PanelBlock(
          TextSpan(
            children: [
              TextSpan(text: ' $who ', style: style(small, const Color(0xFFFFFFFF), background: other ? PanelColors.chipOther : PanelColors.chipMe)),
              TextSpan(text: '  ${fmtTs(e.t0)}', style: style(small, PanelColors.dim)),
              const TextSpan(text: '\n'),
              highlighted(e.text, textStyle),
              if (tr.isNotEmpty) TextSpan(text: '\n$tr', style: style(fs, e.trans.isNotEmpty ? PanelColors.zh : PanelColors.live)),
            ],
          ),
          gap: blocks.isEmpty ? 0 : 7,
          background: selected ? PanelColors.selected : null,
          anchor: anchor,
        ),
      );
    }
    if (blocks.isEmpty) {
      blocks.add(PanelBlock(TextSpan(text: '对话会按时间顺序记在这里。', style: style(fs, PanelColors.placeholder))));
    }
    return PanelContent(key: 'history', title: panelTitles['history']!, blocks: blocks, scroll: anchored ? PanelScroll.anchor : PanelScroll.bottom);
  }

  // ---------------------------------------------------------------- AI 回答
  PanelContent answer() {
    final fs = _side;
    final err = state.answerStatus == '错误';
    final st = [state.info, state.answerStatus].where((s) => s.isNotEmpty).join(' · ');
    final blocks = state.answerText.trim().isEmpty
        ? [
            PanelBlock(
              TextSpan(
                text: meeting ? '其他人发言后，这里会给出建议的回应要点。' : '面试官问完问题后，这里会自动给出回答要点。',
                style: style(fs, PanelColors.placeholder),
              ),
            ),
          ]
        : formatPoints(state.answerText, fs);
    return PanelContent(
      key: 'answer',
      title: panelTitles['answer']!,
      status: st.isEmpty ? null : TextSpan(text: st, style: style(9, err ? PanelColors.error : PanelColors.dim)),
      blocks: blocks,
      scroll: PanelScroll.top,
    );
  }

  // ---------------------------------------------------------------- 表达助手
  PanelContent assistant({bool usage = true}) {
    final fs = _assist;
    final parts = <InlineSpan>[];
    if (state.hintTitle.isNotEmpty) {
      parts.add(TextSpan(text: state.hintTitle, style: style(9, state.hintTitle == '错误' ? PanelColors.error : PanelColors.dim)));
    }
    final pace = state.paceWpm;
    if (pace != null && otherName == null) {
      final hi = settings.integer('features.pace_warn_high', 170), lo = settings.integer('features.pace_warn_low', 90);
      final ok = pace >= lo && pace <= hi;
      final tip = pace > hi ? '（偏快，放慢一点）' : (pace < lo ? '（偏慢）' : '');
      if (parts.isNotEmpty) parts.add(TextSpan(text: '  ·  ', style: style(9, PanelColors.dim)));
      parts.add(TextSpan(text: '语速 $pace 词/分$tip', style: style(9, ok ? PanelColors.good : PanelColors.amber)));
    }
    var text = state.hintText;
    if (text.trim().isEmpty && usage) {
      String hk(String a) => settings.str('hotkeys.$a');
      text = '【使用方法】\n'
          '1. 解锁时拖动浮窗调整位置和大小，点开始后自动锁定（鼠标穿透）\n'
          '2. ${hk('ai_answer_now')} 让 AI 回答；${hk('history_prev')} 回溯上一个${meeting ? '发言' : '问题'}\n'
          '3. ${hk('assistant_input')} 输入中文求英文；${hk('assistant_help_now')} 卡壳求助；${hk('quick_phrases')} 应急表达';
    }
    return PanelContent(
      key: 'assistant',
      title: panelTitles['assistant']!,
      status: parts.isEmpty ? null : TextSpan(children: parts),
      blocks: text.trim().isEmpty ? const [] : formatPoints(text, fs),
      scroll: PanelScroll.top,
    );
  }

  // ---------------------------------------------------------------- 要点格式
  static final _headRe = RegExp(r'^【(.+?)】(.*)$');
  static final _numRe = RegExp(r'^\d+[.、)]');
  static final _cjkStart = RegExp(r'[一-鿿]');

  /// 模型输出的要点：【标题】、编号英文行、缩进的中文行、• 列表。
  List<PanelBlock> formatPoints(String text, double fs) {
    final out = <PanelBlock>[];
    for (final raw in text.split('\n')) {
      final line = raw.trimRight();
      if (line.trim().isEmpty) continue;
      final s = line.trim().replaceAll('**', '');
      final m = _headRe.firstMatch(s);
      final first = out.isEmpty;
      if (m != null) {
        final head = m.group(1)!, rest = m.group(2)!.trim();
        final hc = (head == '提醒' || head == '错误') ? PanelColors.warn : PanelColors.head;
        out.add(
          PanelBlock(
            TextSpan(
              children: [
                TextSpan(text: '【$head】', style: style(fs - 1, hc, bold: true)),
                TextSpan(text: rest, style: head == '开场' ? style(fs - 1, PanelColors.open, italic: true) : style(fs - 1, PanelColors.zh)),
              ],
            ),
            gap: first ? 0 : 5,
          ),
        );
      } else if (_numRe.hasMatch(s)) {
        out.add(PanelBlock(TextSpan(text: s, style: style(fs + 1, PanelColors.num, bold: true)), gap: first ? 0 : 4));
      } else if (line.startsWith(' ') || line.startsWith('\t') || line.startsWith('　') || _cjkStart.hasMatch(s.length > 6 ? s.substring(0, 6) : s)) {
        out.add(PanelBlock(TextSpan(text: s, style: style(fs, PanelColors.zh)), indent: 16 * fontScale, gap: first ? 0 : 1));
      } else if (s.startsWith('•')) {
        out.add(PanelBlock(TextSpan(text: s, style: style(fs, PanelColors.zh)), gap: first ? 0 : 1));
      } else {
        out.add(PanelBlock(TextSpan(text: s, style: style(fs, PanelColors.en)), gap: first ? 0 : 1));
      }
    }
    return out;
  }

  /// 标题栏下方的快捷键提示：Ctrl+Alt+ [T] 隐藏 [=] 放大 …
  InlineSpan? hotkeyHints(String key) {
    final specs = [
      for (final (a, label) in panelHotkeys[key] ?? const <(String, String)>[])
        if (settings.str('hotkeys.$a').isNotEmpty) (settings.str('hotkeys.$a'), label),
    ];
    if (specs.isEmpty) return null;
    var prefix = '';
    final firstMods = specs.first.$1.split('+')..removeLast();
    if (firstMods.isNotEmpty &&
        specs.every((s) {
          final mods = s.$1.split('+')..removeLast();
          return mods.join('+') == firstMods.join('+');
        })) {
      prefix = '${firstMods.join('+')}+';
    }
    final children = <InlineSpan>[];
    if (prefix.isNotEmpty) children.add(TextSpan(text: '$prefix ', style: style(8.5, PanelColors.dim)));
    for (var i = 0; i < specs.length; i++) {
      final (s, label) = specs[i];
      final k = prefix.isNotEmpty ? s.substring(prefix.length) : s;
      if (i > 0) children.add(TextSpan(text: '   ', style: style(8.5, PanelColors.dim)));
      children.add(TextSpan(text: ' $k ', style: style(8.5, PanelColors.chipText, background: PanelColors.chip)));
      children.add(TextSpan(text: ' $label', style: style(8.5, PanelColors.dim)));
    }
    return TextSpan(children: children);
  }
}
