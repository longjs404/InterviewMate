import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

class ModelFile {
  const ModelFile(this.name, this.mb, {this.bytes = 0});

  final String name;

  /// 大约大小（MB），显示用。
  final double mb;

  /// 准确大小（字节），用来发现没下载完整的文件；0 表示不确定（下载时按服务器给的长度记下）。
  final int bytes;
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

  /// asr 语音识别 | mt 翻译 | llm 本地小模型（没有大模型时给表达助手用）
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
      ModelFile('encoder.int8.onnx', 652, bytes: 652282309),
      ModelFile('decoder.int8.onnx', 7.3, bytes: 7257753),
      ModelFile('joiner.int8.onnx', 1.7, bytes: 1739080),
      ModelFile('tokens.txt', 0.01, bytes: 9384),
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
    files: [ModelFile('model.int8.onnx', 237, bytes: 237115547), ModelFile('tokens.txt', 0.3, bytes: 315894)],
    asrType: 'sensevoice',
    langs: ['zh', 'en', 'ja', 'ko', 'yue'],
    note: '阿里开源，非自回归，速度最快、体积小，适合手机；中文识别最好，英语略逊于 Parakeet。手机端默认。',
  ),
  ModelSpec(
    id: 'hy-mt3-1.8b-q4',
    kind: 'mt',
    label: '腾讯混元 Hy-MT3 1.8B（Q4，推荐）',
    repo: 'tencent/Hy-MT3-1.8B-GGUF',
    files: [ModelFile('Hy-MT3-1.8B-Q4_K_M.gguf', 1348, bytes: 1348432160)],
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
  ModelSpec(
    id: 'qwen3.5-2b-q4',
    kind: 'llm',
    label: '通义千问 Qwen3.5 2B（Q4，本地助手）',
    repo: 'unsloth/Qwen3.5-2B-GGUF',
    files: [ModelFile('Qwen3.5-2B-Q4_K_M.gguf', 1280)],
    note: '没有配置大模型（或大模型连不上）时，表达助手的卡壳提示和模拟面试改用这个本地小模型；中译英优先用本地翻译模型。',
  ),
];

ModelSpec? modelById(String id) {
  for (final m in modelCatalog) {
    if (m.id == id) return m;
  }
  return null;
}

/// 模型存放位置：`<models>/<id>/<文件>`
///
/// 下载时把服务器给的文件长度记在 `<id>/.sizes.json`；检查时文件必须完整（长度对得上）、
/// 开头是对应的模型格式（.onnx、.gguf），不能是镜像站返回的错误网页。
class ModelStore {
  ModelStore(this.root);

  final String root;

  String dir(ModelSpec m) => p.join(root, m.id);

  String file(ModelSpec m, String name) => p.join(dir(m), name);

  String _sizesPath(ModelSpec m) => p.join(dir(m), '.sizes.json');

  /// 下载时记下的准确长度。
  Map<String, int> recordedSizes(ModelSpec m) {
    try {
      final f = File(_sizesPath(m));
      if (!f.existsSync()) return {};
      final j = jsonDecode(f.readAsStringSync());
      if (j is! Map) return {};
      return {for (final e in j.entries) if (e.value is int) '${e.key}': e.value as int};
    } catch (_) {
      return {};
    }
  }

  void recordSize(ModelSpec m, String name, int bytes) {
    try {
      final all = recordedSizes(m)..[name] = bytes;
      final f = File(_sizesPath(m));
      f.parent.createSync(recursive: true);
      f.writeAsStringSync(jsonEncode(all));
    } catch (_) {}
  }

  /// 这个文件应有的长度：下载时记下的优先，其次是目录里写死的；0 表示不确定。
  int expectedBytes(ModelSpec m, ModelFile f) {
    final r = recordedSizes(m)[f.name];
    if (r != null && r > 0) return r;
    return f.bytes;
  }

  static final Map<String, (int, int, String)> _memo = {};

  /// 测试用：只看文件在不在（模拟以前的版本，检验底层报错能不能显示出来）。
  static bool skipChecks = false;

  /// 检查一个文件，返回问题（中文，给用户看）；没问题返回空字符串。
  String fileProblem(ModelSpec m, ModelFile f) {
    final path = file(m, f.name);
    final st = FileStat.statSync(path);
    if (st.type == FileSystemEntityType.notFound) return '缺少 ${f.name}';
    if (st.type != FileSystemEntityType.file) return '${f.name} 不是文件';
    if (skipChecks) return '';
    final mtime = st.modified.millisecondsSinceEpoch;
    final hit = _memo[path];
    final expected = expectedBytes(m, f);
    if (hit != null && hit.$1 == st.size && hit.$2 == mtime + expected) return hit.$3;
    final r = checkModelFile(path, st.size, expected, f.mb);
    _memo[path] = (st.size, mtime + expected, r);
    return r;
  }

  /// 全部问题；空列表表示可以用。
  List<String> problems(ModelSpec m) => [
    for (final f in m.files)
      if (fileProblem(m, f) case final x when x.isNotEmpty) x,
  ];

  bool installed(ModelSpec m) => problems(m).isEmpty;

  /// 有没有下载过（哪怕不完整）。
  bool anyFile(ModelSpec m) => m.files.any((f) => File(file(m, f.name)).existsSync() || File('${file(m, f.name)}.part').existsSync());

  /// 删掉有问题的文件（连同没下完的 .part），返回删了哪些。
  List<String> removeBad(ModelSpec m) {
    final out = <String>[];
    for (final f in m.files) {
      final path = file(m, f.name);
      if (!File(path).existsSync() || fileProblem(m, f).isEmpty) continue;
      try {
        File(path).deleteSync();
        out.add(f.name);
      } catch (_) {}
      final part = File('$path.part');
      try {
        if (part.existsSync()) part.deleteSync();
      } catch (_) {}
      _memo.remove(path);
    }
    return out;
  }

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
    _memo.removeWhere((k, _) => p.isWithin(d.path, k));
  }
}

/// 读文件开头判断是不是完整、正确的模型文件。expected 为 0 时只按大约大小粗查（少于一半算不完整）。
String checkModelFile(String path, int length, int expected, double mb, {String? name}) {
  name ??= p.basename(path);
  if (length <= 0) return '$name 是空文件';
  if (expected > 0 && length != expected) {
    return '$name ${length < expected ? '不完整' : '大小不对'}（${_mbText(length)} / ${_mbText(expected)}）';
  }
  if (expected <= 0 && mb >= 1 && length < mb * 1e6 * 0.5) return '$name 不完整（只有 ${_mbText(length)}，应约 ${mb.round()} MB）';
  List<int> head;
  try {
    final raf = File(path).openSync();
    try {
      head = raf.readSync(256);
    } finally {
      raf.closeSync();
    }
  } catch (e) {
    return '$name 读不出来（$e）';
  }
  final lower = latin1.decode(head, allowInvalid: true).trimLeft().toLowerCase();
  if (lower.startsWith('<!doctype') || lower.startsWith('<html') || lower.contains('<head>') || lower.startsWith('{"error')) {
    return '$name 是网页或错误信息，不是模型（下载时镜像站出错）';
  }
  final ext = p.extension(name).toLowerCase();
  if (ext == '.onnx' && head.first != 0x08) return '$name 不是有效的 ONNX 模型';
  if (ext == '.gguf' && (head.length < 4 || String.fromCharCodes(head.sublist(0, 4)) != 'GGUF')) return '$name 不是有效的 GGUF 模型';
  if (ext == '.txt') {
    final first = utf8.decode(head, allowMalformed: true).split('\n').first.trim();
    if (!RegExp(r'^\S+\s+-?\d+$').hasMatch(first)) return '$name 内容不对（不是词表）';
  }
  return '';
}

String _mbText(int b) => b >= 1e6 ? '${(b / 1e6).toStringAsFixed(1)} MB' : '$b 字节';
