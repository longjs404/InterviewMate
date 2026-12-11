import 'package:material_ui/material_ui.dart';

import 'panels.dart';

/// 用普通 Flutter 组件显示面板内容（手机各页、电脑“实时”页）。可以上下滑动查看。
class PanelView extends StatefulWidget {
  const PanelView(this.content, {super.key, this.padding = const EdgeInsets.fromLTRB(14, 8, 14, 12), this.bottomAligned = false});

  final PanelContent content;
  final EdgeInsets padding;

  /// 内容少时贴底显示（字幕效果）。
  final bool bottomAligned;

  @override
  State<PanelView> createState() => _PanelViewState();
}

class _PanelViewState extends State<PanelView> {
  final _scroll = ScrollController();
  final _anchorKey = GlobalKey();
  String _lastAnchor = '';
  String _lastTop = '';

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  Widget _block(PanelBlock b, {Key? key}) {
    Widget t = Text.rich(b.span, textAlign: b.align, key: key);
    if (b.align == TextAlign.center) t = SizedBox(width: double.infinity, child: t);
    if (b.background != null) {
      t = DecoratedBox(
        decoration: BoxDecoration(color: b.background, borderRadius: BorderRadius.circular(6)),
        child: Padding(padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2), child: t),
      );
    }
    return Padding(padding: EdgeInsets.only(top: b.gap, left: b.indent), child: t);
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.content;
    final blocks = c.blocks;
    if (c.scroll == PanelScroll.bottom) {
      // 倒序列表：最新的内容始终在底部可见
      final rev = blocks.reversed.toList();
      return ListView.builder(
        controller: _scroll,
        reverse: true,
        padding: widget.padding,
        itemCount: rev.length,
        itemBuilder: (_, i) => _block(rev[i]),
      );
    }
    if (c.scroll == PanelScroll.anchor) {
      final anchorText = blocks.where((b) => b.anchor).map((b) => b.plain).join();
      if (anchorText != _lastAnchor) {
        _lastAnchor = anchorText;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          final ctx = _anchorKey.currentContext;
          if (ctx != null) Scrollable.ensureVisible(ctx, alignment: 0.2, duration: const Duration(milliseconds: 200));
        });
      }
    } else {
      // 新的回答或提示出来时回到顶部
      final top = '${c.status?.toPlainText() ?? ''}|${blocks.isEmpty ? '' : blocks.first.plain}';
      if (top != _lastTop) {
        _lastTop = top;
        if (_scroll.hasClients) _scroll.jumpTo(0);
      }
    }
    return SingleChildScrollView(
      controller: _scroll,
      padding: widget.padding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [for (final b in blocks) _block(b, key: b.anchor ? _anchorKey : null)],
      ),
    );
  }
}

/// 深色面板外框：● 标题 …… 状态。电脑“实时”页四宫格用。
class DarkPanel extends StatelessWidget {
  const DarkPanel(this.content, {super.key, this.actions = const []});

  final PanelContent content;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) => Container(
    decoration: BoxDecoration(color: PanelColors.background, borderRadius: BorderRadius.circular(12)),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 8, 10, 2),
          child: Row(
            children: [
              Text('● ', style: TextStyle(color: content.accent, fontSize: 12)),
              Text(content.title, style: const TextStyle(color: PanelColors.title, fontWeight: FontWeight.w700, fontSize: 13)),
              const SizedBox(width: 10),
              Expanded(
                child: content.status == null
                    ? const SizedBox()
                    : Text.rich(content.status!, maxLines: 1, overflow: TextOverflow.ellipsis, textAlign: TextAlign.right),
              ),
              ...actions,
            ],
          ),
        ),
        Expanded(child: PanelView(content)),
      ],
    ),
  );
}
