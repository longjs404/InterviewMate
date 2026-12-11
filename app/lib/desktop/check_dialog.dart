import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../app/services.dart';
import '../models/catalog.dart';
import '../ui/common.dart';
import '../ui/panels.dart';
import '../win/overlay_manager.dart';

class _Check {
  _Check(this.name, this.text, this.level);

  final String name;
  String text;

  /// ok | warn | bad | wait
  String level;
}

/// 检查配置：识别模型、本地翻译、大模型、声音设备、快捷键、浮窗共享隐藏、手机连接。
Future<void> showCheckDialog(BuildContext context, AppServices app) => showDialog<void>(context: context, builder: (_) => _CheckDialog(app));

class _CheckDialog extends StatefulWidget {
  const _CheckDialog(this.app);

  final AppServices app;

  @override
  State<_CheckDialog> createState() => _CheckDialogState();
}

class _CheckDialogState extends State<_CheckDialog> {
  final List<_Check> _items = [];

  AppServices get app => widget.app;

  @override
  void initState() {
    super.initState();
    _run();
  }

  _Check _add(String name, String text, String level) {
    final c = _Check(name, text, level);
    _items.add(c);
    return c;
  }

  Future<void> _run() async {
    final s = app.settings;
    final store = app.models.store;
    // 识别
    final backend = s.str('asr.backend', 'local');
    if (backend == 'local') {
      final m = modelById(s.str('asr.local.model', 'parakeet-v2'));
      if (m == null) {
        _add('语音识别', '没有选择识别模型（设置 → 语音识别）', 'bad');
      } else if (!store.installed(m)) {
        final broken = [for (final x in store.problems(m)) if (!x.startsWith('缺少')) x];
        if (broken.isNotEmpty) {
          _add('语音识别', '${m.label} 的模型文件有问题：${broken.join('；')}。点“开始”时会自动删掉重下，也可以在“模型”页点“修复”', 'bad');
        } else {
          _add('语音识别', '${m.label} 还没下载（${m.sizeText}），第一次开始时自动下载，也可以在“模型”页提前下载', 'warn');
        }
      } else if (!m.supports(s.str('general.source_lang', 'en'))) {
        _add('语音识别', '${m.label} 不支持当前语言，请换一个识别模型', 'bad');
      } else {
        _add('语音识别', '${m.label} 已就绪', 'ok');
      }
      if (!File(app.paths.vadModel).existsSync()) _add('说话检测', '缺少 silero_vad.onnx，请重新安装', 'bad');
    } else if (backend == 'dashscope') {
      _add('语音识别', s.str('asr.dashscope.api_key').isEmpty ? '阿里云百炼 未填 API Key' : '阿里云百炼实时识别（${s.str('asr.dashscope.model')}）', s.str('asr.dashscope.api_key').isEmpty ? 'bad' : 'ok');
    } else {
      _add('语音识别', s.str('asr.openai_compat.api_key').isEmpty ? 'OpenAI 兼容接口 未填 API Key' : 'OpenAI 兼容接口（${s.str('asr.openai_compat.model')}）', s.str('asr.openai_compat.api_key').isEmpty ? 'warn' : 'ok');
    }
    // 本地翻译
    final needLocal = s.str('translation.live_engine', 'local') == 'local' || s.str('translation.final_engine', 'llm') == 'local';
    if (needLocal) {
      final m = modelById(s.str('translation.local_model', 'hy-mt3-1.8b-q4'));
      if (m != null && !store.installed(m)) {
        final broken = [for (final x in store.problems(m)) if (!x.startsWith('缺少')) x];
        _add(
          '本地翻译',
          broken.isNotEmpty ? '${m.label} 的模型文件有问题：${broken.join('；')}，开始后会自动重下' : '${m.label} 还没下载（${m.sizeText}），开始后在后台下载，下载完成前只用大模型翻译',
          'warn',
        );
      } else if (m != null) {
        _add('本地翻译', '${m.label} 已就绪${app.ctl.mt != null ? '（已加载）' : ''}', 'ok');
      }
    } else {
      _add('本地翻译', '已关闭，只用大模型翻译', 'ok');
    }
    // 表达助手：没有大模型时用本地小模型
    if (!app.llm.ready('assistant')) {
      final m = modelById(s.str('llm.local_model', 'qwen3.5-2b-q4'));
      if (!app.llm.localAllowed('assistant') || m == null) {
        _add('表达助手', '没有配置大模型，卡壳提示只给通用说法；中译英用本地翻译模型', 'warn');
      } else if (store.installed(m)) {
        _add('表达助手', '没有配置大模型，改用本地小模型 ${m.label.split('（').first}${app.ctl.assistantLlm != null ? '（已加载，${app.ctl.assistantLlm!.device}）' : '（开始后加载）'}', 'ok');
      } else {
        _add(
          '表达助手',
          '没有配置大模型。${s.flag('llm.local_auto_download') ? '开始后会在后台下载本地小模型 ${m.label.split('（').first}（${m.sizeText}）' : '可以在“模型”页下载本地小模型 ${m.label.split('（').first}'}，下好之前卡壳提示只给通用说法',
          'warn',
        );
      }
    }
    // 声音
    final cap = app.ctl.capture;
    if (cap != null && app.desktop) {
      final lb = await cap.devices('loopback');
      final mic = await cap.devices('mic');
      _add('声音设备', '播放设备 ${lb.length} 个，麦克风 ${mic.length} 个${mic.isEmpty ? '（没有找到麦克风，“我”的声音无法识别）' : ''}', lb.isEmpty ? 'bad' : (mic.isEmpty ? 'warn' : 'ok'));
    }
    // 快捷键
    final sh = app.shell;
    if (sh != null) {
      final bad = [for (final e in sh.hotkeyStatus.entries) if (e.value.isNotEmpty && e.value != '未设置') e.key];
      _add('快捷键', bad.isEmpty ? '全部注册成功' : '${bad.length} 个注册失败：${bad.join('、')}（设置 → 快捷键）', bad.isEmpty ? 'ok' : 'warn');
    }
    // 浮窗
    final ov = app.overlays;
    if (ov != null && s.flag('general.exclude_from_capture', true)) {
      final aff = ov.affinities();
      final bad = [for (final e in aff.entries) if (e.value != 0x11 && ov.shown[e.key] == true) panelTitles[e.key]];
      _add('共享隐藏', bad.isEmpty ? '浮窗已从截图和共享屏幕中排除' : '${bad.join('、')} 没有生效（需要 Windows 10 2004 或更新）', bad.isEmpty ? 'ok' : 'warn');
    }
    // 手机
    if (app.desktop) {
      final lan = app.lan;
      _add('手机连接', lan?.running == true ? '已开启：${lan!.ips.isEmpty ? '没有局域网地址' : '${lan.ips.first}:${lan.port}'}' : '未开启', lan?.running == true ? 'ok' : 'warn');
    }
    setState(() {});
    // 大模型（需要联网测试，放最后）
    final roles = {'translate': '翻译', 'answer': 'AI 回答', 'assistant': '表达助手'};
    final tested = <String, _Check>{};
    for (final e in roles.entries) {
      if (!app.llm.ready(e.key)) {
        _add('大模型·${e.value}', '${app.llm.describe(e.key)} 没有填 API Key 或模型（设置 → 大模型）', e.key == 'translate' && needLocal ? 'warn' : 'bad');
        continue;
      }
      final pid = app.llm.providerFor(e.key);
      if (tested.containsKey(pid)) {
        final prev = tested[pid]!;
        _add('大模型·${e.value}', prev.text, prev.level);
        continue;
      }
      final c = _add('大模型·${e.value}', '正在测试 ${app.llm.describe(e.key)}…', 'wait');
      tested[pid] = c;
      setState(() {});
      try {
        c.text = await app.llm.test(pid);
        c.level = 'ok';
      } catch (err) {
        c.text = '$err';
        c.level = 'bad';
      }
      if (mounted) setState(() {});
    }
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('检查配置'),
    content: SizedBox(
      width: 640,
      child: ListView(
        shrinkWrap: true,
        children: [
          for (final c in _items)
            ListTile(
              dense: true,
              leading: switch (c.level) {
                'ok' => const Icon(Icons.check_circle, color: AppColors.ok),
                'warn' => const Icon(Icons.warning_amber_rounded, color: AppColors.amber),
                'wait' => const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2)),
                _ => const Icon(Icons.cancel, color: AppColors.danger),
              },
              title: Text(c.name),
              subtitle: SelectableText(c.text),
            ),
        ],
      ),
    ),
    actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('关闭'))],
  );
}

/// 测试共享隐藏：对每个浮窗所在区域截屏，看截到的是浮窗还是后面的内容。
Future<void> showCaptureTest(BuildContext context, AppServices app) async {
  final ov = app.overlays;
  final n = app.native;
  if (ov == null || n == null) return;
  ov.applyExclude();
  await Future<void>.delayed(const Duration(milliseconds: 300));
  final shots = <(String, ui.Image?, int)>[];
  for (final k in panelKeys) {
    if (ov.shown[k] != true) continue;
    final b = n.overlayBounds(OverlayManager.ids[k]!);
    if (b == null) continue;
    final px = n.capture(b[0], b[1], b[2], b[3]);
    ui.Image? img;
    if (px != null) img = await _bgraToImage(px, b[2], b[3]);
    shots.add((k, img, n.overlayAffinity(OverlayManager.ids[k]!)));
  }
  if (!context.mounted) return;
  await showDialog<void>(
    context: context,
    builder: (c) => AlertDialog(
      title: const Text('测试共享隐藏'),
      content: SizedBox(
        width: 720,
        child: ListView(
          shrinkWrap: true,
          children: [
            const Hint('下面是对每个浮窗所在位置的截屏。如果看到的是浮窗后面的内容（不是深色浮窗），说明共享屏幕时对方看不到浮窗。'),
            const SizedBox(height: 10),
            if (shots.isEmpty) const Text('没有显示中的浮窗'),
            for (final (k, img, aff) in shots) ...[
              Text(
                '${panelTitles[k]}：${aff == 0x11 ? '✓ 已从截图/共享中排除' : '✗ 未生效（值 $aff）'}',
                style: TextStyle(fontWeight: FontWeight.w600, color: aff == 0x11 ? AppColors.ok : AppColors.danger),
              ),
              const SizedBox(height: 4),
              if (img != null) SizedBox(height: 120, child: RawImage(image: img, fit: BoxFit.contain, alignment: Alignment.centerLeft)),
              const SizedBox(height: 12),
            ],
            const Hint('腾讯会议、飞书等“共享整个屏幕”时如果仍能看到浮窗：改为“共享窗口”，或在 设置 → 共享屏幕 里开启“共享时自动隐藏”。'),
          ],
        ),
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(c), child: const Text('关闭'))],
    ),
  );
}

Future<ui.Image> _bgraToImage(Uint8List bgra, int w, int h) {
  final c = Completer<ui.Image>();
  ui.decodeImageFromPixels(bgra, w, h, ui.PixelFormat.bgra8888, c.complete);
  return c.future;
}
