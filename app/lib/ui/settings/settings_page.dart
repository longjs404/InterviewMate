import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../../app/services.dart';
import '../../core/knowledge.dart';
import '../../core/languages.dart';
import '../../core/linkhub.dart';
import '../../core/live_state.dart';
import '../../core/settings.dart';
import '../../core/util.dart';
import '../../models/catalog.dart';
import '../common.dart';
import '../panel_painter.dart';
import '../panels.dart';
import 'fields.dart';
import 'glossary_section.dart';
import 'hotkey_section.dart';
import 'llm_section.dart';

class _Section {
  const _Section(this.id, this.title, this.icon);

  final String id;
  final String title;
  final IconData icon;
}

/// 设置页：左侧分类，右侧表单；改动先存在草稿里，点“保存”后统一生效。
class SettingsPage extends StatefulWidget {
  const SettingsPage(this.app, {super.key, this.initial});

  final AppServices app;
  final String? initial;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  late final Draft d = Draft(widget.app.settings)..addListener(_redraw);
  late String _cur = widget.initial ?? _sections.first.id;

  AppServices get app => widget.app;

  bool get win => Platform.isWindows;

  List<_Section> get _sections => [
    const _Section('general', '常规', Icons.tune),
    if (!app.desktop) const _Section('mobile', '手机显示', Icons.phone_android),
    const _Section('asr', '语音识别', Icons.mic_none),
    const _Section('translation', '翻译', Icons.translate),
    const _Section('llm', '大模型', Icons.smart_toy_outlined),
    const _Section('features', 'AI 回答与助手', Icons.lightbulb_outline),
    if (app.desktop) const _Section('mock', '模拟面试', Icons.record_voice_over_outlined),
    const _Section('profile', '面试与会议信息', Icons.badge_outlined),
    const _Section('glossary', '术语表', Icons.menu_book_outlined),
    if (win) const _Section('hotkeys', '快捷键', Icons.keyboard_outlined),
    if (app.desktop) const _Section('display', '浮窗显示', Icons.picture_in_picture_alt_outlined),
    if (win) const _Section('share', '共享屏幕', Icons.screen_share_outlined),
    if (app.desktop) const _Section('lan', '手机连接', Icons.wifi),
    if (app.desktop) const _Section('linkhub', '联动', Icons.hub_outlined),
    const _Section('advanced', '高级', Icons.settings_outlined),
  ];

  void _redraw() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    d.removeListener(_redraw);
    super.dispose();
  }

  Future<void> _save() async {
    final s = app.settings;
    s.data = asMap(deepCopy(d.s.data));
    await s.commit();
    final msg = await app.applySettings();
    d.reset(s);
    if (mounted) toast(context, msg);
  }

  Widget _saveBar() => AnimatedContainer(
    duration: const Duration(milliseconds: 150),
    height: d.dirty ? 56 : 0,
    child: d.dirty
        ? Material(
            color: const Color(0xFFEEF2FF),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(
                children: [
                  const Icon(Icons.edit_note, color: AppColors.primary),
                  const SizedBox(width: 8),
                  const Expanded(child: Text('有未保存的修改')),
                  TextButton(onPressed: () => d.reset(app.settings), child: const Text('撤销')),
                  const SizedBox(width: 8),
                  FilledButton.icon(onPressed: _save, icon: const Icon(Icons.save_outlined, size: 18), label: const Text('保存')),
                ],
              ),
            ),
          )
        : const SizedBox(),
  );

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= 760;
    if (!wide) {
      // 手机：分类列表，点进去编辑
      return Column(
        children: [
          Expanded(
            child: ListView(
              children: [
                for (final s in _sections)
                  ListTile(
                    leading: Icon(s.icon),
                    title: Text(s.title),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => ListenableBuilder(
                          listenable: d,
                          builder: (context, _) => Scaffold(
                            appBar: AppBar(title: Text(s.title)),
                            body: Column(
                              children: [
                                Expanded(
                                  child: SingleChildScrollView(
                                    padding: const EdgeInsets.all(16),
                                    child: KeyedSubtree(key: ValueKey('${s.id}/${d.gen}'), child: _body(s.id)),
                                  ),
                                ),
                                _saveBar(),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          _saveBar(),
        ],
      );
    }
    return Column(
      children: [
        Expanded(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                width: 180,
                child: ListView(
                  padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 8),
                  children: [
                    for (final s in _sections)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 1),
                        child: ListTile(
                          dense: true,
                          selected: s.id == _cur,
                          selectedTileColor: const Color(0xFFE8EEFF),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                          leading: Icon(s.icon, size: 20),
                          title: Text(s.title, style: const TextStyle(fontSize: 14)),
                          onTap: () => setState(() => _cur = s.id),
                        ),
                      ),
                  ],
                ),
              ),
              const VerticalDivider(width: 1),
              Expanded(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(24, 16, 24, 24),
                  child: Align(
                    alignment: Alignment.topLeft,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 860),
                      child: KeyedSubtree(key: ValueKey('$_cur/${d.gen}'), child: _body(_cur)),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        _saveBar(),
      ],
    );
  }

  Map<String, String> get _langs => {for (final l in languages) l.code: '${l.zh}（${l.en}）'};

  Widget _col(List<Widget> children) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children);

  Widget _body(String id) => switch (id) {
    'general' => _general(),
    'mobile' => _mobile(),
    'asr' => _asr(),
    'translation' => _translation(),
    'llm' => LlmSection(d),
    'features' => _features(),
    'mock' => _mock(),
    'profile' => _profile(),
    'glossary' => GlossaryEditor(path: app.paths.glossary, onSaved: app.ctl.reloadGlossary),
    'hotkeys' => HotkeySection(d, shell: app.shell, saved: app.settings),
    'display' => _display(),
    'share' => _share(),
    'lan' => _lan(),
    'linkhub' => _linkhub(),
    _ => _advanced(),
  };

  // ---------------------------------------------------------------- 各分类
  Widget _general() => _col([
    ChoiceField(d, 'general.mode', '使用场景', const {'interview': '面试（回答面试官的问题）', 'meeting': '会议（听发言、给回应建议、出纪要）'}),
    ChoiceField(d, 'general.source_lang', '对方说的语言', _langs),
    ChoiceField(d, 'general.target_lang', '翻译成', _langs),
    TextSetting(d, 'general.domain', '专业领域', hint: '留空用默认：水文、气象、冰冻圈、遥感、机器学习', help: '写进提示词，让翻译和回答用对专业术语'),
    SwitchField(d, 'general.auto_review', app.desktop ? '结束后自动生成复盘（面试）或纪要（会议）' : '结束后自动生成纪要', def: true),
    if (app.desktop) SwitchField(d, 'general.translate_me', '也翻译我自己说的话'),
    if (win) ...[
      const GroupTitle('启动与托盘'),
      SwitchField(d, 'general.auto_start', '打开程序后自动开始会话'),
      SwitchField(d, 'general.start_minimized', '启动时主界面隐藏到托盘'),
      SwitchField(d, 'general.close_to_tray', '关闭主界面时隐藏到托盘（从托盘菜单退出）', def: true),
    ],
  ]);

  Widget _mobile() {
    final order = d.s.strings('mobile.pages');
    for (final k in mobilePageNames.keys) {
      if (!order.contains(k)) order.add(k);
    }
    final enabled = d.s.strings('mobile.enabled_pages').toSet();
    return _col([
      const Hint('看翻译时左右滑动切换页面。勾选要显示的页面，按住右边的把手拖动调整顺序；第一页是打开时默认显示的页面。'),
      const SizedBox(height: 8),
      ReorderableListView(
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        buildDefaultDragHandles: false,
        onReorderItem: (a, b) {
          final item = order.removeAt(a);
          order.insert(b, item);
          d.set('mobile.pages', order);
        },
        children: [
          for (var i = 0; i < order.length; i++)
            ListTile(
              key: ValueKey(order[i]),
              contentPadding: EdgeInsets.zero,
              leading: Checkbox(
                value: enabled.contains(order[i]),
                onChanged: (v) {
                  final e = {...enabled};
                  if (v == true) {
                    e.add(order[i]);
                  } else if (e.length > 1) {
                    e.remove(order[i]);
                  }
                  d.set('mobile.enabled_pages', [for (final k in order) if (e.contains(k)) k]);
                },
              ),
              title: Text(mobilePageNames[order[i]] ?? order[i]),
              subtitle: Text(switch (order[i]) {
                'caption' => '全屏大字显示原文和译文',
                'answer' => 'AI 给出的回答要点',
                'assistant' => '卡壳提示、中译英、应急表达',
                _ => '完整的对话和译文',
              }),
              trailing: ReorderableDragStartListener(index: i, child: const Icon(Icons.drag_handle)),
            ),
        ],
      ),
      const GroupTitle('翻译页'),
      NumberSetting(d, 'mobile.caption_lines', '显示最近几句', min: 1, max: 8),
      SwitchField(d, 'mobile.show_source', '显示原文（关闭后只看译文，字更大）', def: true),
      SwitchField(d, 'mobile.show_me', '显示我正在说的话（连接电脑时）'),
      NumberSetting(d, 'mobile.font_scale', '字体缩放', min: 0.5, max: 3, decimals: 1),
      const GroupTitle('其他'),
      SwitchField(d, 'mobile.keep_awake', '看翻译时屏幕常亮', def: true),
      SwitchField(
        d,
        'mobile.volume_keys',
        '音量键遥控电脑',
        def: true,
        help: '连着电脑看翻译时：音量下键 = 一键隐藏 / 恢复电脑上的全部界面（手机照常显示翻译），音量上键 = AI 立即回答。面对面翻译时：音量下键 = 我说，音量上键 = 对方说。',
      ),
      SwitchField(d, 'mobile.tts', '手机同传时朗读译文（戴耳机听）'),
      NumberSetting(d, 'mobile.tts_rate', '朗读语速', min: 0.1, max: 1, decimals: 2),
    ]);
  }

  Map<String, String> _modelOpts(String kind, String src) => {
    for (final m in modelCatalog)
      if (m.kind == kind) m.id: '${m.label} · ${m.sizeText}${kind == 'asr' && !m.supports(src) ? '（不支持当前语言）' : ''}',
  };

  Widget _asr() {
    final backend = d.s.str('asr.backend', 'local');
    final src = d.s.str('general.source_lang', 'en');
    return _col([
      ChoiceField(d, 'asr.backend', '识别方式', const {
        'local': '本地模型（离线、免费，推荐）',
        'dashscope': '阿里云百炼 实时识别（Paraformer，需 Key）',
        'openai_compat': 'OpenAI 兼容转写接口（硅基流动 SenseVoice 等）',
      }),
      if (backend == 'local') ...[
        ChoiceField(d, 'asr.local.model', '识别模型', _modelOpts('asr', src), help: '没下载的模型会在第一次开始时自动下载，也可以在“模型”页提前下载'),
        NumberSetting(d, 'asr.local.threads', 'CPU 线程数', min: 1, max: 16),
        NumberSetting(d, 'asr.local.partial_interval_s', '实时结果刷新间隔', min: 0.3, max: 3, decimals: 1, suffix: '秒', help: '越小字幕跟得越紧，CPU 占用越高'),
      ],
      if (backend == 'dashscope') ...[
        TextSetting(d, 'asr.dashscope.api_key', 'API Key', password: true, help: '阿里云百炼控制台创建；和大模型里的百炼 Key 可以是同一个'),
        ChoiceField(d, 'asr.dashscope.model', '模型', const {
          'paraformer-realtime-v2': 'paraformer-realtime-v2（中英日韩等多语种）',
          'paraformer-realtime-8k-v2': 'paraformer-realtime-8k-v2（电话音质）',
        }),
        TextSetting(d, 'asr.dashscope.vocabulary_id', '热词表 ID（可选）'),
        TextSetting(d, 'asr.dashscope.ws_url', 'WebSocket 地址', help: '国际站可改为 wss://dashscope-intl.aliyuncs.com/api-ws/v1/inference'),
      ],
      if (backend == 'openai_compat') ...[
        TextSetting(d, 'asr.openai_compat.base_url', 'Base URL'),
        TextSetting(d, 'asr.openai_compat.api_key', 'API Key', password: true),
        TextSetting(d, 'asr.openai_compat.model', '模型', hint: 'FunAudioLLM/SenseVoiceSmall / whisper-1'),
        const Hint('这种接口按句上传，延迟比实时识别大 1～2 秒，适合没有本地模型时用。'),
      ],
      if (app.desktop) ...[
        const GroupTitle('声音来源'),
        _DeviceField(app: app, d: d, k: 'audio.interviewer_device', label: '对方的声音（会议软件的声音）', kind: 'loopback'),
        _DeviceField(app: app, d: d, k: 'audio.mic_device', label: '我的麦克风', kind: 'mic'),
        SwitchField(d, 'audio.record', '保存录音（WAV，可回放复盘）', def: true),
      ] else
        SwitchField(d, 'audio.record', '保存录音'),
      const GroupTitle('断句'),
      NumberSetting(d, 'vad.silence_end_s', '静音多久算一句结束', min: 0.2, max: 3, decimals: 1, suffix: '秒'),
      NumberSetting(d, 'vad.max_segment_s', '一句最长', min: 4, max: 30, suffix: '秒'),
      NumberSetting(d, 'vad.silero_threshold', '说话检测阈值（本地识别）', min: 0.1, max: 0.9, decimals: 2, help: '越小越灵敏；环境吵时调大'),
    ]);
  }

  Widget _translation() => _col([
    ChoiceField(d, 'translation.live_engine', '实时翻译（灰色，边说边出）', const {'local': '本地模型（离线，几十毫秒）', 'off': '关闭'}),
    ChoiceField(d, 'translation.final_engine', '整句翻译（一句说完后）', const {'llm': '大模型（术语和语境更准，约 1 秒）', 'local': '本地模型（离线、最快）'}),
    ChoiceField(d, 'translation.local_model', '本地翻译模型', _modelOpts('mt', '')),
    ChoiceField(d, 'translation.local_device', '本地模型运行在', const {'auto': '自动（有显卡就用显卡）', 'cpu': '只用 CPU'}),
    NumberSetting(d, 'translation.live_min_words', '至少识别几个词再开始翻译', min: 1, max: 10),
    const Hint('整句翻译选“大模型”时，本地模型的灰色译文会先出现，大模型译文到达后替换为黄色。没配大模型或大模型出错时自动用本地模型。'),
    const GroupTitle('显示'),
    ChoiceField(d, 'translation.display_mode', '翻译框显示', const {'bilingual': '原文 + 译文', 'zh': '仅译文', 'en': '仅原文（练听力）'}),
    SwitchField(d, 'translation.term_highlight', '高亮术语表里的专业词', def: true),
    SwitchField(d, 'translation.term_gloss', '在高亮的术语后用小字标注译名'),
  ]);

  Widget _features() => _col([
    const GroupTitle('AI 回答', top: 0),
    SwitchField(d, 'features.auto_answer', '对方问完问题后自动生成回答', def: app.desktop),
    NumberSetting(d, 'features.turn_gap_s', '对方停顿多久算问完', min: 0.3, max: 5, decimals: 1, suffix: '秒'),
    NumberSetting(d, 'features.min_question_words', '问题最少词数', min: 1, max: 30),
    NumberSetting(d, 'features.context_entries', '参考最近几句对话', min: 4, max: 60),
    NumberSetting(d, 'features.answer_points', '回答要点数量', min: 2, max: 6),
    SwitchField(d, 'features.answer_opener', '第一行给一句缓冲开场白（争取思考时间）', def: true),
    ChoiceField(d, 'features.answer_level', '英文风格', const {'spoken': '简单口语（好读好说）', 'academic': '学术表达（术语更专业）'}),
    if (app.desktop) ...[
      const GroupTitle('表达助手'),
      SwitchField(d, 'features.assistant_auto', '检测到我卡壳时自动给出提示', def: true),
      NumberSetting(d, 'features.stall_pause_s', '话说一半停顿多久算卡壳', min: 0.5, max: 6, decimals: 1, suffix: '秒'),
      NumberSetting(d, 'features.long_pause_s', '刚开口就长停顿', min: 1, max: 10, decimals: 1, suffix: '秒'),
      NumberSetting(d, 'features.hint_cooldown_s', '两次提示最短间隔', min: 0, max: 60, suffix: '秒'),
      NumberSetting(d, 'features.pace_warn_high', '语速偏快提醒', min: 100, max: 260, suffix: '词/分'),
      NumberSetting(d, 'features.pace_warn_low', '语速偏慢提醒', min: 40, max: 150, suffix: '词/分'),
    ],
  ]);

  Widget _mock() => _col([
    NumberSetting(d, 'mock.num_questions', '问题数量', min: 1, max: 30),
    NumberSetting(d, 'mock.answer_end_silence_s', '静音多久算回答结束', min: 1, max: 15, decimals: 1, suffix: '秒'),
    NumberSetting(d, 'mock.next_delay_s', '反馈显示后进入下一题', min: 0, max: 60, suffix: '秒'),
    SwitchField(d, 'mock.feedback_each_turn', '每题给出即时反馈', def: true),
    SwitchField(d, 'mock.speak_questions', '朗读问题（语音）', def: true),
    SwitchField(d, 'mock.show_question_text', '显示问题文字和翻译（关闭可练听力）', def: true),
    NumberSetting(d, 'mock.tts_rate', '朗读语速', min: 0.1, max: 1, decimals: 2),
    TextSetting(d, 'mock.focus', '面试侧重点', lines: 3),
  ]);

  Widget _profile() {
    final kb = KnowledgeBase(app.paths.knowledge);
    final files = kb.files();
    final weak = app.ctl.weak.top(20);
    return _col([
      const GroupTitle('面试信息', top: 0),
      TextSetting(d, 'interview.candidate_name', '我的名字'),
      TextSetting(d, 'interview.position', '申请职位'),
      TextSetting(d, 'interview.institution', '单位 / 课题组', hint: '例如 Utrecht University, Mountain Hydrology group'),
      TextSetting(d, 'interview.interviewers', '面试官'),
      TextSetting(d, 'interview.notes', '补充说明', lines: 4, hint: '想重点展示的经历、对方关心的问题等'),
      const GroupTitle('会议信息'),
      TextSetting(d, 'meeting.topic', '会议主题'),
      TextSetting(d, 'meeting.my_role', '我的角色', hint: '例如 汇报人 / 听众 / 合作方'),
      TextSetting(d, 'meeting.notes', '补充说明', lines: 3),
      const GroupTitle('个人知识库'),
      FieldRow(
        label: '资料文件',
        help: '简历、研究陈述、论文摘要等（.md .txt .pdf），AI 回答和复盘都会参考',
        child: Row(
          children: [
            Expanded(child: Text(files.isEmpty ? '还没有资料' : files.map((f) => f.uri.pathSegments.last).join('、'), maxLines: 2, overflow: TextOverflow.ellipsis)),
            if (app.desktop) TextButton.icon(onPressed: () => openPath(app.paths.knowledge), icon: const Icon(Icons.folder_open, size: 18), label: const Text('打开文件夹')),
          ],
        ),
      ),
      NumberSetting(d, 'interview.knowledge_max_chars', '知识库最多读取', min: 2000, max: 200000, suffix: '字'),
      const GroupTitle('我的短板（模拟面试和复盘后自动更新）'),
      if (weak.isEmpty)
        const Hint('暂无')
      else
        for (final w in weak) Padding(padding: const EdgeInsets.symmetric(vertical: 2), child: Text('[${asInt(w['count'], 1)} 次] ${asStr(w['tip'])}  —— ${asStr(w['detail'])}')),
      if (weak.isNotEmpty)
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: () async {
              if (await confirm(context, '清空短板记录', '确定清空全部短板记录？', danger: true)) {
                app.ctl.weak.clear();
                setState(() {});
              }
            },
            icon: const Icon(Icons.delete_sweep_outlined, size: 18),
            label: const Text('清空短板记录'),
          ),
        ),
    ]);
  }

  Widget _display() {
    final mons = app.native?.monitors() ?? const [];
    final b = PanelBuilder(d.s, _previewState);
    return _col([
      if (mons.isNotEmpty)
        IntChoiceField(d, 'general.screen_index', '浮窗所在屏幕', {
          for (var i = 0; i < mons.length; i++) i: '屏幕 ${i + 1}：${mons[i].w}×${mons[i].h}${mons[i].primary ? '（主屏幕）' : ''}',
        }),
      TextSetting(d, 'display.font_family', '字体', hint: 'Microsoft YaHei UI'),
      NumberSetting(d, 'display.translation_font_en', '翻译框 原文字号', min: 8, max: 48, suffix: '磅'),
      NumberSetting(d, 'display.translation_font_zh', '翻译框 译文字号', min: 8, max: 48, suffix: '磅'),
      NumberSetting(d, 'display.translation_lines', '翻译框 显示句数', min: 1, max: 6),
      NumberSetting(d, 'display.side_font', '记录框、回答框字号', min: 8, max: 30, suffix: '磅'),
      NumberSetting(d, 'display.assistant_font', '表达助手字号', min: 8, max: 30, suffix: '磅'),
      NumberSetting(d, 'display.opacity', '背景不透明度', min: 0.1, max: 1, decimals: 2),
      NumberSetting(d, 'display.history_max_entries', '记录框最多显示', min: 10, max: 500, suffix: '条'),
      SwitchField(d, 'display.show_hotkey_hints', '浮窗标题下显示快捷键', def: true),
      SwitchField(
        d,
        'display.lock_on_start',
        '开始会话时自动锁定浮窗（鼠标穿透）',
        help: '默认不锁定：浮窗可以直接拖动和拉边缘缩放。打开后开始会话时自动锁定、结束后自动解锁；随时可按 Ctrl+Alt+L 手动锁定或解锁。',
      ),
      if (app.overlays != null)
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(onPressed: app.overlays!.resetLayout, icon: const Icon(Icons.restart_alt, size: 18), label: const Text('浮窗恢复默认位置和大小')),
        ),
      const GroupTitle('预览'),
      Container(
        height: 200,
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(10),
          gradient: const LinearGradient(colors: [Color(0xFF64748B), Color(0xFF94A3B8)]),
        ),
        child: CustomPaint(
          painter: PanelPreview(
            b.translation(),
            PanelChrome(opacity: d.s.number('display.opacity', 0.62), locked: true, hints: d.s.flag('display.show_hotkey_hints', true) ? b.hotkeyHints('translation') : null, fontFamily: d.s.str('display.font_family', 'Microsoft YaHei UI')),
          ),
        ),
      ),
    ]);
  }

  Widget _share() => _col([
    SwitchField(d, 'general.exclude_from_capture', '共享屏幕、录屏、截图时隐藏浮窗（系统级，推荐）', def: true),
    SwitchField(d, 'general.exclude_panel_from_capture', '共享屏幕、录屏、截图时隐藏主界面', def: true),
    const Hint('系统级隐藏对 Zoom、Teams、腾讯会议、飞书的“共享窗口”和大多数“共享屏幕”有效（需要 Windows 10 2004 或更新）。'
        '如果某个软件共享整个屏幕时对方仍能看到浮窗，可以改为共享窗口，或使用下面的“共享时自动隐藏”。控制台的“测试共享隐藏”可以检查效果。'),
    const GroupTitle('共享时自动隐藏（备用方案）'),
    LinesSetting(d, 'share.auto_hide_keywords', '窗口标题关键字', help: '出现标题含这些字的窗口（共享工具栏）时隐藏全部浮窗，停止共享后恢复。每行一个，留空不启用', hint: '例如：正在共享\n您正在共享屏幕\nYou are screen sharing'),
    Align(
      alignment: Alignment.centerLeft,
      child: TextButton.icon(
        onPressed: () {
          final titles = app.native?.windowTitles() ?? const [];
          showDialog<void>(
            context: context,
            builder: (c) => AlertDialog(
              title: const Text('当前窗口标题'),
              content: SizedBox(width: 520, height: 360, child: SelectableText(titles.isEmpty ? '（没有获取到）' : titles.join('\n'))),
              actions: [TextButton(onPressed: () => Navigator.pop(c), child: const Text('关闭'))],
            ),
          );
        },
        icon: const Icon(Icons.list, size: 18),
        label: const Text('列出当前窗口标题（先在会议里开始共享再点）'),
      ),
    ),
  ]);

  Widget _lan() => _col([
    SwitchField(d, 'lan.enabled', '允许手机连接（局域网）', def: true),
    NumberSetting(d, 'lan.port', '端口', min: 1024, max: 65535, help: '手机连不上时可以换一个端口；自动发现用端口 8797'),
    TextSetting(
      d,
      'lan.token',
      '连接口令',
      help: '手机连接时需要输入或扫码；换口令后已连接的手机需要重新扫码',
      trailing: TextButton(onPressed: () => d.set('lan.token', randomDigits(6)), child: const Text('换一个')),
    ),
    SwitchField(d, 'lan.allow_control', '允许手机遥控（AI 立即回答、求助、中译英、开始/停止）', def: true),
    SwitchField(d, 'lan.share_settings', '允许手机从电脑导入大模型、云识别、术语表设置', def: true, help: '导入时需要口令；不想把 API Key 传到手机就关掉'),
  ]);

  Widget _linkhub() {
    final hub = app.linkhub;
    final apps = hub.apps();
    String accepts(Map<String, dynamic> m) => [for (final k in asList(m['accepts'])) _kindNames['$k'] ?? '$k'].join('、');
    return _col([
      SwitchField(d, 'linkhub.enabled', '和 LitDesk、ResearchNote、HydroSpeak、ReviewMe 联动', def: true, help: '几个软件指向同一个联动目录就能互相发送内容'),
      TextSetting(d, 'linkhub.dir', '联动目录', hint: defaultLinkHubDir(), help: '留空用 文档\\LinkHub；要和其他软件设置里的联动目录一致'),
      const GroupTitle('自动发送'),
      SwitchField(d, 'linkhub.auto_transcript', '会议结束后把逐句记录（原文、译文、纪要）发到 ResearchNote', def: true, help: 'ResearchNote 会把它放进时间重叠的会议；面试的记录只在记录页手动发'),
      SwitchField(d, 'linkhub.auto_review_note', '复盘或纪要写好后记进 ReviewMe 当天的复盘'),
      SwitchField(d, 'linkhub.activity', '每次会话记进联动活动（ReviewMe 复盘时汇总时长和次数）', def: true),
      if (win) SwitchField(d, 'linkhub.register_scheme', '登记 interviewmate:// 链接（在别的软件里点链接能打开记录、开始同传）', def: true),
      const GroupTitle('联动目录里的软件'),
      if (!hub.running) const Hint('联动没有打开，或者联动目录不能写。保存设置后会重新连接。'),
      if (hub.running && apps.isEmpty) const Hint('还没有其他软件登记。打开一次 LitDesk、ResearchNote、HydroSpeak 或 ReviewMe，并确认它们的联动目录和这里一样。'),
      for (final e in apps.entries)
        ListTile(
          dense: true,
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.apps, size: 20),
          title: Text('${asStr(e.value['name'], e.key)} ${asStr(e.value['app_version'])}'),
          subtitle: Text('接收：${accepts(e.value)}'),
        ),
      const GroupTitle('可以做什么'),
      const Hint(
        '• 记录页：发到 ResearchNote、记入 ReviewMe、每句右边的书签按钮把英文句子收藏到 HydroSpeak 句子本\n'
        '• 表达助手：Ctrl+Alt+K（或控制台按钮、手机遥控）把当前的英文表达收藏到 HydroSpeak\n'
        '• LitDesk 发来的生词表：带中文的术语自动加入术语表（翻译统一用词、识别热词）\n'
        '• 别的软件发来的笔记、文献对比：放进知识库的 LinkHub 文件夹，AI 回答和表达助手会参考\n'
        '• 链接 interviewmate://start?mode=meeting&title=会议名 开始会议同传，interviewmate://session?id=记录名 打开记录',
      ),
      if (hub.message.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 8), child: Hint('最近：${hub.message}')),
    ]);
  }

  static const _kindNames = {
    'note': '笔记',
    'comparison': '文献对比',
    'question': '问题',
    'action': '行动',
    'transcript': '会议逐句记录',
    'sentence': '句子',
    'vocab': '生词表',
    'review_note': '复盘',
    'signal': '信号',
    'decision': '决定',
    'task': '待办',
    'paper': '文献',
  };

  Widget _advanced() => _col([
    const GroupTitle('模型下载', top: 0),
    ChoiceField(d, 'models.mirror', '下载地址', const {'https://hf-mirror.com': 'hf-mirror.com（国内镜像，推荐）', 'https://huggingface.co': 'huggingface.co（官方）'}, help: '失败时会自动换另一个地址'),
    if (app.desktop) TextSetting(d, 'models.dir', '模型文件夹', hint: app.paths.models, help: '留空用默认位置；改了以后重启程序生效'),
    const GroupTitle('数据'),
    FieldRow(
      label: '数据文件夹',
      help: '设置、术语表、知识库、记录都在这里',
      child: Row(
        children: [
          Expanded(child: SelectableText(app.paths.root)),
          if (app.desktop) TextButton(onPressed: () => openPath(app.paths.root), child: const Text('打开')),
        ],
      ),
    ),
    const GroupTitle('说话检测（能量）'),
    NumberSetting(d, 'vad.threshold_db', '灵敏度', min: 3, max: 25, decimals: 1, suffix: 'dB', help: '越小越灵敏（用于语速、卡壳检测）'),
    NumberSetting(d, 'vad.abs_floor_db', '最低音量', min: -80, max: -20, suffix: 'dB'),
    NumberSetting(d, 'vad.min_speech_s', '最短语音', min: 0.1, max: 2, decimals: 1, suffix: '秒'),
  ]);
}

/// 声音设备下拉框（Windows 列出系统里的设备）。
class _DeviceField extends StatefulWidget {
  const _DeviceField({required this.app, required this.d, required this.k, required this.label, required this.kind});

  final AppServices app;
  final Draft d;
  final String k;
  final String label;
  final String kind;

  @override
  State<_DeviceField> createState() => _DeviceFieldState();
}

class _DeviceFieldState extends State<_DeviceField> {
  List<String> _devs = [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final cap = widget.app.ctl.capture;
    if (cap == null) return;
    final ds = await cap.devices(widget.kind);
    if (mounted) setState(() => _devs = ds);
  }

  @override
  Widget build(BuildContext context) => ChoiceField(
    widget.d,
    widget.k,
    widget.label,
    {'default': widget.kind == 'loopback' ? '默认播放设备（耳机/扬声器里的声音）' : '默认麦克风', for (final x in _devs) x: x},
    def: 'default',
    help: widget.kind == 'loopback' ? '录下这个设备正在播放的声音，也就是会议里对方说的话' : null,
  );
}

/// 设置页预览用的示例内容。
final LiveState _previewState = () {
  final st = LiveState();
  st.entries.add(Entry(id: 1, speaker: Speaker.other, t0: 0, t1: 3, text: 'Could you briefly introduce your research on permafrost hydrology?', trans: '能简单介绍一下你关于多年冻土水文的研究吗？', isFinal: true, transDone: true));
  return st;
}();
