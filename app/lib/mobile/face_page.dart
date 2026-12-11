import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../app/services.dart';
import '../core/controller.dart';
import '../core/face_to_face.dart';
import '../core/languages.dart';
import '../core/live_state.dart';
import '../core/settings.dart';
import '../ui/common.dart';
import '../ui/panels.dart';
import 'volume_keys.dart';

const _topBg = Color(0xFF0B1220);
const _bottomBg = PanelColors.background;
const _barBg = Color(0xFF1F2937);

/// 面对面翻译（竖屏，手机平放在两人中间）：
/// 上半屏倒过来给对方看，显示我说的话译成的对方语言；下半屏给我看，显示对方说的话译成的中文，附带原文小字。
/// 默认按说的语言自动分辨谁在说，也可以用“我说 / 对方说”按钮或音量键（下 = 我说，上 = 对方说）手动指定。
class FacePage extends StatefulWidget {
  const FacePage(this.app, {super.key});

  final AppServices app;

  @override
  State<FacePage> createState() => _FacePageState();
}

class _FacePageState extends State<FacePage> {
  AppServices get app => widget.app;

  Controller get ctl => app.ctl;

  Settings get s => app.settings;

  LiveState get st => app.state;

  double get _scale => s.number('f2f.font_scale', 1).clamp(0.6, 2.5);

  String get _my => s.str('f2f.my_lang', 'zh');

  String get _other => s.str('f2f.other_lang', 'en');

  @override
  void initState() {
    super.initState();
    ctl.enterFaceToFace();
    SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    if (s.flag('mobile.keep_awake', true)) WakelockPlus.enable().catchError((Object _) {});
    if (s.flag('mobile.volume_keys', true)) VolumeKeys.enable(_volumeKey);
  }

  @override
  void dispose() {
    VolumeKeys.disable();
    SystemChrome.setPreferredOrientations(DeviceOrientation.values);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    WakelockPlus.disable().catchError((Object _) {});
    unawaited(ctl.leaveFaceToFace());
    super.dispose();
  }

  void _volumeKey(String k) {
    final who = k == 'down' ? Speaker.me : Speaker.other;
    ctl.setF2fSpeaker(who);
    if (mounted) toast(context, who == Speaker.me ? '我说（手动）' : '对方说（手动）');
  }

  Future<void> _startStop() async {
    if (ctl.running) {
      await ctl.stop();
    } else {
      final ok = await ctl.start();
      if (!ok && mounted) toast(context, st.status, error: true);
    }
    if (mounted) setState(() {});
  }

  Future<void> _set(String key, Object value) async {
    s.set(key, value);
    await s.commit();
    if (mounted) setState(() {});
  }

  /// 换语言：本地识别自动判断语言，换了马上生效；云端识别要重新开始才用新的语言。
  Future<void> _pickLang({required bool mine}) async {
    final cur = mine ? _my : _other;
    final exclude = mine ? _other : _my;
    final local = s.str('asr.backend', 'local') == 'local';
    final picked = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (c) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Text(mine ? '我说的语言' : '对方说的语言', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
            ),
            for (final l in languages)
              if (l.code != exclude)
                ListTile(
                  title: Text('${l.zh}  ${l.en}'),
                  subtitle: local && !f2fLocalLangs.contains(l.code) ? const Text('本地识别听不懂，要在 设置 → 语音识别 改用云端识别') : null,
                  trailing: l.code == cur ? const Icon(Icons.check, color: AppColors.primary) : null,
                  onTap: () => Navigator.pop(c, l.code),
                ),
          ],
        ),
      ),
    );
    if (picked == null || picked == cur) return;
    await _set(mine ? 'f2f.my_lang' : 'f2f.other_lang', picked);
    if (ctl.running && !local) {
      await ctl.stop();
      final ok = await ctl.start();
      if (!ok && mounted) toast(context, st.status, error: true);
    }
  }

  Future<void> _type() async {
    final t = await promptText(context, '我要说', hint: '输入要说的话（${langOf(_my).zh}），会译成${langOf(_other).zh}给对方看');
    if (t == null || t.trim().isEmpty) return;
    ctl.f2fSay(t);
  }

  Future<void> _phrases() async {
    final picked = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (c) => _PhraseSheet(s),
    );
    if (picked != null && picked.trim().isNotEmpty) ctl.f2fSay(picked);
  }

  Future<void> _menu(String v) async {
    switch (v) {
      case 'tts_other':
        await _set('f2f.tts_other', !s.flag('f2f.tts_other'));
      case 'source':
        await _set('f2f.show_source', !s.flag('f2f.show_source', true));
      case 'bigger':
        await _set('f2f.font_scale', double.parse((_scale + 0.1).clamp(0.6, 2.5).toStringAsFixed(1)));
      case 'smaller':
        await _set('f2f.font_scale', double.parse((_scale - 0.1).clamp(0.6, 2.5).toStringAsFixed(1)));
      case 'clear':
        if (!ctl.running) st.clearAll();
      case 'default_manual':
        await _set('f2f.mode', s.str('f2f.mode', 'auto') == 'manual' ? 'auto' : 'manual');
        if (mounted) toast(context, s.str('f2f.mode') == 'manual' ? '以后打开时默认手动指定谁在说' : '以后打开时默认自动分辨谁在说');
    }
  }

  // ---------------------------------------------------------------- 上半屏（对方看）
  Widget _otherSide() {
    final mine = [for (final e in st.entries) if (e.speaker == Speaker.me) e];
    final shown = mine.sublist(mine.length > 4 ? mine.length - 4 : 0);
    final last = st.entries.isEmpty ? null : st.entries.last;
    final heard = last != null && last.speaker == Speaker.other && last.text.isNotEmpty ? last.text : '';
    return Container(
      color: _topBg,
      padding: const EdgeInsets.fromLTRB(20, 14, 20, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Text(langOf(_other).en, style: const TextStyle(color: PanelColors.head, fontSize: 13, fontWeight: FontWeight.w600)),
              const Spacer(),
              if (ctl.micMuted) const Icon(Icons.volume_up, color: PanelColors.amber, size: 18),
            ],
          ),
          Expanded(
            child: shown.isEmpty
                ? Center(
                    child: Text(
                      f2fGreeting[_other] ?? f2fGreeting['en']!,
                      textAlign: TextAlign.center,
                      style: TextStyle(color: const Color(0xFF9CA3AF), fontSize: 22 * _scale, height: 1.4),
                    ),
                  )
                : ListView(
                    reverse: true,
                    children: [
                      for (final e in shown.reversed) _myLine(e, newest: identical(e, shown.last)),
                    ],
                  ),
          ),
          if (heard.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                '${f2fHeard[_other] ?? 'Heard'}: $heard',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: PanelColors.dim, fontSize: 14 * _scale),
              ),
            ),
        ],
      ),
    );
  }

  Widget _myLine(Entry e, {required bool newest}) {
    final done = e.trans.isNotEmpty;
    final text = e.shownTrans.isNotEmpty ? e.shownTrans : '…';
    return GestureDetector(
      onTap: done ? () => ctl.respeak(e) : null,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Text(
          text,
          style: TextStyle(
            color: done ? (newest ? Colors.white : const Color(0xFFCBD5E1)) : PanelColors.live,
            fontSize: (newest ? 30 : 20) * _scale,
            height: 1.3,
            fontWeight: newest ? FontWeight.w600 : FontWeight.w400,
          ),
        ),
      ),
    );
  }

  // ---------------------------------------------------------------- 下半屏（我看）
  Widget _mySide() {
    final es = st.entries.sublist(st.entries.length > 40 ? st.entries.length - 40 : 0);
    final lastOther = es.lastWhere((e) => e.speaker == Speaker.other, orElse: () => Entry(id: -1, speaker: '', t0: 0, t1: 0));
    final local = s.str('asr.backend', 'local') == 'local';
    return Container(
      color: _bottomBg,
      padding: const EdgeInsets.fromLTRB(18, 10, 18, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (local && !f2fLocalLangs.contains(_other))
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(
                '本地识别听不懂${langOf(_other).zh}。请在 设置 → 语音识别 改用云端识别（百炼支持法、德、俄等），或者用打字、常用句。',
                style: const TextStyle(color: PanelColors.warn, fontSize: 13),
              ),
            ),
          Expanded(
            child: es.isEmpty
                ? Center(
                    child: Text(
                      '对方说的话会译成${langOf(_my).zh}显示在这里\n上半屏倒过来给对方看我说的话\n\n点下面的话筒开始，或者点“常用句”',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: const Color(0xFF6B7280), fontSize: 16 * _scale, height: 1.6),
                    ),
                  )
                : ListView(
                    reverse: true,
                    children: [
                      for (final e in es.reversed)
                        e.speaker == Speaker.other ? _otherLine(e, newest: identical(e, lastOther)) : _mineSmall(e),
                    ],
                  ),
          ),
        ],
      ),
    );
  }

  Widget _otherLine(Entry e, {required bool newest}) {
    final done = e.trans.isNotEmpty;
    final text = e.shownTrans.isNotEmpty ? e.shownTrans : (e.isFinal ? '…' : '');
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 7),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (text.isNotEmpty)
            Text(
              text,
              style: TextStyle(
                color: done ? (newest ? PanelColors.zh : const Color(0xFFD6B85A)) : PanelColors.live,
                fontSize: (newest ? 26 : 19) * _scale,
                height: 1.35,
                fontWeight: newest ? FontWeight.w600 : FontWeight.w400,
              ),
            ),
          if (s.flag('f2f.show_source', true) || text.isEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(e.text, style: TextStyle(color: PanelColors.dim, fontSize: 13.5 * _scale, height: 1.35)),
            ),
        ],
      ),
    );
  }

  Widget _mineSmall(Entry e) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 5),
    child: Row(
      mainAxisAlignment: MainAxisAlignment.end,
      children: [
        Flexible(
          child: Text(
            '我：${e.text}',
            textAlign: TextAlign.right,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: PanelColors.me, fontSize: 14 * _scale, height: 1.35),
          ),
        ),
      ],
    ),
  );

  // ---------------------------------------------------------------- 中间的控制条
  String _statusText() {
    if (st.starting) return st.status.isEmpty ? '启动中…' : st.status;
    if (!ctl.running) return st.status.isEmpty || st.status.startsWith('已停止') ? '点话筒开始' : st.status;
    if (ctl.micMuted) return '正在朗读，暂停收音';
    final open = ctl.openEntry[Speaker.other];
    if (open != null && !open.isFinal) return open.speaker == Speaker.me ? '我在说…' : '对方在说…';
    return ctl.f2fSpeaker == 'auto' ? '在听，自动分辨谁在说' : (ctl.f2fSpeaker == Speaker.me ? '在听：我说' : '在听：对方说');
  }

  Widget _bar() {
    final running = ctl.running;
    final who = ctl.f2fSpeaker;
    Widget seg(String key, String label) {
      final on = who == key;
      return Expanded(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 3),
          child: OutlinedButton(
            style: OutlinedButton.styleFrom(
              foregroundColor: on ? Colors.white : const Color(0xFFD1D5DB),
              backgroundColor: on ? (key == Speaker.me ? PanelColors.chipMe : (key == Speaker.other ? PanelColors.chipOther : const Color(0xFF374151))) : null,
              side: BorderSide(color: on ? Colors.transparent : const Color(0xFF4B5563)),
              padding: const EdgeInsets.symmetric(vertical: 10),
              visualDensity: VisualDensity.compact,
            ),
            onPressed: () => ctl.setF2fSpeaker(key),
            child: Text(label, style: const TextStyle(fontSize: 15)),
          ),
        ),
      );
    }

    return Container(
      color: _barBg,
      padding: const EdgeInsets.fromLTRB(4, 4, 8, 8),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              IconButton(onPressed: () => Navigator.of(context).maybePop(), icon: const Icon(Icons.arrow_back, color: Colors.white)),
              _langButton(langOf(_my).zh, () => _pickLang(mine: true)),
              const Icon(Icons.sync_alt, color: Color(0xFF9CA3AF), size: 18),
              _langButton(langOf(_other).zh, () => _pickLang(mine: false)),
              const Spacer(),
              IconButton(
                tooltip: s.flag('f2f.tts_me', true) ? '朗读我说的话的译文给对方听（开）' : '朗读我说的话的译文给对方听（关）',
                onPressed: () => _set('f2f.tts_me', !s.flag('f2f.tts_me', true)),
                icon: Icon(s.flag('f2f.tts_me', true) ? Icons.volume_up : Icons.volume_off, color: Colors.white),
              ),
              IconButton(tooltip: '打字', onPressed: _type, icon: const Icon(Icons.keyboard_alt_outlined, color: Colors.white)),
              PopupMenuButton<String>(
                icon: const Icon(Icons.more_vert, color: Colors.white),
                onSelected: _menu,
                itemBuilder: (_) => [
                  CheckedPopupMenuItem(value: 'tts_other', checked: s.flag('f2f.tts_other'), child: const Text('也朗读对方的话的译文（戴耳机）')),
                  CheckedPopupMenuItem(value: 'source', checked: s.flag('f2f.show_source', true), child: const Text('显示对方的原文')),
                  CheckedPopupMenuItem(value: 'default_manual', checked: s.str('f2f.mode', 'auto') == 'manual', child: const Text('打开时默认手动指定谁在说')),
                  const PopupMenuItem(value: 'bigger', child: Text('字放大')),
                  const PopupMenuItem(value: 'smaller', child: Text('字缩小')),
                  if (!running) const PopupMenuItem(value: 'clear', child: Text('清屏')),
                ],
              ),
            ],
          ),
          Row(
            children: [
              const SizedBox(width: 6),
              seg(Speaker.me, '我说'),
              seg('auto', '自动'),
              seg(Speaker.other, '对方说'),
              const SizedBox(width: 6),
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  foregroundColor: const Color(0xFFE5E7EB),
                  side: const BorderSide(color: Color(0xFF4B5563)),
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
                  visualDensity: VisualDensity.compact,
                ),
                onPressed: _phrases,
                icon: const Icon(Icons.chat_bubble_outline, size: 18),
                label: const Text('常用句'),
              ),
              const SizedBox(width: 8),
              SizedBox(
                width: 58,
                height: 58,
                child: FloatingActionButton(
                  heroTag: 'f2f_mic',
                  elevation: 0,
                  backgroundColor: running ? AppColors.danger : AppColors.primary,
                  foregroundColor: Colors.white,
                  onPressed: st.starting ? null : _startStop,
                  child: st.starting
                      ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.5, color: Colors.white))
                      : Icon(running ? Icons.stop : Icons.mic, size: 30),
                ),
              ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.only(top: 6, left: 10, right: 6),
            child: Text(
              _statusText(),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: TextStyle(color: running ? const Color(0xFF86EFAC) : const Color(0xFF9CA3AF), fontSize: 12.5),
            ),
          ),
        ],
      ),
    );
  }

  Widget _langButton(String text, VoidCallback onTap) => TextButton(
    style: TextButton.styleFrom(foregroundColor: Colors.white, padding: const EdgeInsets.symmetric(horizontal: 8), visualDensity: VisualDensity.compact),
    onPressed: onTap,
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(text, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
        const Icon(Icons.arrow_drop_down, size: 18),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: _bottomBg,
    body: ListenableBuilder(
      listenable: Listenable.merge([st, s]),
      builder: (context, _) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(child: RotatedBox(quarterTurns: 2, child: _otherSide())),
          _bar(),
          Expanded(child: _mySide()),
        ],
      ),
    ),
  );
}

/// 常用句：按场景分组，加上自己加的句子。点一句就当作我说的。
class _PhraseSheet extends StatefulWidget {
  const _PhraseSheet(this.s);

  final Settings s;

  @override
  State<_PhraseSheet> createState() => _PhraseSheetState();
}

class _PhraseSheetState extends State<_PhraseSheet> {
  Settings get s => widget.s;

  List<String> get _mine => s.strings('f2f.my_phrases');

  Future<void> _add() async {
    final t = await promptText(context, '添加常用句', hint: '例如：我在青藏高原做野外观测。');
    if (t == null || t.trim().isEmpty) return;
    s.set('f2f.my_phrases', [..._mine, t.trim()]);
    await s.commit();
    if (mounted) setState(() {});
  }

  Future<void> _remove(String t) async {
    s.set('f2f.my_phrases', [for (final x in _mine) if (x != t) x]);
    await s.commit();
    if (mounted) setState(() {});
  }

  Widget _chip(String t, {bool removable = false}) => InputChip(
    label: Text(t),
    onPressed: () => Navigator.pop(context, t),
    onDeleted: removable ? () => _remove(t) : null,
  );

  @override
  Widget build(BuildContext context) => DraggableScrollableSheet(
    expand: false,
    initialChildSize: 0.6,
    maxChildSize: 0.92,
    builder: (c, sc) => ListView(
      controller: sc,
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
      children: [
        Row(
          children: [
            const Expanded(child: Text('常用句（点一句，译成对方的语言）', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600))),
            TextButton.icon(onPressed: _add, icon: const Icon(Icons.add), label: const Text('添加')),
          ],
        ),
        if (_mine.isNotEmpty) ...[
          const Padding(padding: EdgeInsets.only(top: 8, bottom: 4), child: Text('我的', style: TextStyle(color: AppColors.muted))),
          Wrap(spacing: 8, runSpacing: 6, children: [for (final t in _mine) _chip(t, removable: true)]),
        ],
        for (final g in f2fPhraseGroups.entries) ...[
          Padding(padding: const EdgeInsets.only(top: 12, bottom: 4), child: Text(g.key, style: const TextStyle(color: AppColors.muted))),
          Wrap(spacing: 8, runSpacing: 6, children: [for (final t in g.value) _chip(t)]),
        ],
      ],
    ),
  );
}
