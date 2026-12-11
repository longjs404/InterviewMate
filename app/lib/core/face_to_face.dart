import 'languages.dart';
import 'live_state.dart';

/// 面对面翻译（手机竖屏）：一路麦克风，按说话的语言自动分出“我”和“对方”，
/// 我说的话译成对方的语言显示在上半屏（倒转给对方看），对方说的话译成我的语言显示在下半屏。

/// 本地识别（SenseVoice）能自动分辨的语言。其他语言要用云端识别。
const f2fLocalLangs = {'zh', 'en', 'ja', 'ko', 'yue'};

/// 一种语言用的文字：han 汉字 | kana 日文假名 | hangul 韩文 | cyrillic 西里尔字母 | latin 拉丁字母。
String langFamily(String code) => switch (code) {
  'zh' || 'yue' => 'han',
  'ja' => 'kana',
  'ko' => 'hangul',
  'ru' => 'cyrillic',
  _ => 'latin',
};

/// 一句话主要用的文字；没有文字（只有数字、标点）时返回空。
/// 中文按 1.5 个字算一个词，和英文单词数比较，所以“我觉得这个 model 不错”算中文。
String scriptFamily(String text) {
  var han = 0, kana = 0, hangul = 0, cyr = 0;
  for (final r in text.runes) {
    if ((r >= 0x4E00 && r <= 0x9FFF) || (r >= 0x3400 && r <= 0x4DBF) || (r >= 0xF900 && r <= 0xFAFF)) {
      han++;
    } else if ((r >= 0x3040 && r <= 0x30FF) || (r >= 0x31F0 && r <= 0x31FF)) {
      kana++;
    } else if ((r >= 0xAC00 && r <= 0xD7AF) || (r >= 0x1100 && r <= 0x11FF) || (r >= 0x3130 && r <= 0x318F)) {
      hangul++;
    } else if (r >= 0x0400 && r <= 0x04FF) {
      cyr++;
    }
  }
  final latinWords = RegExp(r"[A-Za-zÀ-ÖØ-öø-ÿĀ-ž]+(?:'[A-Za-z]+)?").allMatches(text).length;
  final cyrWords = cyr == 0 ? 0 : RegExp(r'[Ѐ-ӿ]+').allMatches(text).length;
  final scores = <String, double>{
    'kana': kana == 0 ? 0 : (kana + han) / 1.5,
    'han': kana > 0 ? 0 : han / 1.5,
    'hangul': hangul / 1.5,
    'cyrillic': cyrWords.toDouble(),
    'latin': latinWords.toDouble(),
  };
  var best = '';
  var bestScore = 0.0;
  scores.forEach((k, v) {
    if (v > bestScore) {
      best = k;
      bestScore = v;
    }
  });
  return best;
}

/// 文字和语言的匹配程度：完全一致 2；汉字和日文（日文里常有只写汉字的短句）1；其他 0。
int _match(String textFamily, String langFam) {
  if (textFamily == langFam) return 2;
  if ({textFamily, langFam}.containsAll(const {'han', 'kana'})) return 1;
  return 0;
}

/// 这句话是谁说的：按文字判断是我的语言还是对方的语言；分不出来（两种语言用同一种文字、
/// 或者只有数字）时返回 fallback。
String whoSays(String text, {required String myLang, required String otherLang, String fallback = Speaker.other}) {
  final fam = scriptFamily(text);
  if (fam.isEmpty) return fallback;
  final me = _match(fam, langFamily(myLang)), other = _match(fam, langFamily(otherLang));
  if (me > other) return Speaker.me;
  if (other > me) return Speaker.other;
  return fallback;
}

/// 上半屏给对方看的提示语（对方的语言）。
const f2fGreeting = <String, String>{
  'en': 'Please speak. I will translate for you.',
  'zh': '请说话，我来为您翻译。',
  'ja': 'どうぞお話しください。翻訳します。',
  'ko': '말씀해 주세요. 번역해 드릴게요.',
  'fr': 'Parlez, je vais traduire pour vous.',
  'de': 'Bitte sprechen Sie, ich übersetze für Sie.',
  'es': 'Hable, por favor. Yo traduzco.',
  'ru': 'Говорите, пожалуйста. Я переведу.',
  'it': 'Parli pure, traduco io.',
  'pt': 'Pode falar, eu traduzo.',
  'yue': '請講，我幫你翻譯。',
};

/// 对方正在说话时上半屏的小字前缀（对方的语言）。
const f2fHeard = <String, String>{
  'en': 'Heard',
  'zh': '听到',
  'ja': '認識',
  'ko': '인식',
  'fr': 'Entendu',
  'de': 'Gehört',
  'es': 'Oído',
  'ru': 'Услышано',
  'it': 'Sentito',
  'pt': 'Ouvido',
  'yue': '聽到',
};

String f2fLangName(String code) => langOf(code).zh;

/// 日常场景的常用句（我说的，会译成对方的语言）。
const f2fPhraseGroups = <String, List<String>>{
  '常用': [
    '你好，很高兴认识你。',
    '谢谢！',
    '不好意思，请再说一遍。',
    '请说慢一点。',
    '我的英语不太好，我用手机翻译一下。',
    '可以写下来吗？',
    '没关系。',
  ],
  '问路出行': [
    '请问洗手间在哪里？',
    '请问这个地址怎么走？',
    '去火车站怎么走？',
    '这附近有地铁站吗？',
    '请帮我叫一辆出租车。',
    '到机场大概要多长时间？',
  ],
  '吃饭': [
    '请给我看一下菜单。',
    '有什么推荐的菜吗？',
    '我对花生过敏。',
    '请不要放辣。',
    '请给我账单。',
    '可以刷卡吗？',
  ],
  '购物': [
    '这个多少钱？',
    '有大一号的吗？',
    '可以便宜一点吗？',
    '我只是看看，谢谢。',
    '可以开发票吗？',
  ],
  '酒店': [
    '我预订了房间。',
    '几点退房？',
    'Wi-Fi 密码是多少？',
    '房间的空调坏了。',
    '可以帮我保管行李吗？',
  ],
  '学术交流': [
    '我是一名博士生，研究方向是水文气象。',
    '你的报告很有意思，能多讲讲方法吗？',
    '可以交换一下联系方式吗？',
    '我可以把论文发给你。',
    '我们以后有机会可以合作。',
  ],
  '紧急': [
    '请帮帮我。',
    '我需要看医生。',
    '请帮我叫救护车。',
    '我的护照丢了。',
    '请帮我报警。',
  ],
};

/// 演示脚本（测试用）：两个人轮流说，全部从同一路麦克风进来。
const demoFaceToFace = <Map<String, Object>>[
  {'speaker': 'interviewer', 'at': 0.5, 'text': 'Excuse me, could you tell me how to get to the train station?'},
  {'speaker': 'interviewer', 'at': 6.0, 'text': '往前走两个路口然后右转，大概十分钟。'},
  {'speaker': 'interviewer', 'at': 9.0, 'text': 'Thank you so much. Is there a coffee shop nearby?'},
  {'speaker': 'interviewer', 'at': 14.0, 'text': '火车站对面就有一家。'},
];
