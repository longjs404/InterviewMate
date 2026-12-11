import 'package:material_ui/material_ui.dart';

import '../app/services.dart';
import '../core/languages.dart';
import '../models/catalog.dart';
import '../ui/common.dart';
import '../ui/models_page.dart';
import '../ui/records_page.dart';
import '../ui/settings/settings_page.dart';
import 'connect_page.dart';
import 'face_page.dart';
import 'viewer_page.dart';

/// 手机首页：连接电脑、手机同传、记录、模型、设置。
class MobileHome extends StatelessWidget {
  const MobileHome(this.app, {super.key});

  final AppServices app;

  String _standaloneText() {
    final s = app.settings;
    final backend = s.str('asr.backend', 'local');
    final asr = switch (backend) {
      'dashscope' => '百炼实时识别',
      'openai_compat' => '云端转写',
      _ => () {
        final m = modelById(s.str('asr.local.model', 'sensevoice'));
        if (m == null) return '本地识别';
        return '本地 ${m.label.split('（').first}${app.models.installed(m) ? '' : '（首次使用自动下载 ${m.sizeText}）'}';
      }(),
    };
    final mt = s.str('translation.final_engine', 'llm') == 'llm' && app.llm.ready('translate') ? '大模型翻译' : '本地翻译';
    return '用手机麦克风听对方说话，实时识别和翻译。$asr · $mt';
  }

  void _push(BuildContext context, String title, Widget body) => Navigator.of(context).push(
    MaterialPageRoute<void>(builder: (_) => Scaffold(appBar: AppBar(title: Text(title)), body: body)),
  );

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([app.settings, app.models]),
    builder: (context, _) => Scaffold(
      appBar: AppBar(
        title: const Text('InterviewMate'),
        actions: [IconButton(onPressed: () => _push(context, '设置', SettingsPage(app)), icon: const Icon(Icons.settings_outlined))],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          _Tile(
            icon: Icons.computer,
            color: AppColors.primary,
            title: '连接电脑',
            subtitle: '横屏全屏看电脑上的实时识别、翻译和 AI 回答，左右滑动切换页面（同一 Wi-Fi）',
            onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => ConnectPage(app))),
          ),
          _Tile(
            icon: Icons.hearing,
            color: AppColors.teal,
            title: '手机同传',
            subtitle: _standaloneText(),
            onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => ViewerPage(app, remote: false))),
          ),
          _Tile(
            icon: Icons.people_alt_outlined,
            color: const Color(0xFFDB2777),
            title: '面对面翻译',
            subtitle: '竖屏放在两人中间：上半屏倒过来给对方看我说的话的译文，下半屏是对方说的话的${langOf(app.settings.str('f2f.my_lang', 'zh')).zh}（附原文）。自动分辨谁在说，也能按按钮或音量键指定',
            onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => FacePage(app))),
          ),
          _Tile(icon: Icons.history, color: const Color(0xFF7C3AED), title: '记录', subtitle: '每次同传的对话、译文和纪要', onTap: () => _push(context, '记录', RecordsPage(app))),
          _Tile(icon: Icons.download, color: AppColors.amber, title: '模型', subtitle: '下载本地识别和翻译模型（离线可用）', onTap: () => _push(context, '模型', ModelsPage(app))),
          const SizedBox(height: 12),
          Hint('InterviewMate ${app.version}。手机同传的大模型 Key 可以在 设置 → 大模型 里填写，或者连接电脑后“导入设置”。'),
        ],
      ),
    ),
  );
}

class _Tile extends StatelessWidget {
  const _Tile({required this.icon, required this.color, required this.title, required this.subtitle, required this.onTap});

  final IconData icon;
  final Color color;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(
            children: [
              Container(
                width: 48,
                height: 48,
                decoration: BoxDecoration(color: color.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(12)),
                child: Icon(icon, color: color, size: 28),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600)),
                    const SizedBox(height: 4),
                    Text(subtitle, style: const TextStyle(color: AppColors.muted, fontSize: 13, height: 1.35)),
                  ],
                ),
              ),
              const Icon(Icons.chevron_right),
            ],
          ),
        ),
      ),
    ),
  );
}
