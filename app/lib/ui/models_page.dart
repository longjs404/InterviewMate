import 'package:material_ui/material_ui.dart';

import '../app/services.dart';
import '../models/catalog.dart';
import 'common.dart';

/// 模型：本地识别模型和本地翻译模型的下载、删除、选用。
class ModelsPage extends StatelessWidget {
  const ModelsPage(this.app, {super.key});

  final AppServices app;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([app.models, app.settings]),
    builder: (context, _) {
      final asr = modelCatalog.where((m) => m.kind == 'asr').toList();
      final mt = modelCatalog.where((m) => m.kind == 'mt').toList();
      final llm = modelCatalog.where((m) => m.kind == 'llm').toList();
      return ListView(
        padding: const EdgeInsets.all(16),
        children: [
          SectionCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text('本地模型完全离线运行，不用联网、不花钱。第一次使用时会自动下载，也可以在这里提前下载。', style: TextStyle(fontSize: 14)),
                const SizedBox(height: 6),
                Hint('下载地址：${app.settings.str('models.mirror', 'https://hf-mirror.com')}（失败自动换官方地址，可在 设置 → 高级 里修改）。支持断点续传。'),
                Hint('模型文件夹：${app.paths.models}'),
                if (app.desktop)
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(onPressed: () => openPath(app.paths.models), icon: const Icon(Icons.folder_open, size: 18), label: const Text('打开模型文件夹')),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          const Text('语音识别模型', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
          const SizedBox(height: 8),
          for (final m in asr) Padding(padding: const EdgeInsets.only(bottom: 10), child: _ModelCard(app: app, spec: m, settingKey: 'asr.local.model')),
          const SizedBox(height: 8),
          const Text('本地翻译模型', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
          const SizedBox(height: 8),
          for (final m in mt) Padding(padding: const EdgeInsets.only(bottom: 10), child: _ModelCard(app: app, spec: m, settingKey: 'translation.local_model')),
          const SizedBox(height: 8),
          const Text('本地小模型（没有大模型时给表达助手用）', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
          const SizedBox(height: 8),
          for (final m in llm) Padding(padding: const EdgeInsets.only(bottom: 10), child: _ModelCard(app: app, spec: m, settingKey: 'llm.local_model')),
          const Hint('说话检测模型 Silero VAD 已经内置，不用下载。'),
        ],
      );
    },
  );
}

class _ModelCard extends StatelessWidget {
  const _ModelCard({required this.app, required this.spec, required this.settingKey});

  final AppServices app;
  final ModelSpec spec;
  final String settingKey;

  @override
  Widget build(BuildContext context) {
    final jobs = app.models;
    final installed = jobs.installed(spec);
    final job = jobs.jobs[spec.id];
    final running = jobs.running(spec.id);
    final inUse = app.settings.str(settingKey) == spec.id;
    final partial = !installed && !running ? jobs.store.downloadedBytes(spec) : 0;
    // 下载过但文件有问题（没下完、下到了错误网页）
    final broken = !installed && !running ? [for (final x in jobs.store.problems(spec)) if (!x.startsWith('缺少')) x] : const <String>[];
    return SectionCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(child: Text(spec.label, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600))),
              if (inUse) const Padding(padding: EdgeInsets.only(left: 8), child: Chip(label: Text('正在使用'), visualDensity: VisualDensity.compact)),
              const SizedBox(width: 8),
              Text(spec.sizeText, style: const TextStyle(color: AppColors.muted)),
            ],
          ),
          const SizedBox(height: 4),
          Hint(spec.note),
          const SizedBox(height: 8),
          if (running && job != null) ...[
            LinearProgressIndicator(value: job.progress?.fraction),
            const SizedBox(height: 4),
            Hint('正在下载 ${job.progress?.file ?? ''} ${job.progress?.text ?? ''}'),
          ],
          if (job != null && job.error.isNotEmpty) Hint('下载失败：${job.error}', color: AppColors.danger),
          if (broken.isNotEmpty) Hint('模型文件有问题：${broken.join('；')}。点“修复”会删掉坏的文件重新下载。', color: AppColors.danger),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (installed)
                const Chip(avatar: Icon(Icons.check_circle, color: AppColors.ok, size: 18), label: Text('已下载'), visualDensity: VisualDensity.compact)
              else if (running)
                OutlinedButton.icon(onPressed: () => jobs.cancel(spec.id), icon: const Icon(Icons.close, size: 18), label: const Text('取消下载'))
              else
                FilledButton.tonalIcon(
                  onPressed: () => jobs.download(spec),
                  icon: const Icon(Icons.download, size: 18),
                  label: Text(broken.isNotEmpty ? '修复（重新下载坏的文件）' : (partial > 0 ? '继续下载（已下 ${(partial / 1048576).round()} MB）' : '下载')),
                ),
              if (!inUse)
                TextButton(
                  onPressed: () async {
                    app.settings.set(settingKey, spec.id);
                    await app.settings.commit();
                    if (context.mounted) toast(context, '已选用 ${spec.label}，下次点“开始”时生效');
                  },
                  child: const Text('选用这个模型'),
                ),
              if (installed || partial > 0)
                TextButton(
                  onPressed: () async {
                    if (await confirm(context, '删除模型', '删除 ${spec.label} 的模型文件？之后需要重新下载。', ok: '删除', danger: true)) jobs.delete(spec);
                  },
                  child: const Text('删除'),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
