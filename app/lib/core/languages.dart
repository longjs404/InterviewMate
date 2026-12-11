/// 同传支持的语言。code 与识别、翻译接口里的语言代码一致。
class Lang {
  const Lang(this.code, this.zh, this.en);

  final String code;

  /// 中文名（中文提示词里用）。
  final String zh;

  /// 英文名（英文提示词里用）。
  final String en;
}

const languages = <Lang>[
  Lang('en', '英语', 'English'),
  Lang('zh', '中文', 'Chinese'),
  Lang('ja', '日语', 'Japanese'),
  Lang('ko', '韩语', 'Korean'),
  Lang('fr', '法语', 'French'),
  Lang('de', '德语', 'German'),
  Lang('es', '西班牙语', 'Spanish'),
  Lang('ru', '俄语', 'Russian'),
  Lang('it', '意大利语', 'Italian'),
  Lang('pt', '葡萄牙语', 'Portuguese'),
  Lang('yue', '粤语', 'Cantonese'),
];

Lang langOf(String code) => languages.firstWhere((l) => l.code == code, orElse: () => languages.first);

/// 目标语言的提示词名称：目标是中文时用中文名。
String targetName(String code, {bool chinesePrompt = true}) => chinesePrompt ? langOf(code).zh : langOf(code).en;
