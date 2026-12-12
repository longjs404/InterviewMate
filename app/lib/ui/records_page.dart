import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:share_plus/share_plus.dart';

import '../app/linkhub_service.dart';
import '../app/services.dart';
import '../core/linkhub.dart';
import '../core/live_state.dart';
import '../core/session_store.dart';
import '../core/util.dart';
import 'common.dart';
import 'panels.dart';

/// 记录：每次会话的对话、译文、复盘或纪要、录音。
class RecordsPage extends StatefulWidget {
  const RecordsPage(this.app, {super.key});

  final AppServices app;

  @override
  State<RecordsPage> createState() => _RecordsPageState();
}

class _RecordsPageState extends State<RecordsPage> {
  List<SessionInfo> _list = [];
  SessionInfo? _sel;

  @override
  void initState() {
    super.initState();
    _reload();
    widget.app.state.addListener(_onState);
    widget.app.nav.addListener(_onNav);
    WidgetsBinding.instance.addPostFrameCallback((_) => _onNav());
  }

  /// 链接 interviewmate://session?id= 打开某次记录。
  void _onNav() {
    final v = widget.app.nav.value;
    if (v == null || !v.startsWith('records') || !mounted) return;
    widget.app.nav.value = null;
    final id = v.startsWith('records:') ? v.substring('records:'.length) : '';
    _reload();
    if (id.isEmpty) return;
    final hit = _list.where((x) => x.name == id).firstOrNull;
    if (hit == null) {
      toast(context, '没有找到这次记录（$id），可能已经删除', error: true);
      return;
    }
    if (MediaQuery.sizeOf(context).width >= 760) {
      setState(() => _sel = hit);
    } else {
      _open(hit);
    }
  }

  void _open(SessionInfo s) => Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => Scaffold(
        appBar: AppBar(title: Text(dateTimeText(s.started))),
        body: SessionDetail(app: widget.app, info: s, onChanged: _reload),
      ),
    ),
  );

  bool _wasRunning = false;

  void _onState() {
    // 会话结束后刷新列表
    final r = widget.app.state.running;
    if (_wasRunning && !r) Future<void>.delayed(const Duration(seconds: 2), _reload);
    _wasRunning = r;
  }

  @override
  void dispose() {
    widget.app.state.removeListener(_onState);
    widget.app.nav.removeListener(_onNav);
    super.dispose();
  }

  void _reload() {
    if (!mounted) return;
    setState(() {
      _list = SessionStore(widget.app.paths.sessions).list();
      if (_sel != null) _sel = _list.where((s) => s.folder == _sel!.folder).firstOrNull;
    });
  }

  String _sub(SessionInfo s) {
    final d = s.duration;
    final parts = [s.kindText, if (d > 0) '${(d / 60).floor()} 分 ${(d % 60).round()} 秒', if (s.hasReview) (s.meeting || s.phone ? '有纪要' : '有复盘')];
    return parts.join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= 760;
    final list = _list.isEmpty
        ? const Center(child: Hint('还没有记录。每次会话结束后，对话、译文、录音和复盘都会保存在这里。'))
        : ListView.separated(
            itemCount: _list.length,
            separatorBuilder: (_, _) => const Divider(height: 1),
            itemBuilder: (context, i) {
              final s = _list[i];
              return ListTile(
                selected: wide && _sel?.folder == s.folder,
                selectedTileColor: const Color(0xFFE8EEFF),
                leading: Icon(s.mock ? Icons.record_voice_over_outlined : (s.phone ? Icons.phone_android : (s.meeting ? Icons.groups_outlined : Icons.person_outline))),
                title: Text(s.title.isNotEmpty ? '${s.title} · ${dateTimeText(s.started)}' : dateTimeText(s.started)),
                subtitle: Text(_sub(s)),
                onTap: () {
                  if (wide) {
                    setState(() => _sel = s);
                  } else {
                    _open(s);
                  }
                },
              );
            },
          );
    if (!wide) return list;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          width: 300,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
                child: Row(
                  children: [
                    Expanded(child: Text('共 ${_list.length} 次', style: const TextStyle(color: AppColors.muted))),
                    IconButton(tooltip: '刷新', onPressed: _reload, icon: const Icon(Icons.refresh)),
                    if (widget.app.desktop) IconButton(tooltip: '打开记录文件夹', onPressed: () => openPath(widget.app.paths.sessions), icon: const Icon(Icons.folder_open)),
                  ],
                ),
              ),
              const Divider(height: 1),
              Expanded(child: list),
            ],
          ),
        ),
        const VerticalDivider(width: 1),
        Expanded(
          child: _sel == null
              ? const Center(child: Hint('选择左边的一次记录'))
              : SessionDetail(key: ValueKey(_sel!.folder), app: widget.app, info: _sel!, onChanged: _reload),
        ),
      ],
    );
  }
}

class SessionDetail extends StatefulWidget {
  const SessionDetail({super.key, required this.app, required this.info, this.onChanged});

  final AppServices app;
  final SessionInfo info;
  final VoidCallback? onChanged;

  @override
  State<SessionDetail> createState() => _SessionDetailState();
}

class _SessionDetailState extends State<SessionDetail> {
  late List<Entry> _entries = widget.info.entries();
  late String _review = widget.info.review();
  bool _busy = false;

  SessionInfo get s => widget.info;

  bool get minutes => s.meeting || s.phone;

  Future<void> _gen() async {
    if (!widget.app.llm.ready('answer')) {
      toast(context, '还没有配置大模型（设置 → 大模型）', error: true);
      return;
    }
    setState(() => _busy = true);
    try {
      final t = await widget.app.ctl.writeReview(s);
      if (mounted) setState(() => _review = t);
      widget.onChanged?.call();
    } catch (e) {
      if (mounted) toast(context, '生成失败：$e', error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _share() async {
    final files = [
      for (final n in ['review.md', 'transcript.md', 'transcript.srt'])
        if (s.file(n).existsSync()) XFile(s.file(n).path),
    ];
    if (files.isEmpty) return;
    await SharePlus.instance.share(ShareParams(files: files, subject: 'InterviewMate ${dateTimeText(s.started)}'));
  }

  LinkHubService get _hub => widget.app.linkhub;

  void _send(String what) {
    try {
      final String msg;
      switch (what) {
        case 'researchnote':
          _hub.sendTranscript(s);
          msg = '逐句记录已发到 ResearchNote，会放进时间重叠的会议（没有就新建一场）';
        default:
          _hub.sendReviewNote(s);
          msg = '已记进 ReviewMe ${dayText(s.started)} 的复盘';
      }
      toast(context, msg);
      setState(() {});
    } catch (e) {
      toast(context, errText(e), error: true);
    }
  }

  Future<void> _rename() async {
    final t = await promptText(context, '记录名称', initial: s.title, hint: '例如：组会 12 月 11 日、某某教授面试');
    if (t == null) return;
    s.updateMeta({'title': t.trim()});
    widget.onChanged?.call();
    if (mounted) setState(() {});
  }

  /// 收藏一句到 HydroSpeak 句子本：英文原句 + 译文。
  void _saveSentence(Entry e) {
    final en = hasCjk(e.text) ? e.shownTrans : e.text;
    final zh = hasCjk(e.text) ? e.text : e.shownTrans;
    try {
      _hub.sendSentence(en, zh: zh, note: 'InterviewMate ${s.kindText} ${dateTimeText(s.started)}', section: s.meeting ? '会议表达' : '面试表达', link: sessionLink(s.name));
      toast(context, '已收藏到 HydroSpeak 句子本');
    } catch (e) {
      toast(context, errText(e), error: true);
    }
  }

  String _sentText(String to) {
    final t = _hub.sentAt(s, to);
    return t == null ? '' : '（${twoDigits(t.month)}-${twoDigits(t.day)} ${twoDigits(t.hour)}:${twoDigits(t.minute)} 已发过）';
  }

  Future<void> _delete() async {
    if (!await confirm(context, '删除记录', '确定删除 ${dateTimeText(s.started)} 的记录（包括录音）？', ok: '删除', danger: true)) return;
    SessionStore(widget.app.paths.sessions).delete(s);
    widget.onChanged?.call();
    if (mounted && !widget.app.desktop) Navigator.of(context).maybePop();
  }

  @override
  Widget build(BuildContext context) {
    final other = s.meeting ? '发言人' : (s.phone ? '对方' : '面试官');
    final canSaveSentence = _hub.canSend('hydrospeak', 'sentence');
    return DefaultTabController(
      length: 2,
      initialIndex: _review.isNotEmpty ? 1 : 0,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
            child: Wrap(
              spacing: 8,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text('${dateTimeText(s.started)} · ${s.kindText}', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
                const SizedBox(width: 8),
                FilledButton.tonalIcon(
                  onPressed: _busy ? null : _gen,
                  icon: _busy ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.auto_awesome, size: 18),
                  label: Text(_review.isEmpty ? (minutes ? '生成纪要' : '生成复盘') : (minutes ? '重新生成纪要' : '重新生成复盘')),
                ),
                if (widget.app.desktop)
                  OutlinedButton.icon(onPressed: () => openPath(s.folder), icon: const Icon(Icons.folder_open, size: 18), label: const Text('打开文件夹')),
                if (!widget.app.desktop || Platform.isWindows)
                  OutlinedButton.icon(onPressed: _share, icon: const Icon(Icons.ios_share, size: 18), label: const Text('分享')),
                OutlinedButton.icon(
                  onPressed: () {
                    Clipboard.setData(ClipboardData(text: _review.isNotEmpty ? _review : transcriptText(_entries, otherLabel: other, meLabel: '我')));
                    toast(context, '已复制');
                  },
                  icon: const Icon(Icons.copy, size: 18),
                  label: const Text('复制'),
                ),
                OutlinedButton.icon(onPressed: _rename, icon: const Icon(Icons.edit_outlined, size: 18), label: const Text('改名')),
                if (_hub.canSend('researchnote', 'transcript'))
                  OutlinedButton.icon(
                    onPressed: _entries.isEmpty ? null : () => _send('researchnote'),
                    icon: const Icon(Icons.forward_to_inbox, size: 18),
                    label: Text('发到 ResearchNote${_sentText('researchnote')}'),
                  ),
                if (_hub.canSend('reviewme', 'review_note'))
                  OutlinedButton.icon(
                    onPressed: () => _send('reviewme'),
                    icon: const Icon(Icons.event_note_outlined, size: 18),
                    label: Text('记入 ReviewMe${_sentText('reviewme')}'),
                  ),
                IconButton(tooltip: '删除', onPressed: _delete, icon: const Icon(Icons.delete_outline)),
              ],
            ),
          ),
          TabBar(tabs: [Tab(text: '对话（${_entries.length} 句）'), Tab(text: minutes ? '纪要' : '复盘')]),
          Expanded(
            child: TabBarView(
              children: [
                _entries.isEmpty
                    ? const Center(child: Hint('没有识别到对话'))
                    : ListView.builder(
                        padding: const EdgeInsets.all(16),
                        itemCount: _entries.length,
                        itemBuilder: (_, i) {
                          final e = _entries[i];
                          final o = e.speaker == Speaker.other;
                          return Padding(
                            padding: const EdgeInsets.only(bottom: 10),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                                      decoration: BoxDecoration(color: o ? PanelColors.chipOther : PanelColors.chipMe, borderRadius: BorderRadius.circular(4)),
                                      child: Text(o ? other : '我', style: const TextStyle(color: Colors.white, fontSize: 12)),
                                    ),
                                    const SizedBox(width: 6),
                                    Text(fmtTs(e.t0), style: const TextStyle(color: AppColors.muted, fontSize: 12)),
                                  ],
                                ),
                                const SizedBox(height: 2),
                                Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Expanded(child: SelectableText(e.text, style: const TextStyle(fontSize: 15))),
                                    if (canSaveSentence)
                                      IconButton(
                                        tooltip: '收藏这句到 HydroSpeak 句子本',
                                        visualDensity: VisualDensity.compact,
                                        onPressed: () => _saveSentence(e),
                                        icon: const Icon(Icons.bookmark_add_outlined, size: 18, color: AppColors.muted),
                                      ),
                                  ],
                                ),
                                if (e.shownTrans.isNotEmpty) SelectableText(e.shownTrans, style: const TextStyle(fontSize: 15, color: Color(0xFFB45309))),
                              ],
                            ),
                          );
                        },
                      ),
                _review.isEmpty
                    ? Center(child: Hint(minutes ? '还没有纪要。点上面的“生成纪要”。' : '还没有复盘。点上面的“生成复盘”。'))
                    : SingleChildScrollView(padding: const EdgeInsets.all(16), child: MarkdownText(_review)),
              ],
            ),
          ),
        ],
      ),
    );
  }

  @override
  void didUpdateWidget(SessionDetail old) {
    super.didUpdateWidget(old);
    if (old.info.folder != widget.info.folder) {
      _entries = widget.info.entries();
      _review = widget.info.review();
    }
  }
}

/// 简单的 Markdown 显示：标题、列表、引用、加粗。
class MarkdownText extends StatelessWidget {
  const MarkdownText(this.text, {super.key, this.dark = false});

  final String text;
  final bool dark;

  static final _bold = RegExp(r'\*\*(.+?)\*\*');

  List<InlineSpan> _inline(String s, TextStyle base) {
    final out = <InlineSpan>[];
    var pos = 0;
    for (final m in _bold.allMatches(s)) {
      if (m.start > pos) out.add(TextSpan(text: s.substring(pos, m.start)));
      out.add(TextSpan(text: m.group(1), style: const TextStyle(fontWeight: FontWeight.w700)));
      pos = m.end;
    }
    if (pos < s.length) out.add(TextSpan(text: s.substring(pos)));
    return out;
  }

  @override
  Widget build(BuildContext context) {
    final fg = dark ? const Color(0xFFF3F4F6) : const Color(0xFF1F2937);
    final base = TextStyle(fontSize: 15, height: 1.55, color: fg);
    final blocks = <Widget>[];
    for (final raw in text.split('\n')) {
      final line = raw.trimRight();
      if (line.trim().isEmpty) {
        blocks.add(const SizedBox(height: 6));
        continue;
      }
      final h = RegExp(r'^(#{1,6})\s+(.*)$').firstMatch(line);
      if (h != null) {
        final level = h.group(1)!.length;
        blocks.add(
          Padding(
            padding: EdgeInsets.only(top: level <= 2 ? 12 : 8, bottom: 4),
            child: Text.rich(
              TextSpan(children: _inline(h.group(2)!, base)),
              style: base.copyWith(fontSize: level == 1 ? 21 : (level == 2 ? 18 : 16), fontWeight: FontWeight.w700),
            ),
          ),
        );
        continue;
      }
      final li = RegExp(r'^(\s*)([-*•]|\d+[.)])\s+(.*)$').firstMatch(line);
      if (li != null) {
        final indent = li.group(1)!.length * 6.0;
        final bullet = li.group(2)!;
        blocks.add(
          Padding(
            padding: EdgeInsets.only(left: 8 + indent, top: 1, bottom: 1),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(width: 22, child: Text(RegExp(r'\d').hasMatch(bullet) ? bullet : '•', style: base)),
                Expanded(child: Text.rich(TextSpan(children: _inline(li.group(3)!, base)), style: base)),
              ],
            ),
          ),
        );
        continue;
      }
      if (line.startsWith('>')) {
        blocks.add(
          Container(
            margin: const EdgeInsets.symmetric(vertical: 2),
            padding: const EdgeInsets.only(left: 10),
            decoration: const BoxDecoration(border: Border(left: BorderSide(color: Color(0xFFCBD5E1), width: 3))),
            child: Text(line.replaceFirst(RegExp(r'^>\s?'), ''), style: base.copyWith(color: dark ? const Color(0xFFFCD34D) : const Color(0xFFB45309))),
          ),
        );
        continue;
      }
      blocks.add(Text.rich(TextSpan(children: _inline(line, base)), style: base));
    }
    return SelectionArea(child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: blocks));
  }
}
