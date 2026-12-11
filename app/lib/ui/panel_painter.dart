import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';

import 'panels.dart';

/// 浮窗外框的状态。
class PanelChrome {
  const PanelChrome({this.opacity = 0.62, this.locked = true, this.hints, this.fontFamily = 'Microsoft YaHei UI'});

  final double opacity;

  /// 锁定：鼠标穿透，细边框；解锁：琥珀色虚线框，可拖动缩放。
  final bool locked;

  /// 标题下方的快捷键提示（为空不显示）。
  final InlineSpan? hints;
  final String fontFamily;

  String get signature => '$opacity|$locked|${hints?.toPlainText() ?? ''}|$fontFamily';
}

/// 用 Canvas 画浮窗（Windows 分层窗口的像素、设置页预览、测试截图共用）。坐标是逻辑像素。
class PanelPainter {
  static const padL = 14.0, padR = 14.0, padT = 8.0, padB = 10.0, spacing = 4.0;

  static TextStyle _head(String family, Color color, {bool bold = false}) => TextStyle(
    fontFamily: family,
    fontFamilyFallback: PanelBuilder.fallbackFonts,
    fontSize: 12,
    color: color,
    fontWeight: bold ? FontWeight.w700 : FontWeight.w400,
    height: 1.25,
  );

  static void paint(Canvas canvas, Size size, PanelContent c, PanelChrome chrome) {
    final w = size.width, h = size.height;
    final rect = Offset.zero & size;
    final rr = RRect.fromRectAndRadius(rect.deflate(1), const Radius.circular(12));
    canvas.drawRRect(rr, Paint()..color = PanelColors.background.withValues(alpha: chrome.opacity.clamp(0.05, 1.0)));
    if (chrome.locked) {
      canvas.drawRRect(
        rr,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1
          ..color = const Color(0x1CFFFFFF),
      );
    } else {
      _dashed(canvas, rr, const Color(0xE6FBBF24), 2, 8, 4);
    }

    // 标题行：● 标题（解锁时提示可拖动）…… 右侧状态
    final title = TextPainter(
      text: TextSpan(
        children: [
          TextSpan(text: '● ', style: _head(chrome.fontFamily, c.accent)),
          TextSpan(text: c.title, style: _head(chrome.fontFamily, PanelColors.title, bold: true)),
          if (!chrome.locked) TextSpan(text: '  · 拖动移动，拖边缘缩放', style: _head(chrome.fontFamily, PanelColors.amber)),
        ],
      ),
      textDirection: TextDirection.ltr,
      maxLines: 1,
      ellipsis: '…',
    )..layout(maxWidth: math.max(10, w - padL - padR));
    title.paint(canvas, const Offset(padL, padT));
    var y = padT + title.height;
    final statusW = w - padL - padR - title.width - 10;
    if (c.status != null && statusW > 30) {
      final st = TextPainter(text: c.status, textDirection: TextDirection.ltr, maxLines: 1, ellipsis: '…')..layout(maxWidth: statusW);
      st.paint(canvas, Offset(w - padR - st.width, padT + (title.height - st.height) / 2));
    }
    if (chrome.hints != null) {
      final hp = TextPainter(text: chrome.hints, textDirection: TextDirection.ltr, maxLines: 2, ellipsis: '…')
        ..layout(maxWidth: math.max(10, w - padL - padR));
      hp.paint(canvas, Offset(padL, y + 2));
      y += 2 + hp.height;
    }
    y += spacing;

    // 正文
    final bodyW = math.max(20.0, w - padL - padR);
    final bodyTop = y, bodyBottom = h - padB;
    final avail = bodyBottom - bodyTop;
    if (avail > 4 && c.blocks.isNotEmpty) {
      final laid = <(TextPainter, PanelBlock, double)>[];
      var total = 0.0;
      double? anchorY;
      for (final b in c.blocks) {
        final width = math.max(10.0, bodyW - b.indent);
        final tp = TextPainter(text: b.span, textAlign: b.align, textDirection: TextDirection.ltr);
        if (b.align == TextAlign.center) {
          tp.layout(minWidth: width, maxWidth: width);
        } else {
          tp.layout(maxWidth: width);
        }
        total += b.gap;
        if (b.anchor && anchorY == null) anchorY = total;
        laid.add((tp, b, total));
        total += tp.height;
      }
      var offset = 0.0;
      if (total > avail) {
        offset = switch (c.scroll) {
          PanelScroll.top => 0,
          PanelScroll.bottom => total - avail,
          PanelScroll.anchor => ((anchorY ?? total) - 6).clamp(0, total - avail).toDouble(),
        };
      }
      canvas.save();
      canvas.clipRect(Rect.fromLTRB(padL - 4, bodyTop, w - padR + 4, bodyBottom));
      for (final (tp, b, top) in laid) {
        final yy = bodyTop + top - offset;
        if (yy + tp.height < bodyTop || yy > bodyBottom) continue;
        if (b.background != null) {
          canvas.drawRRect(
            RRect.fromRectAndRadius(Rect.fromLTWH(padL - 4 + b.indent, yy - 2, bodyW - b.indent + 8, tp.height + 4), const Radius.circular(4)),
            Paint()..color = b.background!,
          );
        }
        tp.paint(canvas, Offset(padL + b.indent, yy));
      }
      canvas.restore();
    }

    if (!chrome.locked) {
      final grip = TextPainter(text: TextSpan(text: '◢', style: _head(chrome.fontFamily, PanelColors.amber)), textDirection: TextDirection.ltr)..layout();
      grip.paint(canvas, Offset(w - 10 - grip.width, h - 6 - grip.height));
    }
  }

  static void _dashed(Canvas canvas, RRect rr, Color color, double width, double dash, double gap) {
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = width
      ..color = color;
    final path = Path()..addRRect(rr);
    for (final m in path.computeMetrics()) {
      var d = 0.0;
      while (d < m.length) {
        canvas.drawPath(m.extractPath(d, math.min(d + dash, m.length)), paint);
        d += dash + gap;
      }
    }
  }

  /// 画成图片：返回预乘透明度的 RGBA 像素（分层窗口直接用）。
  static Future<Uint8List> renderRgba(PanelContent c, PanelChrome chrome, int pw, int ph, double scale) async {
    final img = await renderImage(c, chrome, pw, ph, scale);
    try {
      final bd = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
      return bd!.buffer.asUint8List(bd.offsetInBytes, bd.lengthInBytes);
    } finally {
      img.dispose();
    }
  }

  static Future<ui.Image> renderImage(PanelContent c, PanelChrome chrome, int pw, int ph, double scale) async {
    final rec = ui.PictureRecorder();
    final canvas = Canvas(rec);
    canvas.scale(scale);
    paint(canvas, Size(pw / scale, ph / scale), c, chrome);
    final pic = rec.endRecording();
    try {
      return await pic.toImage(pw, ph);
    } finally {
      pic.dispose();
    }
  }
}

/// 在 Flutter 界面里显示浮窗的样子（设置页预览）。
class PanelPreview extends CustomPainter {
  PanelPreview(this.content, this.chrome);

  final PanelContent content;
  final PanelChrome chrome;

  @override
  void paint(Canvas canvas, Size size) => PanelPainter.paint(canvas, size, content, chrome);

  @override
  bool shouldRepaint(PanelPreview old) => old.content.signature != content.signature || old.chrome.signature != chrome.signature;
}
