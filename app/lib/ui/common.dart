import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

/// 界面配色（沿用原版）。
class AppColors {
  static const primary = Color(0xFF2563EB);
  static const teal = Color(0xFF0D9488);
  static const amber = Color(0xFFF59E0B);
  static const danger = Color(0xFFDC2626);
  static const ok = Color(0xFF16A34A);
  static const muted = Color(0xFF6B7280);
  static const bg = Color(0xFFF4F6FB);
  static const border = Color(0xFFE3E8F0);
  static const dark = Color(0xFF0F121A);
}

ThemeData appTheme({bool dark = false}) {
  final scheme = ColorScheme.fromSeed(seedColor: AppColors.primary, brightness: dark ? Brightness.dark : Brightness.light);
  return ThemeData(
    colorScheme: scheme,
    useMaterial3: true,
    scaffoldBackgroundColor: dark ? AppColors.dark : AppColors.bg,
    fontFamilyFallback: const ['Microsoft YaHei UI', 'Microsoft YaHei', 'PingFang SC', 'Noto Sans CJK SC', 'Noto Sans SC'],
    cardTheme: CardThemeData(
      elevation: 0,
      color: dark ? const Color(0xFF151A24) : Colors.white,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12), side: BorderSide(color: dark ? const Color(0xFF263042) : AppColors.border)),
      margin: EdgeInsets.zero,
    ),
    inputDecorationTheme: const InputDecorationTheme(isDense: true, border: OutlineInputBorder()),
    visualDensity: Platform.isAndroid ? VisualDensity.standard : VisualDensity.compact,
  );
}

/// 白底圆角卡片，带标题。
class SectionCard extends StatelessWidget {
  const SectionCard({super.key, this.title, this.trailing, required this.child, this.padding = const EdgeInsets.all(14)});

  final String? title;
  final Widget? trailing;
  final Widget child;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) => Card(
    child: Padding(
      padding: padding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (title != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Row(
                children: [
                  Expanded(child: Text(title!, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600))),
                  ?trailing,
                ],
              ),
            ),
          child,
        ],
      ),
    ),
  );
}

/// 状态小圆角标签：未开始 / 启动中 / 识别中 / 模拟面试。
class StatusPill extends StatelessWidget {
  const StatusPill(this.text, {super.key, this.kind = 'idle'});

  final String text;
  final String kind;

  @override
  Widget build(BuildContext context) {
    final (bg, fg) = switch (kind) {
      'starting' => (const Color(0xFFFEF3C7), const Color(0xFF92400E)),
      'running' => (const Color(0xFFDCFCE7), const Color(0xFF166534)),
      'mock' => (const Color(0xFFF3E8FF), const Color(0xFF6B21A8)),
      'error' => (const Color(0xFFFEE2E2), const Color(0xFF991B1B)),
      _ => (const Color(0xFFF1F5F9), const Color(0xFF475569)),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(12)),
      child: Text(text, style: TextStyle(color: fg, fontWeight: FontWeight.w600, fontSize: 13)),
    );
  }
}

/// 一行说明文字（灰色）。
class Hint extends StatelessWidget {
  const Hint(this.text, {super.key, this.color});

  final String text;
  final Color? color;

  @override
  Widget build(BuildContext context) => Text(text, style: TextStyle(color: color ?? AppColors.muted, fontSize: 12.5, height: 1.4));
}

void toast(BuildContext context, String msg, {bool error = false}) {
  final m = ScaffoldMessenger.maybeOf(context);
  if (m == null) return;
  m.hideCurrentSnackBar();
  m.showSnackBar(
    SnackBar(
      content: Text(msg),
      behavior: SnackBarBehavior.floating,
      backgroundColor: error ? AppColors.danger : null,
      duration: Duration(milliseconds: error ? 5000 : 2500),
    ),
  );
}

Future<bool> confirm(BuildContext context, String title, String message, {String ok = '确定', bool danger = false}) async {
  final r = await showDialog<bool>(
    context: context,
    builder: (c) => AlertDialog(
      title: Text(title),
      content: Text(message),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('取消')),
        FilledButton(
          style: danger ? FilledButton.styleFrom(backgroundColor: AppColors.danger) : null,
          onPressed: () => Navigator.pop(c, true),
          child: Text(ok),
        ),
      ],
    ),
  );
  return r ?? false;
}

Future<String?> promptText(BuildContext context, String title, {String initial = '', String hint = '', int maxLines = 1}) async {
  final c = TextEditingController(text: initial);
  final r = await showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: SizedBox(
        width: 460,
        child: TextField(
          controller: c,
          autofocus: true,
          maxLines: maxLines,
          decoration: InputDecoration(hintText: hint),
          onSubmitted: maxLines == 1 ? (v) => Navigator.pop(ctx, v) : null,
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
        FilledButton(onPressed: () => Navigator.pop(ctx, c.text), child: const Text('确定')),
      ],
    ),
  );
  return r;
}

/// 打开文件夹或文件（电脑上用资源管理器）。
Future<void> openPath(String path) async {
  try {
    if (Platform.isWindows) {
      await Process.start('explorer.exe', [path.replaceAll('/', r'\')]);
    } else if (Platform.isLinux) {
      await Process.start('xdg-open', [path]);
    } else if (Platform.isMacOS) {
      await Process.start('open', [path]);
    } else {
      await launchUrl(Uri.file(path));
    }
  } catch (_) {}
}

Future<void> openUrl(String url) async {
  try {
    await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
  } catch (_) {}
}
