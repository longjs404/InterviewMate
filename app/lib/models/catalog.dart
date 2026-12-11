import 'dart:io';

import 'package:path/path.dart' as p;

class ModelFile {
  const ModelFile(this.name, this.mb);

  final String name;

  /// 大约大小（MB），显示用。
  final double mb;
}

/// 可下载的本地模型。文件来自 Hugging Face（默认走国内镜像 hf-mirror.com）。
class ModelSpec {
  const ModelSpec({
    required this.id,
    required this.kind,
    required this.label,
    required this.repo,
    required this.files,
    required this.note,
    this.asrType = '',
    this.langs = const [],
  });

  final String id;

  /// asr 语音识别 | mt 翻译
  final String kind;
  final String label;

  /// Hugging Face 仓库，例如 tencent/Hy-MT3-1.8B-GGUF
  final String repo;
  final List<ModelFile> files;
  final String note;

  /// 识别模型的结构：transducer | sensevoice
  final String asrType;

  /// 支持的源语言代码（空表示不限）。
  final List<String> langs;

  double get totalMb => files.fold(0.0, (a, f) => a + f.mb);

  String get sizeText => totalMb >= 1000 ? '${(totalMb / 1024).toStringAsFixed(2)} GB' : '${totalMb.round()} MB';

  bool supports(String lang) => langs.isEmpty || langs.contains(lang);
}

const _eu25 = ['en', 'fr', 'de', 'es', 'it', 'pt', 'ru'];

const modelCatalog = <ModelSpec>[
  ModelSpec(
    id: 'parakeet-v2',
    kind: 'asr',
    label: 'Parakeet TDT 0.6B v2（英语，最准）',
    repo: 'csukuangfj/sherpa-onnx-nemo-parakeet-tdt-0.6b-v2-int8',
    files: [
      ModelFile('encoder.int8.onnx', 652),
      ModelFile('decoder.int8.onnx', 7.3),
      ModelFile('joiner.int8.onnx', 1.7),
      ModelFile('tokens.txt', 0.01),
    ],
    asrType: 'transducer',
    langs: ['en'],
    note: '英伟达开源的英语识别模型，带标点和大小写，电脑 CPU 上也很快。电脑端默认。',
  ),
  ModelSpec(
    id: 'parakeet-v3',
    kind: 'asr',
    label: 'Parakeet TDT 0.6B v3（25 种欧洲语言）',
    repo: 'csukuangfj/sherpa-onnx-nemo-parakeet-tdt-0.6b-v3-int8',
    files: [
      ModelFile('encoder.int8.onnx', 652),
      ModelFile('decoder.int8.onnx', 11.8),
      ModelFile('joiner.int8.onnx', 6.4),
      ModelFile('tokens.txt', 0.1),
    ],
    asrType: 'transducer',
    langs: _eu25,
    note: '英语、法语、德语、西班牙语、意大利语、葡萄牙语、俄语等 25 种语言，自动识别语种。',
  ),
  ModelSpec(
    id: 'sensevoice',
    kind: 'asr',
    label: 'SenseVoice Small（中英日韩粤，最快）',
    repo: 'csukuangfj/sherpa-onnx-sense-voice-zh-en-ja-ko-yue-int8-2025-09-09',
    files: [ModelFile('model.int8.onnx', 237), ModelFile('tokens.txt', 0.3)],
    asrType: 'sensevoice',
    langs: ['zh', 'en', 'ja', 'ko', 'yue'],
    note: '阿里开源，非自回归，速度最快、体积小，适合手机；中文识别最好，英语略逊于 Parakeet。手机端默认。',
  ),
  ModelSpec(
    id: 'hy-mt3-1.8b-q4',
    kind: 'mt',
    label: '腾讯混元 Hy-MT3 1.8B（Q4，推荐）',
    repo: 'tencent/Hy-MT3-1.8B-GGUF',
    files: [ModelFile('Hy-MT3-1.8B-Q4_K_M.gguf', 1380)],
    note: '2026 年 11 月发布的翻译专用模型，支持 33 种语言互译，可按术语表翻译。有独显时自动用显卡加速。',
  ),
  ModelSpec(
    id: 'hy-mt3-1.8b-q8',
    kind: 'mt',
    label: '腾讯混元 Hy-MT3 1.8B（Q8，更准）',
    repo: 'tencent/Hy-MT3-1.8B-GGUF',
    files: [ModelFile('Hy-MT3-1.8B-Q8_0.gguf', 1950)],
    note: '同一模型的 8 位量化版，质量更接近原模型，速度稍慢。',
  ),
  ModelSpec(
    id: 'hy-mt3-7b-q4',
    kind: 'mt',
    label: '腾讯混元 Hy-MT3 7B（Q4，需要独显）',
    repo: 'tencent/Hy-MT3-7B-GGUF',
    files: [ModelFile('Hy-MT3-7B-Q4_K_M.gguf', 5270)],
    note: '更大的 7B 版本，翻译质量最好；建议 8 GB 以上显存，仅 CPU 时会很慢。',
  ),
];

ModelSpec? modelById(String id) {
  for (final m in modelCatalog) {
    if (m.id == id) return m;
  }
  return null;
}

/// 模型存放位置：`<models>/<id>/<文件>`
class ModelStore {
  ModelStore(this.root);

  final String root;

  String dir(ModelSpec m) => p.join(root, m.id);

  String file(ModelSpec m, String name) => p.join(dir(m), name);

  bool installed(ModelSpec m) => m.files.every((f) {
    final file = File(this.file(m, f.name));
    return file.existsSync() && file.lengthSync() > 0;
  });

  /// 已下载的大小（含未完成的 .part）。
  int downloadedBytes(ModelSpec m) {
    var n = 0;
    for (final f in m.files) {
      for (final path in [file(m, f.name), '${file(m, f.name)}.part']) {
        final x = File(path);
        if (x.existsSync()) n += x.lengthSync();
      }
    }
    return n;
  }

  void delete(ModelSpec m) {
    final d = Directory(dir(m));
    if (d.existsSync()) d.deleteSync(recursive: true);
  }
}
