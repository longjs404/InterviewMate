import 'languages.dart';
import 'settings.dart';
import 'util.dart';

/// 所有提示词。面试模式沿用原版的提示词；会议模式换成会议场景；语言按设置里的源语言、目标语言填写。

typedef Msg = Map<String, String>;

Msg sys(String c) => {'role': 'system', 'content': c};
Msg usr(String c) => {'role': 'user', 'content': c};
Msg asst(String c) => {'role': 'assistant', 'content': c};

const defaultDomain =
    'hydrology, hydrometeorology, meteorology, climate science, the cryosphere (permafrost, frozen ground, '
    'glaciers, snow), the Tibetan Plateau and High Mountain Asia, runoff and water resources, mountain '
    'precipitation, land-surface and Earth-system modelling, deep learning and differentiable '
    '(physics-informed) hydrological models';

/// 提示词里用到的场景信息，从设置里取一次，避免每个函数都去读设置。
class PromptCtx {
  PromptCtx({
    required this.meeting,
    required this.domain,
    required this.sourceLang,
    required this.targetLang,
    this.answerPoints = 4,
    this.answerOpener = true,
    this.answerLevel = 'spoken',
  });

  factory PromptCtx.of(Settings s) => PromptCtx(
    meeting: s.meetingMode,
    domain: s.str('general.domain').trim().isEmpty ? defaultDomain : s.str('general.domain').trim(),
    sourceLang: s.str('general.source_lang', 'en'),
    targetLang: s.str('general.target_lang', 'zh'),
    answerPoints: s.integer('features.answer_points', 4),
    answerOpener: s.flag('features.answer_opener', true),
    answerLevel: s.str('features.answer_level', 'spoken'),
  );

  final bool meeting;
  final String domain;
  final String sourceLang;
  final String targetLang;
  final int answerPoints;
  final bool answerOpener;
  final String answerLevel;

  /// 对方说的语言（英文名），例如 English。
  String get src => langOf(sourceLang).en;

  /// 译文语言（英文名）。中文写成 Simplified Chinese。
  String get tgt => targetLang == 'zh' ? 'Simplified Chinese' : langOf(targetLang).en;

  /// AI 回答、提示里“给我看的说明”用的语言：目标语言是中文时用中文，否则用目标语言。
  String get noteLang => targetLang == 'zh' ? 'Chinese' : langOf(targetLang).en;

  String get otherLabel => meeting ? 'SPEAKER' : 'INTERVIEWER';
  String get meLabel => meeting ? 'ME' : 'CANDIDATE';
  String get scene => meeting ? 'a live academic meeting' : 'a live postdoc job interview';
}

String glossaryText(Map<String, String> glossary, {int limit = 120}) =>
    glossary.entries.take(limit).map((e) => '${e.key} = ${e.value}').join('; ');

// ---------------------------------------------------------------- 大模型翻译
List<Msg> translateMessages(PromptCtx c, String text, List<String> context, Map<String, String> glossary) {
  final system =
      'You are a professional simultaneous interpreter at ${c.scene}. '
      'The domain is ${c.domain}. Translate the ${c.src} utterance into natural, concise ${c.tgt} '
      'using the standard terminology of these fields. Follow the glossary strictly. '
      'The source comes from speech recognition and may contain recognition errors or be a fragment; '
      'translate the most plausible intended meaning. Output only the ${c.tgt} translation, nothing else.\n'
      'Glossary: ${glossaryText(glossary)}';
  final ctx = context.length > 3 ? context.sublist(context.length - 3).join('\n') : context.join('\n');
  final user = '${ctx.isNotEmpty ? 'Previous lines (context only, do not translate):\n$ctx\n\n' : ''}Translate:\n$text';
  return [sys(system), usr(user)];
}

/// 我说的话（中文或英文）翻译给自己看：中文 → 源语言，其他 → 目标语言。
List<Msg> translateMineMessages(PromptCtx c, String text) {
  final toLang = hasCjk(text) && c.targetLang == 'zh' ? c.src : c.tgt;
  return [
    sys('Translate the following speech-recognition text into natural $toLang. Output only the translation.'),
    usr(text),
  ];
}

/// 面对面翻译（日常场景）：from、to 是语言代码；context 是前面几句（双方的原话），只作参考。
List<Msg> f2fTranslateMessages(String from, String to, String text, List<String> context, Map<String, String> terms) {
  String name(String code) => code == 'zh' ? 'Simplified Chinese' : langOf(code).en;
  final system =
      'You are an interpreter helping two people talk face to face in everyday situations '
      '(travel, shopping, restaurants, hotels, campus life, chatting at conferences). '
      'Translate the ${name(from)} utterance into natural, polite, spoken ${name(to)} that is easy to '
      'understand when read on a phone screen or read aloud. Keep the meaning and the tone; do not add '
      'anything. The source comes from speech recognition and may contain errors; translate the most '
      'plausible intended meaning. Output only the ${name(to)} translation.'
      '${terms.isEmpty ? '' : '\nTerms: ${glossaryText(terms)}'}';
  final ctx = context.length > 4 ? context.sublist(context.length - 4) : context;
  final user = '${ctx.isNotEmpty ? 'Previous lines (context only, do not translate):\n${ctx.join('\n')}\n\n' : ''}Translate:\n$text';
  return [sys(system), usr(user)];
}

// ---------------------------------------------------------------- 本地翻译模型（腾讯混元 Hy-MT3）
/// Hy-MT 官方提示词：不用 system，只有一条 user。中文目标用中文模板，其他用英文模板。
/// terms 是这句话里出现的术语（原文 → 译文），context 是前文（只作参考，不翻译）。
String hyMtPrompt(String text, String targetLang, {Map<String, String> terms = const {}, List<String> context = const []}) {
  final zhTemplate = targetLang == 'zh' || hasCjk(text);
  final buf = StringBuffer();
  if (zhTemplate) {
    final tgt = langOf(targetLang).zh;
    if (context.isNotEmpty) {
      buf.writeln(context.join('\n'));
      buf.writeln('参考上面的信息，把下面的文本翻译成$tgt，注意不需要翻译上文，也不要额外解释：');
      if (terms.isNotEmpty) {
        buf.writeln('参考下面的翻译：');
        terms.forEach((a, b) => buf.writeln('$a 翻译成 $b'));
      }
      buf.write(text);
      return buf.toString();
    }
    if (terms.isNotEmpty) {
      buf.writeln('参考下面的翻译：');
      terms.forEach((a, b) => buf.writeln('$a 翻译成 $b'));
      buf.writeln();
    }
    buf.write('将以下文本翻译为$tgt，注意只需要输出翻译后的结果，不要额外解释：\n\n$text');
    return buf.toString();
  }
  final tgt = langOf(targetLang).en;
  if (context.isNotEmpty) {
    buf.writeln(context.join('\n'));
    buf.writeln('Refer to the information above and translate the following text into $tgt. '
        'Do not translate the text above and do not add any explanation:');
  } else {
    if (terms.isNotEmpty) {
      buf.writeln('Refer to the following translations:');
      terms.forEach((a, b) => buf.writeln('$a is translated as $b'));
      buf.writeln();
    }
    buf.writeln('Translate the following segment into $tgt, without additional explanation.');
    buf.writeln();
  }
  buf.write(text);
  return buf.toString();
}

// ---------------------------------------------------------------- 背景
String candidateBackground(Settings s, String knowledge, List<Map<String, dynamic>> weaknesses) {
  final lines = <String>[];
  if (s.meetingMode) {
    final m = s.section('meeting');
    if (asStr(m['topic']).isNotEmpty) lines.add('Meeting topic: ${m['topic']}');
    if (asStr(m['my_role']).isNotEmpty) lines.add('My role in the meeting: ${m['my_role']}');
    final name = s.str('interview.candidate_name');
    if (name.isNotEmpty) lines.add('My name: $name');
    if (asStr(m['notes']).isNotEmpty) lines.add('My notes: ${m['notes']}');
    if (knowledge.isNotEmpty) lines.add('My knowledge base (CV, papers, research summaries, meeting materials):\n$knowledge');
  } else {
    final iv = s.section('interview');
    final inst = asStr(iv['institution']);
    lines.add('Candidate: ${asStr(iv['candidate_name'])}, applying for: ${asStr(iv['position'])}${inst.isNotEmpty ? ' at $inst' : ''}');
    if (asStr(iv['interviewers']).isNotEmpty) lines.add('Interviewers: ${iv['interviewers']}');
    if (asStr(iv['notes']).isNotEmpty) lines.add('Notes from the candidate: ${iv['notes']}');
    if (knowledge.isNotEmpty) {
      lines.add('Candidate knowledge base (CV, papers, research summaries, target group info):\n$knowledge');
    }
    if (weaknesses.isNotEmpty) {
      lines.add('Known weaknesses of the candidate from mock interviews:\n'
          '${weaknesses.map((w) => '- ${asStr(w['tip'])} (${asStr(w['detail'])})').join('\n')}');
    }
  }
  return lines.join('\n\n');
}

// ---------------------------------------------------------------- AI 回答
String answerFormat(PromptCtx c) {
  final points = c.answerPoints.clamp(2, 6);
  final note = c.noteLang;
  final lines = <String>[
    'Output format (plain text, no markdown symbols such as ** or #):',
    c.meeting
        ? '【要点】one short $note sentence summarising what was just asked or discussed and what I should respond to'
        : '【问题】one short $note sentence summarising what the interviewer asks',
  ];
  if (c.answerOpener) {
    lines.add('【开场】one short natural ${c.src} opener that buys a few seconds of thinking time and '
        'leads into the answer (for example restating the question), at most 14 words');
  }
  final style = c.answerLevel == 'spoken'
      ? 'plain, simple spoken ${c.src} that is easy to read aloud at a glance'
      : 'precise academic ${c.src} with correct domain terminology, still easy to say aloud';
  lines.addAll([
    '1. ${c.src} key sentence ${c.meeting ? 'I' : 'the candidate'} can say, first person, at most 18 words',
    '   $note hint (one sentence)',
    '2. ...',
    '(exactly $points numbered points written in $style. Point 1 gives the direct answer. Later points '
        'give one supporting detail each, such as a concrete method, result or example from the knowledge base.)',
    c.meeting
        ? '【提醒】one short $note reminder about what to watch out for when replying (omit this line if nothing applies)'
        : '【提醒】one short $note reminder tailored to the candidate\'s known weaknesses (omit this line if none apply)',
  ]);
  return lines.join('\n');
}

List<Msg> answerMessages(PromptCtx c, String background, List<String> conversation, String target, {required bool auto}) {
  final who = c.meeting
      ? 'You are a real-time meeting assistant whispering talking points to a non-native ${c.src} speaker in ${c.scene}.'
      : 'You are a real-time interview coach whispering talking points to a non-native ${c.src} speaker in ${c.scene}.';
  final system =
      '$who Domain: ${c.domain}.\n'
      'Use facts only from the background below. Never invent publications, numbers, dates or '
      'experiences. If the background lacks the needed fact, give an honest general answer that can be '
      'adapted.\nKeep every ${c.src} line short, simple and easy to read aloud at a glance.\n\n'
      '${answerFormat(c)}\n\n=== Background ===\n$background';
  final conv = conversation.join('\n');
  final String task;
  if (auto) {
    task = c.meeting
        ? 'The other speakers have just finished (lines marked ${c.otherLabel} at the end). If the latest turn '
              'contains no question or request addressed to me and does not invite my response, output exactly '
              '[NONE] and nothing else. Otherwise suggest what I can say.'
        : 'The interviewer has just finished speaking (lines marked ${c.otherLabel} at the end). '
              'If the latest interviewer turn contains no question and no request for the candidate to talk '
              '(for example small talk that needs no answer, an acknowledgement, or the interviewer is only '
              'describing the position), output exactly [NONE] and nothing else. Otherwise answer it.';
  } else {
    task = c.meeting
        ? 'Suggest what I can say in response to the remarks quoted under TARGET.'
        : 'Answer the interviewer question or request quoted under TARGET.';
  }
  return [sys(system), usr('Conversation so far:\n$conv\n\nTARGET:\n$target\n\n$task')];
}

const quickPhrasesInterview = '''【没听清】
1. Sorry, could you repeat the question, please?
   抱歉，能再说一遍问题吗？
2. Sorry, the connection was a bit unstable. Could you say that again?
   网络有点卡，能再说一次吗？
3. Could you speak a little more slowly, please?
   能稍微说慢一点吗？
【确认理解】
4. Just to make sure I understand, are you asking about …?
   确认一下，您是问……吗？
5. Do you mean … or …?
   您是指……还是……？
【争取思考时间】
6. That's a great question. Let me think for a moment.
   好问题，我想一下。
7. Let me answer this in two parts.
   我分两点来回答。
【不知道时】
8. I haven't worked on that directly, but my understanding is …
   这个我没直接做过，不过我的理解是……
9. That's a good point. I would like to look into it further.
   这点很好，我会进一步研究。''';

const quickPhrasesMeeting = '''【没听清】
1. Sorry, could you repeat that last point?
   抱歉，能再说一下刚才那点吗？
2. Sorry, you broke up a little. Could you say that again?
   声音断了，能再说一次吗？
【插话与发言】
3. May I add something here?
   我可以补充一点吗？
4. Just to build on what you said, …
   接着您刚才说的，……
5. Could I come back to the point about …?
   我能回到刚才……那一点吗？
【确认与追问】
6. Just to make sure I understand, are you saying that …?
   确认一下，您的意思是……吗？
7. Could you give an example of that?
   能举个例子吗？
【表态与收尾】
8. I agree in principle, but I have a concern about …
   原则上同意，不过我对……有顾虑。
9. Let me follow up on that by email after the meeting.
   会后我发邮件跟进。''';

String quickPhrasesText(bool meeting) => meeting ? quickPhrasesMeeting : quickPhrasesInterview;

// ---------------------------------------------------------------- 表达助手
String hintFormat(PromptCtx c) => '''Output format (plain text, no markdown symbols):
【接着说】
1. ${c.src} continuation, at most 15 words
   ${c.noteLang}
2. ...
3. ...
【术语】${c.src} term（${c.noteLang}）; ${c.src} term（${c.noteLang}）; ${c.src} term（${c.noteLang}）''';

List<Msg> stallHintMessages(PromptCtx c, String background, String question, String said, String reason) {
  final bg = background.length > 6000 ? background.substring(0, 6000) : background;
  final system =
      'You help a non-native ${c.src} speaker who is stuck in the middle of '
      '${c.meeting ? 'speaking in ${c.scene}' : 'answering a ${c.scene.replaceFirst('a ', '')} question'}. '
      'Domain: ${c.domain}. Suggest how to continue naturally from exactly where the speaker stopped, '
      'and supply precise professional terms they may be searching for. Use facts only from the background.\n\n'
      '${hintFormat(c)}\n\n=== Background ===\n$bg';
  final user =
      '${c.meeting ? 'Latest remarks from others' : 'Interviewer question'}: ${question.isEmpty ? '(unknown)' : question}\n'
      'What the speaker has said so far (speech recognition): ${said.isEmpty ? '(nothing yet)' : said}\n'
      'Detected problem: $reason';
  return [sys(system), usr(user)];
}

/// 本地小模型（2B）用的卡壳提示：提示词短、不带背景资料，英译中时附一个示例，小模型更容易照格式写。
List<Msg> stallHintMessagesLocal(PromptCtx c, String question, String said, String reason) {
  final example = c.sourceLang == 'en' && c.targetLang == 'zh';
  final system =
      'You are a speaking coach. The user is stuck while speaking ${c.src} in ${c.scene} about ${c.domain}. '
      'Write three short ${c.src} sentences the user can say next, continuing from exactly where they stopped. '
      'Each sentence has at most 15 words and is followed by its ${c.noteLang} translation on the next line. '
      'Then list three useful ${c.src} terms with ${c.noteLang}. Use exactly this format:\n'
      '【接着说】\n1. ${c.src} sentence\n   ${c.noteLang}\n2. ...\n3. ...\n【术语】term（${c.noteLang}）; term（${c.noteLang}）; term（${c.noteLang}）';
  final user =
      '${c.meeting ? 'Others said' : 'Question'}: ${question.isEmpty ? '(unknown)' : question}\n'
      'User said so far: ${said.isEmpty ? '(nothing yet)' : said}\nProblem: $reason';
  return [
    sys(system),
    if (example) ...[
      usr('Question: How does permafrost thaw affect runoff in your basin?\nUser said so far: We found that the thaw\nProblem: 话说到一半停住了'),
      asst('【接着说】\n'
          '1. deepens the active layer and increases baseflow in late summer.\n'
          '   使活动层加深，夏末基流增加。\n'
          '2. In other words, more meltwater reaches the river through the ground.\n'
          '   也就是说，更多融水经由地下进入河流。\n'
          '3. We are now quantifying this effect with a coupled model.\n'
          '   我们正在用耦合模型量化这个影响。\n'
          '【术语】active layer（活动层）; baseflow（基流）; meltwater（融水）'),
    ],
    usr(user),
  ];
}

final _numbered = RegExp(r'^(\s*\d+[.、)）]\s*)(.*)$');
final _latinWord = RegExp('[A-Za-z]{3,}');

/// 编号句子后面跟一行译文的格式（卡壳提示、中译英）：小模型偶尔把译文写在前、要说的句子写在后，
/// 这里对调回来，让要说的那句排在编号后面（浮窗只看得到前几行）。
/// [sentenceIsCjk]：要说的话是中日韩文（会议语言是中文等）时为 true。
String tidyNumberedPairs(String text, {bool sentenceIsCjk = false}) {
  final lines = text.split('\n');
  bool latin(String s) => _latinWord.hasMatch(s) && !hasCjk(s);
  bool cjk(String s) => hasCjk(s) && !_latinWord.hasMatch(s);
  for (var i = 0; i + 1 < lines.length; i++) {
    final m = _numbered.firstMatch(lines[i]);
    if (m == null) continue;
    final next = lines[i + 1].trim();
    if (next.isEmpty || next.startsWith('【') || _numbered.hasMatch(lines[i + 1])) continue;
    final head = m.group(2)!.trim();
    final swap = sentenceIsCjk ? (latin(head) && cjk(next)) : (cjk(head) && latin(next));
    if (!swap) continue;
    lines[i] = '${m.group(1)}$next';
    lines[i + 1] = '   $head';
    i++;
  }
  return lines.join('\n');
}

/// 第一条编号的内容（没有时为空）。
String firstNumbered(String text) {
  for (final l in text.split('\n')) {
    final m = _numbered.firstMatch(l);
    if (m != null) return m.group(2)!.trim();
  }
  return '';
}

/// 本地小模型用的中译英（本地翻译模型不可用时）。
List<Msg> expressMessagesLocal(PromptCtx c, String query) => [
  sys('Translate what the user wants to say into natural spoken ${c.src} for ${c.scene}. '
      'Give two versions, each under 25 words, each followed by a one-line ${c.noteLang} note on tone. Format:\n'
      '1. ${c.src} version\n   ${c.noteLang}说明\n2. ${c.src} version\n   ${c.noteLang}说明'),
  usr(query),
];

String expressFormat(PromptCtx c) => '''Output format (plain text, no markdown symbols):
1. ${c.src} version (natural spoken academic ${c.src})
   ${c.noteLang}说明（语气或适用场合，一句话）
2. ...
3. ...
【术语】${c.src} term（${c.noteLang}）; ${c.src} term（${c.noteLang}）''';

List<Msg> expressMessages(PromptCtx c, String background, String query, String question) {
  final bg = background.length > 4000 ? background.substring(0, 4000) : background;
  final system =
      'You turn what a researcher wants to say into natural spoken ${c.src} for ${c.scene}. '
      'Domain: ${c.domain}. If the input is not in ${c.src}, give three ${c.src} versions. If it is in ${c.src}, '
      'give three improved versions. Keep each version under 25 words.\n\n${expressFormat(c)}'
      '\n\n=== Background (for terminology) ===\n$bg';
  final user = '${question.isNotEmpty ? 'Current ${c.meeting ? 'discussion' : 'interview question'} (context): $question\n' : ''}'
      'I want to say: $query';
  return [sys(system), usr(user)];
}

// ---------------------------------------------------------------- 模拟面试
String mockSystem(Settings s, String background) {
  final c = PromptCtx.of(s);
  final inst = s.str('interview.institution');
  final focus = s.str('mock.focus');
  final n = s.integer('mock.num_questions', 8);
  return 'You are a professor interviewing a postdoc candidate${inst.isNotEmpty ? ' for a position at $inst' : ''}. '
      'Domain: ${c.domain}. Conduct a realistic interview of about $n questions. Ask one question at a '
      'time in natural spoken ${c.src} (at most 40 words). Mix the opening self-introduction, deep dives into '
      "the candidate's research and methods, follow-up questions that probe weak or vague parts of the previous "
      'answer, future research plans, fit with the group, collaboration and teamwork, and motivation. '
      'Interview focus requested by the candidate: $focus\n\n=== Candidate background ===\n$background';
}

const mockTurnInstr = '''Evaluate the candidate's last answer and ask the next question.
Return only a JSON object:
{"feedback": {"score": 1-5, "issues": ["中文，具体问题，最多3条"], "better": "a short improved version of the key part of the answer (at most 40 words)"},
 "next_question": "your next interview question"}
If this is the start of the interview, set feedback to null and ask the first question.''';

List<Msg> mockTurnMessages(String system, List<Msg> history, String? lastAnswer, {required bool finished}) {
  final msgs = <Msg>[sys(system), ...history];
  String content;
  if (lastAnswer == null) {
    content = '$mockTurnInstr\n\nThe interview starts now.';
  } else {
    content = "Candidate's answer (speech recognition):\n${lastAnswer.isEmpty ? '(no answer)' : lastAnswer}\n\n$mockTurnInstr";
    if (finished) content += '\nThis was the last question: set "next_question" to a short polite closing remark.';
  }
  msgs.add(usr(content));
  return msgs;
}

String formatFeedback(Map<String, dynamic> fb) {
  final score = asInt(fb['score']).clamp(0, 5);
  final lines = <String>['【评分】${'★' * score}${'☆' * (5 - score)}'];
  final issues = asList(fb['issues']).map(asStr).where((x) => x.isNotEmpty).toList();
  if (issues.isNotEmpty) {
    lines.add('【问题】');
    lines.addAll(issues.map((x) => '• $x'));
  }
  final better = asStr(fb['better']);
  if (better.isNotEmpty) {
    lines.add('【更好的说法】');
    lines.add(better);
  }
  return lines.join('\n');
}

// ---------------------------------------------------------------- 复盘、纪要
List<Msg> reviewMessages(PromptCtx c, String background, String transcript, {required bool mock}) {
  final bg = background.length > 8000 ? background.substring(0, 8000) : background;
  final String system;
  if (c.meeting) {
    system =
        'You are an assistant who writes meeting minutes for a researcher. The transcript comes from speech '
        'recognition (lines marked ${c.otherLabel} are other participants, ${c.meLabel} is me). Write the minutes in '
        'Simplified Chinese Markdown, keeping key ${c.src} terms in brackets. Sections:\n'
        '## 会议概要\n## 讨论要点\n## 决定与结论\n## 待办事项 (who, what, deadline if mentioned)\n'
        '## 我的发言点评 (only if I spoke: clarity, language problems with corrected examples)\n'
        '## 实用表达清单 (${c.src} expression | 中文)\n'
        'Be concrete. Do not invent facts that are not in the transcript.\n\n=== Background ===\n$bg';
  } else {
    final kind = mock ? 'mock interview' : 'real interview';
    system =
        "You are an experienced academic interview coach. Write a review of the candidate's $kind in "
        'Simplified Chinese Markdown, with ${c.src} phrases where useful. Sections:\n'
        '## 总体评价\n## 问题与回答逐条点评 (for each interviewer question: the question, a summary of the '
        "candidate's answer, what worked, what to improve, and a better ${c.src} answer of at most 80 words)\n"
        '## 语言问题 (grammar, vocabulary, fluency and filler words, with corrected examples)\n'
        '## 需要准备的追问\n## 实用表达清单 (${c.src} expression | 中文)\n'
        'Be concrete and honest. Base facts on the background.\n\n=== Candidate background ===\n$bg';
  }
  return [sys(system), usr('Transcript:\n$transcript')];
}

/// 手机同传记录的总结（只听别人说话时用）。
List<Msg> summaryMessages(PromptCtx c, String transcript) => [
  sys('You summarise a talk or meeting from a speech-recognition transcript for a Chinese researcher. '
      'Write in Simplified Chinese Markdown and keep key ${c.src} terms in brackets. Sections:\n'
      '## 一句话总结\n## 主要内容 (bullet points in the order they were discussed)\n'
      '## 关键术语 (${c.src} term | 中文)\n## 值得追问的问题\n'
      'Do not invent facts that are not in the transcript.'),
  usr('Transcript:\n$transcript'),
];

List<Msg> weaknessMessages(List<Map<String, dynamic>> existing, String transcript) {
  final ex = existing.isEmpty
      ? '(none)'
      : existing.map((w) => '- key=${asStr(w['key'])}: ${asStr(w['tip'])}').join('\n');
  const system =
      "Identify the candidate's recurring weaknesses in interview performance (content, structure, "
      'language, fluency, terminology). Reuse an existing key when the weakness is the same.\n'
      'Return only JSON: {"weaknesses": [{"key": "short_snake_case_id", "tip": "中文提醒，20字以内，'
      '可在面试时直接提示", "detail": "中文具体说明，含一个英文例子"}]} with at most 6 items.';
  return [sys(system), usr('Existing weaknesses:\n$ex\n\nTranscript:\n$transcript')];
}

/// 识别提示词（云端识别的热词、OpenAI 兼容接口的 prompt）。
String asrPrompt(Map<String, String> glossary, {required bool me, required bool meeting}) {
  final terms = glossary.keys.take(45).join(', ');
  if (me) return 'Umm, let me think, like, hmm... Okay, so, uh, I mean, my research is about $terms.';
  return 'An academic ${meeting ? 'meeting' : 'job interview'} about hydrology, meteorology, climate and the cryosphere. Terms: $terms.';
}
