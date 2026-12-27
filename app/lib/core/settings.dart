import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'util.dart';

/// 快捷键动作的中文名（设置页、检查配置里显示）。
const actionNames = <String, String>{
  'toggle_translation': '显示/隐藏 翻译框',
  'toggle_history': '显示/隐藏 历史框',
  'toggle_answer': '显示/隐藏 AI回答框',
  'toggle_assistant': '显示/隐藏 表达助手',
  'toggle_all': '显示/隐藏 全部浮窗',
  'ai_answer_now': 'AI 立即回答（当前/回溯的问题）',
  'toggle_auto_answer': '开关 自动回答',
  'history_prev': '回溯 上一个问题',
  'history_next': '回溯 下一个问题',
  'assistant_input': '表达助手 输入中文求英文',
  'assistant_help_now': '表达助手 立即给提示（卡壳）',
  'toggle_lock': '锁定/解锁 浮窗布局',
  'toggle_running': '开始/停止 会话（录音+识别）',
  'mock_toggle': '开始/结束 模拟面试',
  'mock_next': '模拟面试 下一题',
  'quick_phrases': '表达助手 显示应急表达（听不清/请重复）',
  'font_bigger': '浮窗字号 放大',
  'font_smaller': '浮窗字号 缩小',
  'hide_ui': '一键隐藏/恢复 全部界面（手机照常接收）',
  'save_expression': '收藏当前表达到 HydroSpeak',
};

/// 手机端可以左右滑动切换的页面。
const mobilePageNames = <String, String>{
  'caption': '翻译',
  'answer': 'AI 回答',
  'assistant': '表达助手',
  'history': '对话记录',
};

Map<String, dynamic> defaultSettings({bool mobile = false}) => {
  'general': {
    'mode': 'interview', // interview 面试 | meeting 会议
    'source_lang': 'en', // 对方说的语言
    'target_lang': 'zh', // 翻译成
    'domain': '', // 专业领域（提示词用），留空用默认的水文气象、冰冻圈等
    'screen_index': 0,
    'exclude_from_capture': true,
    'exclude_panel_from_capture': true,
    'auto_review': true,
    'translate_me': false,
    'auto_start': false,
    'start_minimized': false,
    'close_to_tray': true,
  },
  'translation': {
    'live_engine': 'local', // 灰色实时翻译：local 本地模型 | off
    'final_engine': 'llm', // 整句翻译：llm 大模型 | local 本地模型
    'local_model': 'hy-mt3-1.8b-q4',
    'local_device': 'auto', // auto 有独显就用 | cpu
    'live_min_words': 2,
    'display_mode': 'bilingual', // bilingual 双语 | zh 仅译文 | en 仅原文
    'term_highlight': true,
    'term_gloss': false,
  },
  'share': {'auto_hide_keywords': <String>[]},
  'audio': {'interviewer_device': 'default', 'mic_device': 'default', 'record': !mobile},
  'vad': {
    'silence_end_s': 0.6,
    'max_segment_s': 12.0,
    'min_speech_s': 0.3,
    'threshold_db': 9.0,
    'abs_floor_db': -52.0,
    'silero_threshold': 0.5,
  },
  'asr': {
    'backend': 'local', // local | dashscope | gummy | openai_compat
    'local': {'model': mobile ? 'sensevoice' : 'parakeet-v2', 'threads': mobile ? 4 : 4, 'partial_interval_s': mobile ? 0.9 : 0.6},
    'dashscope': {
      'api_key': '',
      'model': 'paraformer-realtime-v2',
      'vocabulary_id': '',
      'ws_url': 'wss://dashscope.aliyuncs.com/api-ws/v1/inference',
    },
    'gummy': {'model': 'gummy-realtime-v1'},
    'openai_compat': {
      'base_url': 'https://api.siliconflow.cn/v1',
      'api_key': '',
      'model': 'FunAudioLLM/SenseVoiceSmall',
    },
  },
  'llm': {
    'answer_provider': 'deepseek',
    'translate_provider': 'deepseek',
    'assistant_provider': '', // 表达助手、卡壳提示、模拟面试；留空与回答相同
    'fallback_provider': '', // 主服务商连不上时换这家
    'providers': <String, dynamic>{},
    'timeout_s': 30,
    // 本地小模型：没有配置大模型（或大模型连不上）时给这些用途用
    'local_model': 'qwen3.5-2b-q4',
    'local_roles': ['assistant'],
    'local_device': 'auto',
    // 没配置大模型时自动下载本地小模型（电脑端；手机端在“模型”页手动下载）
    'local_auto_download': !mobile,
  },
  'interview': {
    'candidate_name': '',
    'position': 'Postdoctoral researcher',
    'institution': '',
    'interviewers': '',
    'notes': '',
    'knowledge_max_chars': 20000,
  },
  'meeting': {'topic': '', 'my_role': '', 'notes': ''},
  'features': {
    'auto_answer': !mobile,
    'turn_gap_s': 1.0,
    'min_question_words': 4,
    'assistant_auto': !mobile,
    'stall_pause_s': 1.6,
    'long_pause_s': 3.2,
    'hint_cooldown_s': 10.0,
    'context_entries': 14,
    'answer_points': 4,
    'answer_opener': true,
    'answer_level': 'spoken', // spoken 简单口语 | academic 学术
    'pace_warn_high': 170,
    'pace_warn_low': 90,
  },
  'mock': {
    'num_questions': 8,
    'answer_end_silence_s': 3.5,
    'next_delay_s': 6.0,
    'feedback_each_turn': true,
    'speak_questions': true,
    'show_question_text': true,
    'tts_rate': 0.45,
    'focus': '综合：自我介绍、研究细节、方法、未来计划、与课题组的契合度',
  },
  'display': {
    'font_family': 'Microsoft YaHei UI',
    'translation_font_en': 17,
    'translation_font_zh': 20,
    'translation_lines': 2,
    'side_font': 12,
    'assistant_font': 14,
    'opacity': 0.62,
    'history_max_entries': 80,
    'show_hotkey_hints': true,
    // 开始会话时自动锁定浮窗（鼠标穿透）；默认不锁，结束会话后自动解锁
    'lock_on_start': false,
  },
  'hotkeys': {
    'toggle_translation': 'Ctrl+Alt+T',
    'toggle_history': 'Ctrl+Alt+H',
    'toggle_answer': 'Ctrl+Alt+A',
    'toggle_assistant': 'Ctrl+Alt+B',
    'toggle_all': 'Ctrl+Alt+O',
    'ai_answer_now': 'Ctrl+Alt+Space',
    'toggle_auto_answer': 'Ctrl+Alt+Q',
    'history_prev': 'Ctrl+Alt+PgUp',
    'history_next': 'Ctrl+Alt+PgDown',
    'assistant_input': 'Ctrl+Alt+E',
    'assistant_help_now': 'Ctrl+Alt+S',
    'toggle_lock': 'Ctrl+Alt+L',
    'toggle_running': 'Ctrl+Alt+R',
    'mock_toggle': 'Ctrl+Alt+M',
    'mock_next': 'Ctrl+Alt+N',
    'quick_phrases': 'Ctrl+Alt+P',
    'font_bigger': 'Ctrl+Alt+=',
    'font_smaller': 'Ctrl+Alt+-',
    'hide_ui': 'Ctrl+Alt+X',
    'save_expression': 'Ctrl+Alt+K',
  },
  'layout': <String, dynamic>{}, // 浮窗位置：key -> [x, y, w, h]（屏幕像素）
  'visible': {'translation': true, 'history': true, 'answer': true, 'assistant': true},
  'lan': {
    'enabled': true,
    'port': 8796,
    'token': '',
    'allow_control': true, // 手机上的按钮可以让电脑生成回答、求助
    'share_settings': true, // 手机可以从电脑导入大模型、术语表等设置
  },
  'models': {
    'mirror': 'https://hf-mirror.com', // 模型下载地址（国内镜像），失败自动换官方
    'dir': '', // 模型文件夹，留空用默认位置
  },
  'mobile': {
    'pages': ['caption', 'answer', 'assistant', 'history'],
    'enabled_pages': ['caption', 'answer', 'assistant', 'history'],
    'font_scale': 1.0,
    'show_me': false,
    'show_source': true,
    'caption_lines': 3,
    'keep_awake': true,
    'tts': false, // 同传时朗读译文
    'tts_rate': 0.5,
    // 连着电脑时音量下键 = 一键隐藏/恢复电脑界面，音量上键 = AI 立即回答
    'volume_keys': true,
    'last_host': '',
    'last_token': '',
  },
  // 联动（电脑端）：和 LitDesk、ResearchNote、HydroSpeak、ReviewMe 通过 LinkHub 文件夹交换数据
  'linkhub': {
    'enabled': true,
    'dir': '', // 联动目录，留空用 文档\LinkHub
    'auto_transcript': true, // 会议结束后把逐句记录发到 ResearchNote（放进时间重叠的会议）
    'auto_review_note': false, // 复盘或纪要写好后记进 ReviewMe 当天的复盘
    'activity': true, // 每次会话记进活动，ReviewMe 复盘时汇总
    'register_scheme': true, // 登记 interviewmate:// 链接（别的软件里点链接能打开记录或开始同传）
  },
  // 面对面翻译（手机竖屏）
  'f2f': {
    'my_lang': 'zh', // 我说的语言（下半屏显示成这种语言）
    'other_lang': 'en', // 对方说的语言（上半屏显示成这种语言）
    'mode': 'auto', // auto 按语言自动分谁在说 | manual 用按钮或音量键指定
    'tts_me': true, // 朗读我说的话的译文给对方听（朗读时暂停收音）
    'tts_other': false, // 朗读对方的话的译文（戴耳机时用）
    'tts_rate': 0.5,
    'font_scale': 1.0,
    'show_source': true, // 下半屏附带对方的原文（小字）
    'my_phrases': <String>[], // 自己加的常用句
  },
};

/// 设置：一棵 JSON 树，按点号路径读写，保存成 settings.json（先写临时文件再替换）。
class Settings extends ChangeNotifier {
  Settings(this.path, {this.mobile = false}) : data = defaultSettings(mobile: mobile);

  /// 测试或预览用，不读写文件。
  Settings.memory({this.mobile = false}) : path = '', data = defaultSettings(mobile: mobile);

  final String path;
  final bool mobile;
  Map<String, dynamic> data;

  Future<void> load() async {
    if (path.isEmpty) return;
    final f = File(path);
    if (await f.exists()) {
      try {
        final user = asMap(jsonDecode(await f.readAsString()));
        data = deepMerge(defaultSettings(mobile: mobile), user);
      } catch (e) {
        debugPrint('settings load error: $e');
        try {
          await f.copy('$path.bad');
        } catch (_) {}
      }
    } else {
      await save();
    }
    if (asStr(get('lan.token')).isEmpty) {
      set('lan.token', randomDigits(6));
      await save();
    }
  }

  // Serialize writes to the same temporary file (including simultaneous LAN and UI updates).
  Future<void> _writes = Future<void>.value();

  Future<void> save() {
    final next = _writes.then((_) => _saveNow());
    _writes = next.catchError((Object _) {});
    return next;
  }

  Future<void> _saveNow() async {
    if (path.isEmpty) return;
    final f = File(path);
    await f.parent.create(recursive: true);
    final tmp = File('$path.tmp');
    await tmp.writeAsString(const JsonEncoder.withIndent('  ').convert(data), flush: true);
    await tmp.rename(path);
  }

  /// 修改后保存并通知界面。
  Future<void> commit() async {
    notifyListeners();
    await save();
  }

  Object? get(String dotted, [Object? def]) {
    Object? cur = data;
    for (final part in dotted.split('.')) {
      if (cur is! Map || !cur.containsKey(part)) return def;
      cur = cur[part];
    }
    return cur ?? def;
  }

  String str(String dotted, [String def = '']) => asStr(get(dotted), def);

  int integer(String dotted, [int def = 0]) => asInt(get(dotted), def);

  double number(String dotted, [double def = 0]) => asDouble(get(dotted), def);

  bool flag(String dotted, [bool def = false]) => asBool(get(dotted), def);

  List<String> strings(String dotted) => [for (final v in asList(get(dotted))) asStr(v)];

  Map<String, dynamic> section(String dotted) => asMap(get(dotted));

  void set(String dotted, Object? value) {
    final parts = dotted.split('.');
    Map<String, dynamic> cur = data;
    for (final part in parts.take(parts.length - 1)) {
      final next = cur[part];
      if (next is Map<String, dynamic>) {
        cur = next;
      } else {
        final m = next is Map ? asMap(next) : <String, dynamic>{};
        cur[part] = m;
        cur = m;
      }
    }
    cur[parts.last] = value;
  }

  bool get meetingMode => str('general.mode') == 'meeting';
}
