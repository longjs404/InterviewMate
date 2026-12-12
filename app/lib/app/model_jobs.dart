import 'package:flutter/foundation.dart';

import '../core/settings.dart';
import '../models/catalog.dart';
import '../models/downloader.dart';

class ModelJob {
  ModelJob(this.spec, this.downloader);

  final ModelSpec spec;
  final ModelDownloader downloader;
  DownloadProgress? progress;
  String error = '';
  bool done = false;
}

/// 模型下载任务（切换页面不中断）。
class ModelJobs extends ChangeNotifier {
  ModelJobs(this.settings, this.modelsDir);

  final Settings settings;
  final String Function() modelsDir;
  final Map<String, ModelJob> jobs = {};

  ModelStore get store => ModelStore(modelsDir());

  bool installed(ModelSpec m) => store.installed(m);

  bool running(String id) {
    final j = jobs[id];
    return j != null && !j.done && j.error.isEmpty;
  }

  final Map<String, Future<void>> _running = {};

  /// 下载模型；这里已经在下就等同一个（别处在下同一个模型时，下载器会跟着那份等，进度一起显示）。
  Future<void> download(ModelSpec m) {
    final cur = _running[m.id];
    if (cur != null) return cur;
    final f = _download(m);
    _running[m.id] = f;
    return f.whenComplete(() => _running.remove(m.id));
  }

  Future<void> _download(ModelSpec m) async {
    final d = ModelDownloader(store, mirrors: ModelDownloader.mirrorList(settings.str('models.mirror', 'https://hf-mirror.com')));
    final job = ModelJob(m, d);
    jobs[m.id] = job;
    notifyListeners();
    var last = DateTime(2000);
    try {
      await d.download(m, (p) {
        job.progress = p;
        final now = DateTime.now();
        if (now.difference(last).inMilliseconds > 250 || p.fraction >= 1) {
          last = now;
          notifyListeners();
        }
      });
      job.done = true;
    } on DownloadCancelled {
      jobs.remove(m.id);
    } catch (e) {
      job.error = '$e';
    }
    notifyListeners();
  }

  void cancel(String id) {
    jobs[id]?.downloader.cancel();
    jobs.remove(id);
    notifyListeners();
  }

  void delete(ModelSpec m) {
    cancel(m.id);
    store.delete(m);
    notifyListeners();
  }
}
