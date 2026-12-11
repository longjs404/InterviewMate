/// 手机浏览器直接看的网页版（不装 App 也能用；苹果手机也行）。电脑端 LanServer 在 / 提供。
const webViewerHtml = r'''<!DOCTYPE html>
<html lang="zh-CN">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
<meta name="theme-color" content="#0F121A">
<title>InterviewMate 实时翻译</title>
<style>
  :root { --fs: 1; }
  * { box-sizing: border-box; }
  html, body { margin: 0; height: 100%; background: #0F121A; color: #F9FAFB; font-family: "PingFang SC", "Microsoft YaHei UI", "Noto Sans CJK SC", system-ui, sans-serif; -webkit-text-size-adjust: 100%; }
  body { display: flex; flex-direction: column; overflow: hidden; }
  #bar { display: flex; align-items: center; gap: 6px; padding: 6px 10px; padding-top: max(6px, env(safe-area-inset-top)); background: #151A24; font-size: 14px; flex: none; }
  #bar .tab { padding: 5px 10px; border-radius: 14px; color: #9CA3AF; cursor: pointer; white-space: nowrap; }
  #bar .tab.on { background: #1F2937; color: #F9FAFB; font-weight: 600; }
  #bar .sp { flex: 1; }
  #bar button, .ctl button { background: #1F2937; color: #E5E7EB; border: 1px solid #374151; border-radius: 8px; padding: 5px 10px; font-size: 14px; }
  #dot { width: 9px; height: 9px; border-radius: 50%; background: #6B7280; flex: none; }
  #dot.ok { background: #22C55E; } #dot.bad { background: #EF4444; }
  #pages { flex: 1; display: flex; overflow-x: auto; scroll-snap-type: x mandatory; scrollbar-width: none; }
  #pages::-webkit-scrollbar { display: none; }
  .page { flex: none; width: 100%; height: 100%; scroll-snap-align: start; overflow-y: auto; padding: 12px 16px 24px; padding-left: max(16px, env(safe-area-inset-left)); padding-right: max(16px, env(safe-area-inset-right)); }
  .cap { display: flex; flex-direction: column; justify-content: flex-end; min-height: 100%; text-align: center; }
  .src { font-size: calc(26px * var(--fs)); line-height: 1.35; color: #F9FAFB; margin-top: 10px; }
  .src.live { color: #9CA3AF; font-style: italic; }
  .tr { font-size: calc(32px * var(--fs)); line-height: 1.35; color: #FCD34D; margin-top: 2px; }
  .tr.live { color: #9CA3AF; }
  .term { color: #7DD3FC; }
  .me { font-size: calc(19px * var(--fs)); color: #93C5FD; margin-top: 8px; }
  .ph { color: #6B7280; font-size: calc(18px * var(--fs)); }
  .st { color: #9CA3AF; font-size: calc(13px * var(--fs)); margin-bottom: 6px; }
  .st.err { color: #FCA5A5; }
  .p { font-size: calc(18px * var(--fs)); line-height: 1.45; }
  .p .h { font-weight: 700; color: #5EEAD4; } .p .h.w { color: #FDBA74; }
  .p .open { color: #E5E7EB; font-style: italic; } .p .zh { color: #FCD34D; }
  .p .num { color: #FFF; font-weight: 700; font-size: 1.06em; margin-top: 6px; }
  .p .ind { color: #FCD34D; padding-left: 1.2em; }
  .row { margin-bottom: 10px; font-size: calc(17px * var(--fs)); line-height: 1.4; border-radius: 6px; padding: 2px 4px; }
  .row.sel { background: #5C4A12; }
  .chip { display: inline-block; font-size: 0.72em; padding: 0 6px; border-radius: 4px; color: #FFF; background: #0F766E; }
  .chip.me { background: #1D4ED8; }
  .ts { color: #9CA3AF; font-size: 0.72em; margin-left: 6px; }
  .rme { color: #93C5FD; }
  .ctl { display: flex; flex-wrap: wrap; gap: 8px; margin-top: 12px; }
  .ctl input { flex: 1; min-width: 160px; background: #111827; color: #FFF; border: 1px solid #A78BFA; border-radius: 8px; padding: 7px 10px; font-size: 15px; }
  #login { position: fixed; inset: 0; background: #0F121Aee; display: none; align-items: center; justify-content: center; flex-direction: column; gap: 12px; }
  #login input { font-size: 22px; width: 180px; text-align: center; padding: 8px; border-radius: 8px; border: 1px solid #374151; background: #111827; color: #FFF; letter-spacing: 4px; }
  #msg { position: fixed; left: 50%; bottom: 20px; transform: translateX(-50%); background: #111827; color: #FFF; padding: 8px 14px; border-radius: 8px; display: none; font-size: 14px; }
</style>
</head>
<body>
<div id="bar">
  <span id="dot"></span>
  <span class="tab on" data-i="0">翻译</span><span class="tab" data-i="1">AI 回答</span><span class="tab" data-i="2">表达助手</span><span class="tab" data-i="3">对话记录</span>
  <span class="sp"></span>
  <button id="minus">A-</button><button id="plus">A+</button><button id="full">全屏</button>
</div>
<div id="pages">
  <div class="page"><div class="cap" id="cap"></div></div>
  <div class="page"><div class="st" id="ast"></div><div class="p" id="ans"></div><div class="ctl ctlbox"><button data-a="ai_answer_now">AI 立即回答</button><button data-a="history_prev">上一个问题</button><button data-a="history_next">下一个</button><button data-a="toggle_auto_answer">自动回答开关</button></div></div>
  <div class="page"><div class="st" id="hst"></div><div class="p" id="hint"></div><div class="ctl ctlbox"><button data-a="assistant_help_now">求助</button><button data-a="quick_phrases">应急表达</button><input id="ex" placeholder="输入中文，求地道英文表达"><button id="exgo">中译英</button></div></div>
  <div class="page" id="hisp"><div id="his"></div></div>
</div>
<div id="login"><div>输入电脑上显示的 6 位口令</div><input id="tok" inputmode="numeric" maxlength="12"><button id="tokgo">连接</button></div>
<div id="msg"></div>
<script>
(function () {
  var q = new URLSearchParams(location.search);
  var token = q.get('t') || localStorage.getItem('im_token') || '';
  var S = { entries: [], answer: { text: '', status: '' }, hint: { text: '', title: '' }, info: '', pace: null, mode: 'interview', selected: [], running: false };
  var ws = null, retry = 0, control = false, fs = parseFloat(localStorage.getItem('im_fs') || '1');
  var $ = function (id) { return document.getElementById(id); };
  function esc(s) { return String(s == null ? '' : s).replace(/[&<>"']/g, function (c) { return { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]; }); }
  function toast(t) { var m = $('msg'); m.textContent = t; m.style.display = 'block'; clearTimeout(toast.t); toast.t = setTimeout(function () { m.style.display = 'none'; }, 2500); }
  function setFs(v) { fs = Math.max(0.6, Math.min(2.5, v)); document.documentElement.style.setProperty('--fs', fs); localStorage.setItem('im_fs', fs); }
  setFs(fs);
  function fmt(t) { t = Math.max(0, Math.floor(t || 0)); var m = Math.floor(t / 60), s = t % 60; return (m < 10 ? '0' : '') + m + ':' + (s < 10 ? '0' : '') + s; }
  function points(text) {
    var out = [];
    String(text || '').split('\n').forEach(function (raw) {
      var line = raw.replace(/\s+$/, ''); if (!line.trim()) return;
      var s = line.trim().replace(/\*\*/g, '');
      var m = s.match(/^【(.+?)】(.*)$/);
      if (m) { var w = (m[1] === '提醒' || m[1] === '错误') ? ' w' : ''; var cls = m[1] === '开场' ? 'open' : 'zh'; out.push('<div><span class="h' + w + '">【' + esc(m[1]) + '】</span><span class="' + cls + '">' + esc(m[2].trim()) + '</span></div>'); }
      else if (/^\d+[.、)]/.test(s)) out.push('<div class="num">' + esc(s) + '</div>');
      else if (/^[ \t　]/.test(line) || /[一-鿿]/.test(s.slice(0, 6))) out.push('<div class="ind">' + esc(s) + '</div>');
      else if (s.charAt(0) === '•') out.push('<div class="zh">' + esc(s) + '</div>');
      else out.push('<div>' + esc(s) + '</div>');
    });
    return out.join('');
  }
  var dirty = false;
  function render() { dirty = true; }
  function draw() {
    if (!dirty) return; dirty = false;
    var others = S.entries.filter(function (e) { return e.speaker === 'interviewer' && e.text; });
    var shown = others.slice(-3), h = [];
    shown.forEach(function (e) {
      h.push('<div class="src' + (e.final ? '' : ' live') + '">' + esc(e.text) + '</div>');
      var tr = e.trans || e.trans_live;
      if (tr) h.push('<div class="tr' + (e.trans ? '' : ' live') + '">' + esc(tr) + '</div>');
    });
    if (!h.length) h.push('<div class="ph">' + (S.running ? '正在听…对方说话后这里显示原文和译文' : '等待电脑开始会话…') + '</div>');
    $('cap').innerHTML = h.join('');
    var st = [S.info, S.answer.status].filter(Boolean).join(' · ');
    $('ast').textContent = st; $('ast').className = 'st' + (S.answer.status === '错误' ? ' err' : '');
    $('ans').innerHTML = S.answer.text ? points(S.answer.text) : '<div class="ph">对方问完问题后，这里会给出回答要点。</div>';
    var hs = S.hint.title || ''; if (S.pace) hs += (hs ? ' · ' : '') + '语速 ' + S.pace + ' 词/分';
    $('hst').textContent = hs; $('hst').className = 'st' + (S.hint.title === '错误' ? ' err' : '');
    $('hint').innerHTML = S.hint.text ? points(S.hint.text) : '<div class="ph">卡壳时这里会给出提示。</div>';
    var meeting = S.mode === 'meeting', sel = {}; (S.selected || []).forEach(function (i) { sel[i] = 1; });
    var rows = S.entries.slice(-150).filter(function (e) { return e.text; }).map(function (e) {
      var o = e.speaker === 'interviewer', tr = e.trans || e.trans_live;
      return '<div class="row' + (sel[e.id] ? ' sel' : '') + '"><span class="chip' + (o ? '' : ' me') + '">' + (o ? (meeting ? '发言人' : '面试官') : '我') + '</span><span class="ts">' + fmt(e.t0) + '</span><br><span class="' + (o ? '' : 'rme') + '">' + esc(e.text) + '</span>' + (tr ? '<br><span style="color:' + (e.trans ? '#FCD34D' : '#9CA3AF') + '">' + esc(tr) + '</span>' : '') + '</div>';
    });
    var hp = $('hisp'), atBottom = hp.scrollTop + hp.clientHeight >= hp.scrollHeight - 40;
    $('his').innerHTML = rows.join('') || '<div class="ph">对话会按时间顺序记在这里。</div>';
    if (atBottom) hp.scrollTop = hp.scrollHeight;
    var cp = document.querySelector('#pages .page'); cp.scrollTop = cp.scrollHeight;
    Array.prototype.forEach.call(document.querySelectorAll('.ctlbox'), function (b) { b.style.display = control ? 'flex' : 'none'; });
  }
  setInterval(draw, 120);
  function upsert(e) { for (var i = S.entries.length - 1; i >= 0; i--) { if (S.entries[i].id === e.id) { S.entries[i] = e; return; } } S.entries.push(e); S.entries.sort(function (a, b) { return a.id - b.id; }); }
  function meta(m) { S.info = m.info || ''; S.pace = m.pace; S.mode = m.mode || 'interview'; S.selected = m.selected || []; S.running = !!m.running; }
  function connect() {
    if (!token) { $('login').style.display = 'flex'; return; }
    var url = (location.protocol === 'https:' ? 'wss://' : 'ws://') + location.host + '/ws?t=' + encodeURIComponent(token) + '&name=' + encodeURIComponent('浏览器');
    try { ws = new WebSocket(url); } catch (e) { return later(); }
    var opened = false;
    ws.onopen = function () { opened = true; retry = 0; $('dot').className = 'ok'; localStorage.setItem('im_token', token); $('login').style.display = 'none'; };
    ws.onmessage = function (ev) {
      var m; try { m = JSON.parse(ev.data); } catch (e) { return; }
      if (m.type === 'hello') { control = !!m.control; document.title = 'InterviewMate · ' + (m.name || ''); }
      else if (m.type === 'snapshot') { S.entries = m.entries || []; S.answer = m.answer || S.answer; S.hint = m.hint || S.hint; meta(m); }
      else if (m.type === 'entry') upsert(m.entry);
      else if (m.type === 'remove') S.entries = S.entries.filter(function (e) { return e.id !== m.id; });
      else if (m.type === 'clear') { S.entries = []; }
      else if (m.type === 'answer') S.answer = { text: m.text, status: m.status };
      else if (m.type === 'hint') S.hint = { text: m.text, title: m.title };
      else if (m.type === 'meta') meta(m);
      else if (m.type === 'toast') toast(m.text);
      render();
    };
    ws.onclose = function () { $('dot').className = 'bad'; if (!opened && retry === 0) { toast('口令不对或电脑没开手机连接'); $('login').style.display = 'flex'; return; } later(); };
  }
  function later() { retry++; setTimeout(connect, Math.min(10, retry) * 1000); }
  function send(a, t) { if (ws && ws.readyState === 1) { ws.send(JSON.stringify({ type: 'cmd', action: a, text: t || '' })); toast('已发送到电脑'); } }
  Array.prototype.forEach.call(document.querySelectorAll('.ctl button[data-a]'), function (b) { b.onclick = function () { send(b.getAttribute('data-a')); }; });
  $('exgo').onclick = function () { var t = $('ex').value.trim(); if (t) { send('express', t); $('ex').value = ''; } };
  $('tokgo').onclick = function () { token = $('tok').value.trim(); retry = 0; connect(); };
  $('plus').onclick = function () { setFs(fs + 0.1); };
  $('minus').onclick = function () { setFs(fs - 0.1); };
  $('full').onclick = function () {
    var d = document.documentElement;
    var p = d.requestFullscreen ? d.requestFullscreen() : (d.webkitRequestFullscreen ? d.webkitRequestFullscreen() : null);
    if (p && p.then) p.then(function () { if (screen.orientation && screen.orientation.lock) screen.orientation.lock('landscape').catch(function () {}); }).catch(function () {});
  };
  var tabs = document.querySelectorAll('#bar .tab'), pages = $('pages');
  Array.prototype.forEach.call(tabs, function (t) { t.onclick = function () { pages.scrollTo({ left: pages.clientWidth * (+t.getAttribute('data-i')), behavior: 'smooth' }); }; });
  pages.addEventListener('scroll', function () { var i = Math.round(pages.scrollLeft / pages.clientWidth); Array.prototype.forEach.call(tabs, function (t, k) { t.className = 'tab' + (k === i ? ' on' : ''); }); });
  connect();
})();
</script>
</body>
</html>
''';
