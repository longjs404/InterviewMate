// InterviewMate Windows 原生部分：浮窗、快捷键、托盘、输入框、共享屏幕隐藏。
// 所有窗口都属于一个独立的原生界面线程（有自己的消息循环）；Dart 线程的调用通过 SendMessage 转到这个线程执行。
#ifndef UNICODE
#define UNICODE
#endif
#ifndef _UNICODE
#define _UNICODE
#endif
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#include <shellapi.h>
#include <shellscalingapi.h>

#include <algorithm>
#include <cmath>
#include <cstring>
#include <functional>
#include <map>
#include <deque>
#include <mutex>
#include <string>
#include <vector>

#include "im_native.h"

namespace {

const UINT WM_IM_CALL = WM_APP + 0x51;
const UINT WM_IM_TRAY = WM_APP + 0x52;
const UINT WM_RUNNER_AFFINITY = WM_APP + 0x101;  // 由 runner 处理（见 win32_window.cpp）
const DWORD WDA_EXCLUDE = 0x00000011;            // WDA_EXCLUDEFROMCAPTURE
const UINT TRAY_ID = 1;
const UINT_PTR TIMER_TOPMOST = 1;

im_event_cb g_cb = nullptr;
HINSTANCE g_inst = nullptr;
HANDLE g_thread = nullptr;
DWORD g_tid = 0;
HWND g_msgwnd = nullptr;
HANDLE g_ready = nullptr;
UINT g_taskbar_created = 0;
std::mutex g_err_mu;
std::wstring g_err;

struct Overlay {
  int id = 0;
  HWND hwnd = nullptr;
  bool locked = true;
  bool visible = false;
  bool exclude = true;
  HDC memdc = nullptr;
  HBITMAP dib = nullptr;
  HGDIOBJ old = nullptr;
  void* bits = nullptr;
  int dibw = 0, dibh = 0;
  bool in_size_move = false;
};
std::map<int, Overlay*> g_overlays;

// 托盘
bool g_tray_added = false;
std::wstring g_tray_tip = L"InterviewMate";
int g_tray_state = 0;
std::wstring g_tray_menu;
HICON g_tray_icon = nullptr;

// 输入框
HWND g_input = nullptr;
HWND g_input_edit = nullptr;
WNDPROC g_edit_proc = nullptr;
std::wstring g_input_result;
std::mutex g_input_mu;
HFONT g_input_font = nullptr;

// 快捷键
std::vector<int> g_hotkeys;

void set_error(const std::wstring& e) {
  std::lock_guard<std::mutex> lk(g_err_mu);
  g_err = e;
}

void emit(int kind, int a, int b) {
  if (g_cb) g_cb(kind, a, b);
}

void run_on_ui(const std::function<void()>& fn) {
  if (!g_msgwnd) return;
  if (GetCurrentThreadId() == g_tid) {
    fn();
    return;
  }
  SendMessageW(g_msgwnd, WM_IM_CALL, 0, reinterpret_cast<LPARAM>(&fn));
}

// ---------------------------------------------------------------- 共享屏幕隐藏
typedef struct {
  int attrib;
  PVOID pvData;
  SIZE_T cbData;
} WINCOMPATTRDATA;
typedef BOOL(WINAPI* PFN_SetWindowCompositionAttribute)(HWND, WINCOMPATTRDATA*);

bool apply_exclude(HWND hwnd, bool exclude) {
  BOOL ok = SetWindowDisplayAffinity(hwnd, exclude ? WDA_EXCLUDE : WDA_NONE);
  if (!ok) {
    wchar_t msg[128];
    swprintf(msg, 128, L"SetWindowDisplayAffinity 失败，错误码 %lu", GetLastError());
    set_error(msg);
  }
  // 未公开属性 WCA_EXCLUDED_FROM_DDA（24）：从桌面复制（Desktop Duplication）中排除，作为补充
  static auto fn = reinterpret_cast<PFN_SetWindowCompositionAttribute>(
      GetProcAddress(GetModuleHandleW(L"user32.dll"), "SetWindowCompositionAttribute"));
  if (fn) {
    BOOL v = exclude ? TRUE : FALSE;
    WINCOMPATTRDATA d{24, &v, sizeof(v)};
    fn(hwnd, &d);
  }
  return ok != FALSE;
}

HWND find_main_window() {
  static HWND cached = nullptr;
  if (cached && IsWindow(cached)) return cached;
  struct Ctx {
    DWORD pid;
    HWND found;
  } ctx{GetCurrentProcessId(), nullptr};
  EnumWindows(
      [](HWND h, LPARAM lp) -> BOOL {
        auto* c = reinterpret_cast<Ctx*>(lp);
        DWORD pid = 0;
        GetWindowThreadProcessId(h, &pid);
        if (pid != c->pid) return TRUE;
        wchar_t cls[64];
        GetClassNameW(h, cls, 64);
        if (wcscmp(cls, L"FLUTTER_RUNNER_WIN32_WINDOW") == 0) {
          c->found = h;
          return FALSE;
        }
        return TRUE;
      },
      reinterpret_cast<LPARAM>(&ctx));
  cached = ctx.found;
  return cached;
}

// ---------------------------------------------------------------- 浮窗
Overlay* find_overlay(int id) {
  auto it = g_overlays.find(id);
  return it == g_overlays.end() ? nullptr : it->second;
}

Overlay* overlay_of(HWND h) {
  for (auto& kv : g_overlays) {
    if (kv.second->hwnd == h) return kv.second;
  }
  return nullptr;
}

void apply_locked(Overlay* o) {
  LONG_PTR ex = GetWindowLongPtrW(o->hwnd, GWL_EXSTYLE);
  ex |= WS_EX_LAYERED | WS_EX_TOOLWINDOW | WS_EX_TOPMOST | WS_EX_NOACTIVATE;
  if (o->locked) {
    ex |= WS_EX_TRANSPARENT;
  } else {
    ex &= ~static_cast<LONG_PTR>(WS_EX_TRANSPARENT);
  }
  SetWindowLongPtrW(o->hwnd, GWL_EXSTYLE, ex);
  SetWindowPos(o->hwnd, HWND_TOPMOST, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE | SWP_FRAMECHANGED);
}

LRESULT CALLBACK overlay_proc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
  Overlay* o = overlay_of(hwnd);
  switch (msg) {
    case WM_NCHITTEST: {
      if (!o || o->locked) return HTTRANSPARENT;
      POINT pt{static_cast<short>(LOWORD(lp)), static_cast<short>(HIWORD(lp))};
      RECT r;
      GetWindowRect(hwnd, &r);
      const int b = MulDiv(8, GetDpiForWindow(hwnd), 96);
      bool l = pt.x < r.left + b, rr = pt.x >= r.right - b, t = pt.y < r.top + b, bt = pt.y >= r.bottom - b;
      if (t && l) return HTTOPLEFT;
      if (t && rr) return HTTOPRIGHT;
      if (bt && l) return HTBOTTOMLEFT;
      if (bt && rr) return HTBOTTOMRIGHT;
      if (l) return HTLEFT;
      if (rr) return HTRIGHT;
      if (t) return HTTOP;
      if (bt) return HTBOTTOM;
      return HTCAPTION;
    }
    case WM_MOUSEACTIVATE:
      return MA_NOACTIVATE;
    case WM_NCLBUTTONDBLCLK:
      return 0;  // 不要双击最大化
    case WM_ENTERSIZEMOVE:
      if (o) o->in_size_move = true;
      return 0;
    case WM_EXITSIZEMOVE:
      if (o) {
        o->in_size_move = false;
        emit(IM_EV_OVERLAY_MOVED, o->id, 0);
      }
      return 0;
    case WM_SIZE:
      if (o && o->in_size_move) {
        int w = LOWORD(lp), h = HIWORD(lp);
        emit(IM_EV_OVERLAY_SIZED, o->id, (w & 0xFFFF) | ((h & 0x7FFF) << 16));
      }
      return 0;
    case WM_GETMINMAXINFO: {
      auto* mm = reinterpret_cast<MINMAXINFO*>(lp);
      mm->ptMinTrackSize.x = 160;
      mm->ptMinTrackSize.y = 48;
      return 0;
    }
    case WM_DPICHANGED: {
      auto* r = reinterpret_cast<RECT*>(lp);
      SetWindowPos(hwnd, nullptr, r->left, r->top, r->right - r->left, r->bottom - r->top,
                   SWP_NOZORDER | SWP_NOACTIVATE);
      if (o) emit(IM_EV_OVERLAY_MOVED, o->id, 1);
      return 0;
    }
    case WM_CLOSE:
      return 0;  // 只能由程序关闭
  }
  return DefWindowProcW(hwnd, msg, wp, lp);
}

void free_dib(Overlay* o) {
  if (o->memdc) {
    if (o->old) SelectObject(o->memdc, o->old);
    DeleteDC(o->memdc);
  }
  if (o->dib) DeleteObject(o->dib);
  o->memdc = nullptr;
  o->dib = nullptr;
  o->old = nullptr;
  o->bits = nullptr;
  o->dibw = o->dibh = 0;
}

bool ensure_dib(Overlay* o, int w, int h) {
  if (o->dib && o->dibw == w && o->dibh == h) return true;
  free_dib(o);
  BITMAPINFO bi{};
  bi.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
  bi.bmiHeader.biWidth = w;
  bi.bmiHeader.biHeight = -h;  // 自上而下
  bi.bmiHeader.biPlanes = 1;
  bi.bmiHeader.biBitCount = 32;
  bi.bmiHeader.biCompression = BI_RGB;
  HDC screen = GetDC(nullptr);
  o->dib = CreateDIBSection(screen, &bi, DIB_RGB_COLORS, &o->bits, nullptr, 0);
  o->memdc = CreateCompatibleDC(screen);
  ReleaseDC(nullptr, screen);
  if (!o->dib || !o->memdc) {
    free_dib(o);
    return false;
  }
  o->old = SelectObject(o->memdc, o->dib);
  o->dibw = w;
  o->dibh = h;
  return true;
}

void present(Overlay* o, const uint8_t* px, int w, int h) {
  if (w <= 0 || h <= 0) return;
  if (o->in_size_move) {
    // 拖动改大小时，尺寸不对的旧画面不要贴（否则窗口会被弹回旧尺寸）
    RECT cur;
    GetWindowRect(o->hwnd, &cur);
    if (cur.right - cur.left != w || cur.bottom - cur.top != h) return;
  }
  if (!ensure_dib(o, w, h)) return;
  // Flutter 给的是预乘透明度的 RGBA，分层窗口要预乘的 BGRA：交换红蓝通道
  const uint32_t* src_px = reinterpret_cast<const uint32_t*>(px);
  uint32_t* dst_px = static_cast<uint32_t*>(o->bits);
  const size_t n = static_cast<size_t>(w) * h;
  for (size_t i = 0; i < n; i++) {
    const uint32_t v = src_px[i];
    dst_px[i] = (v & 0xFF00FF00u) | ((v & 0x000000FFu) << 16) | ((v >> 16) & 0x000000FFu);
  }
  RECT r;
  GetWindowRect(o->hwnd, &r);
  POINT dst{r.left, r.top};
  POINT src{0, 0};
  SIZE sz{w, h};
  BLENDFUNCTION bf{AC_SRC_OVER, 0, 255, AC_SRC_ALPHA};
  HDC screen = GetDC(nullptr);
  UpdateLayeredWindow(o->hwnd, screen, &dst, &sz, o->memdc, &src, 0, &bf, ULW_ALPHA);
  ReleaseDC(nullptr, screen);
}

// ---------------------------------------------------------------- 托盘
HICON make_state_icon(int state) {
  int size = GetSystemMetrics(SM_CXSMICON);
  if (size <= 0) size = 16;
  HICON base = static_cast<HICON>(LoadImageW(GetModuleHandleW(nullptr), MAKEINTRESOURCEW(101), IMAGE_ICON, size, size, 0));
  if (!base) base = LoadIconW(nullptr, IDI_APPLICATION);
  std::vector<uint32_t> px(static_cast<size_t>(size) * size, 0);
  // 取出图标像素（32 位带透明度）
  ICONINFO ii{};
  if (GetIconInfo(base, &ii)) {
    BITMAPINFO bi{};
    bi.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
    bi.bmiHeader.biWidth = size;
    bi.bmiHeader.biHeight = -size;
    bi.bmiHeader.biPlanes = 1;
    bi.bmiHeader.biBitCount = 32;
    bi.bmiHeader.biCompression = BI_RGB;
    HDC dc = GetDC(nullptr);
    if (ii.hbmColor) GetDIBits(dc, ii.hbmColor, 0, size, px.data(), &bi, DIB_RGB_COLORS);
    ReleaseDC(nullptr, dc);
    if (ii.hbmColor) DeleteObject(ii.hbmColor);
    if (ii.hbmMask) DeleteObject(ii.hbmMask);
  }
  bool has_alpha = false;
  for (auto v : px) {
    if (v >> 24) {
      has_alpha = true;
      break;
    }
  }
  if (!has_alpha) {
    for (auto& v : px) v |= 0xFF000000u;
  }
  // 右下角画一个状态圆点
  uint32_t color = 0;  // BGRA
  switch (state) {
    case 1: color = 0x22C55E; break;  // 绿：运行中
    case 2: color = 0xEF4444; break;  // 红：出错
    case 3: color = 0x3B82F6; break;  // 蓝：模拟面试
    default: color = 0; break;
  }
  if (color) {
    const double r = size * 0.24, cx = size - r - 0.5, cy = size - r - 0.5;
    const uint8_t cr = (color >> 16) & 0xFF, cg = (color >> 8) & 0xFF, cb = color & 0xFF;
    for (int y = 0; y < size; y++) {
      for (int x = 0; x < size; x++) {
        double d = std::sqrt((x + 0.5 - cx) * (x + 0.5 - cx) + (y + 0.5 - cy) * (y + 0.5 - cy));
        double ring = std::min(1.0, std::max(0.0, r + 1.2 - d));   // 白色描边
        double fill = std::min(1.0, std::max(0.0, r - d));
        if (ring <= 0) continue;
        uint32_t& p = px[static_cast<size_t>(y) * size + x];
        double a0 = (p >> 24) / 255.0;
        double b0 = (p & 0xFF), g0 = ((p >> 8) & 0xFF), r0 = ((p >> 16) & 0xFF);
        // 先叠白边，再叠颜色（预乘前的普通混合）
        double br = 255 * ring + r0 * (1 - ring), bg = 255 * ring + g0 * (1 - ring), bb = 255 * ring + b0 * (1 - ring);
        double ba = ring + a0 * (1 - ring);
        double fr = cr * fill + br * (1 - fill), fg = cg * fill + bg * (1 - fill), fb = cb * fill + bb * (1 - fill);
        double fa = fill + ba * (1 - fill);
        p = (static_cast<uint32_t>(fa * 255) << 24) | (static_cast<uint32_t>(fr) << 16) | (static_cast<uint32_t>(fg) << 8) |
            static_cast<uint32_t>(fb);
      }
    }
  }
  BITMAPV5HEADER bh{};
  bh.bV5Size = sizeof(bh);
  bh.bV5Width = size;
  bh.bV5Height = -size;
  bh.bV5Planes = 1;
  bh.bV5BitCount = 32;
  bh.bV5Compression = BI_BITFIELDS;
  bh.bV5RedMask = 0x00FF0000;
  bh.bV5GreenMask = 0x0000FF00;
  bh.bV5BlueMask = 0x000000FF;
  bh.bV5AlphaMask = 0xFF000000;
  void* bits = nullptr;
  HDC dc = GetDC(nullptr);
  HBITMAP color_bmp = CreateDIBSection(dc, reinterpret_cast<BITMAPINFO*>(&bh), DIB_RGB_COLORS, &bits, nullptr, 0);
  ReleaseDC(nullptr, dc);
  if (!color_bmp) return base;
  std::memcpy(bits, px.data(), px.size() * 4);
  HBITMAP mask = CreateBitmap(size, size, 1, 1, nullptr);
  ICONINFO ni{};
  ni.fIcon = TRUE;
  ni.hbmColor = color_bmp;
  ni.hbmMask = mask;
  HICON icon = CreateIconIndirect(&ni);
  DeleteObject(color_bmp);
  DeleteObject(mask);
  return icon ? icon : base;
}

void tray_apply(DWORD op) {
  NOTIFYICONDATAW nid{};
  nid.cbSize = sizeof(nid);
  nid.hWnd = g_msgwnd;
  nid.uID = TRAY_ID;
  nid.uFlags = NIF_ICON | NIF_TIP | NIF_MESSAGE | NIF_SHOWTIP;
  nid.uCallbackMessage = WM_IM_TRAY;
  HICON old = g_tray_icon;
  g_tray_icon = make_state_icon(g_tray_state);
  nid.hIcon = g_tray_icon;
  wcsncpy_s(nid.szTip, g_tray_tip.c_str(), _TRUNCATE);
  if (op == NIM_ADD) {
    if (Shell_NotifyIconW(NIM_ADD, &nid)) {
      nid.uVersion = NOTIFYICON_VERSION_4;
      Shell_NotifyIconW(NIM_SETVERSION, &nid);
      g_tray_added = true;
    }
  } else {
    Shell_NotifyIconW(NIM_MODIFY, &nid);
  }
  if (old) DestroyIcon(old);
}

void tray_menu() {
  HMENU m = CreatePopupMenu();
  size_t pos = 0;
  while (pos < g_tray_menu.size()) {
    size_t end = g_tray_menu.find(L'\n', pos);
    if (end == std::wstring::npos) end = g_tray_menu.size();
    std::wstring line = g_tray_menu.substr(pos, end - pos);
    pos = end + 1;
    size_t t1 = line.find(L'\t');
    size_t t2 = t1 == std::wstring::npos ? std::wstring::npos : line.find(L'\t', t1 + 1);
    if (t2 == std::wstring::npos) continue;
    int id = _wtoi(line.substr(0, t1).c_str());
    int flags = _wtoi(line.substr(t1 + 1, t2 - t1 - 1).c_str());
    std::wstring label = line.substr(t2 + 1);
    if (flags & 4) {
      AppendMenuW(m, MF_SEPARATOR, 0, nullptr);
      continue;
    }
    UINT f = MF_STRING;
    if (flags & 1) f |= MF_CHECKED;
    if (flags & 2) f |= MF_GRAYED;
    AppendMenuW(m, f, id, label.c_str());
  }
  POINT pt;
  GetCursorPos(&pt);
  SetForegroundWindow(g_msgwnd);
  int cmd = TrackPopupMenu(m, TPM_RETURNCMD | TPM_RIGHTBUTTON | TPM_NONOTIFY, pt.x, pt.y, 0, g_msgwnd, nullptr);
  PostMessageW(g_msgwnd, WM_NULL, 0, 0);
  DestroyMenu(m);
  if (cmd > 0) emit(IM_EV_TRAY_MENU, cmd, 0);
}

// ---------------------------------------------------------------- 输入框
void input_close(bool ok) {
  if (!g_input) return;
  if (ok) {
    int n = GetWindowTextLengthW(g_input_edit);
    std::wstring s(static_cast<size_t>(n) + 1, L'\0');
    GetWindowTextW(g_input_edit, &s[0], n + 1);
    s.resize(static_cast<size_t>(n));
    std::lock_guard<std::mutex> lk(g_input_mu);
    g_input_result = s;
  }
  HWND w = g_input;
  g_input = nullptr;
  g_input_edit = nullptr;
  DestroyWindow(w);
  emit(IM_EV_INPUT, ok ? 1 : 0, 0);
}

LRESULT CALLBACK edit_proc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
  if (msg == WM_KEYDOWN) {
    if (wp == VK_RETURN) {
      input_close(true);
      return 0;
    }
    if (wp == VK_ESCAPE) {
      input_close(false);
      return 0;
    }
  }
  if (msg == WM_CHAR && (wp == L'\r' || wp == 27)) return 0;
  return CallWindowProcW(g_edit_proc, hwnd, msg, wp, lp);
}

LRESULT CALLBACK input_proc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
  switch (msg) {
    case WM_CLOSE:
      input_close(false);
      return 0;
    case WM_SETFOCUS:
      if (g_input_edit) SetFocus(g_input_edit);
      return 0;
    case WM_CTLCOLOREDIT: {
      HDC dc = reinterpret_cast<HDC>(wp);
      SetTextColor(dc, RGB(17, 24, 39));
      SetBkColor(dc, RGB(255, 255, 255));
      return reinterpret_cast<LRESULT>(GetStockObject(WHITE_BRUSH));
    }
  }
  return DefWindowProcW(hwnd, msg, wp, lp);
}

bool g_input_exclude = true;

void input_show(const std::wstring& title, const std::wstring& text) {
  if (g_input) {
    SetForegroundWindow(g_input);
    return;
  }
  POINT pt;
  GetCursorPos(&pt);
  HMONITOR mon = MonitorFromPoint(pt, MONITOR_DEFAULTTONEAREST);
  MONITORINFO mi{sizeof(mi)};
  GetMonitorInfoW(mon, &mi);
  UINT dpi = 96, dy = 96;
  GetDpiForMonitor(mon, MDT_EFFECTIVE_DPI, &dpi, &dy);
  const int w = MulDiv(640, dpi, 96), h = MulDiv(110, dpi, 96);
  const int x = mi.rcWork.left + (mi.rcWork.right - mi.rcWork.left - w) / 2;
  const int y = mi.rcWork.top + (mi.rcWork.bottom - mi.rcWork.top) / 3;
  g_input = CreateWindowExW(WS_EX_TOPMOST | WS_EX_TOOLWINDOW, L"IMInputBox", title.c_str(), WS_POPUP | WS_CAPTION | WS_SYSMENU,
                            x, y, w, h, nullptr, nullptr, g_inst, nullptr);
  if (!g_input) return;
  if (g_input_exclude) apply_exclude(g_input, true);
  RECT rc;
  GetClientRect(g_input, &rc);
  const int pad = MulDiv(10, dpi, 96);
  g_input_edit = CreateWindowExW(WS_EX_CLIENTEDGE, L"EDIT", text.c_str(), WS_CHILD | WS_VISIBLE | ES_AUTOHSCROLL, pad, pad,
                                 rc.right - 2 * pad, rc.bottom - 2 * pad, g_input, nullptr, g_inst, nullptr);
  if (g_input_font) DeleteObject(g_input_font);
  g_input_font = CreateFontW(-MulDiv(18, dpi, 96), 0, 0, 0, FW_NORMAL, FALSE, FALSE, FALSE, DEFAULT_CHARSET, OUT_DEFAULT_PRECIS,
                             CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY, DEFAULT_PITCH, L"Microsoft YaHei UI");
  SendMessageW(g_input_edit, WM_SETFONT, reinterpret_cast<WPARAM>(g_input_font), TRUE);
  g_edit_proc = reinterpret_cast<WNDPROC>(SetWindowLongPtrW(g_input_edit, GWLP_WNDPROC, reinterpret_cast<LONG_PTR>(edit_proc)));
  SendMessageW(g_input_edit, EM_SETSEL, 0, -1);
  ShowWindow(g_input, SW_SHOW);
  // 抢到前台，让输入法生效
  DWORD fg = GetWindowThreadProcessId(GetForegroundWindow(), nullptr);
  if (fg && fg != g_tid) AttachThreadInput(fg, g_tid, TRUE);
  SetForegroundWindow(g_input);
  SetFocus(g_input_edit);
  if (fg && fg != g_tid) AttachThreadInput(fg, g_tid, FALSE);
}

// ---------------------------------------------------------------- 消息窗口
LRESULT CALLBACK msg_proc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
  if (msg == WM_IM_CALL) {
    (*reinterpret_cast<const std::function<void()>*>(lp))();
    return 0;
  }
  if (msg == WM_HOTKEY) {
    emit(IM_EV_HOTKEY, static_cast<int>(wp), 0);
    return 0;
  }
  if (msg == WM_IM_TRAY) {
    UINT ev = LOWORD(lp);
    if (ev == WM_CONTEXTMENU || ev == WM_RBUTTONUP) {
      tray_menu();
    } else if (ev == WM_LBUTTONDBLCLK) {
      emit(IM_EV_TRAY_CLICK, 2, 0);
    } else if (ev == NIN_SELECT || ev == WM_LBUTTONUP) {
      emit(IM_EV_TRAY_CLICK, 1, 0);
    }
    return 0;
  }
  if (msg == WM_TIMER && wp == TIMER_TOPMOST) {
    // 会议软件全屏时也可能置顶：定时把可见的浮窗重新放到最上面
    for (auto& kv : g_overlays) {
      Overlay* o = kv.second;
      if (o->visible && !o->in_size_move) {
        SetWindowPos(o->hwnd, HWND_TOPMOST, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE | SWP_NOOWNERZORDER);
      }
    }
    return 0;
  }
  if (msg == WM_DISPLAYCHANGE || msg == WM_SETTINGCHANGE) {
    emit(IM_EV_DISPLAY, 0, 0);
  }
  if (g_taskbar_created && msg == g_taskbar_created) {
    if (g_tray_added) {
      g_tray_added = false;
      tray_apply(NIM_ADD);
    }
    return 0;
  }
  return DefWindowProcW(hwnd, msg, wp, lp);
}

DWORD WINAPI ui_thread(LPVOID) {
  SetThreadDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
  WNDCLASSEXW wc{sizeof(wc)};
  wc.lpfnWndProc = msg_proc;
  wc.hInstance = g_inst;
  wc.lpszClassName = L"IMNativeMsg";
  RegisterClassExW(&wc);
  WNDCLASSEXW oc{sizeof(oc)};
  oc.lpfnWndProc = overlay_proc;
  oc.hInstance = g_inst;
  oc.hCursor = LoadCursorW(nullptr, IDC_SIZEALL);
  oc.lpszClassName = L"IMOverlay";
  RegisterClassExW(&oc);
  WNDCLASSEXW ic{sizeof(ic)};
  ic.lpfnWndProc = input_proc;
  ic.hInstance = g_inst;
  ic.hCursor = LoadCursorW(nullptr, IDC_ARROW);
  ic.hbrBackground = reinterpret_cast<HBRUSH>(COLOR_WINDOW + 1);
  ic.lpszClassName = L"IMInputBox";
  RegisterClassExW(&ic);
  g_taskbar_created = RegisterWindowMessageW(L"TaskbarCreated");
  // 隐藏的顶层窗口（托盘菜单需要能成为前台窗口）
  g_msgwnd = CreateWindowExW(WS_EX_TOOLWINDOW, L"IMNativeMsg", L"InterviewMate native", WS_POPUP, 0, 0, 0, 0, nullptr, nullptr,
                             g_inst, nullptr);
  SetTimer(g_msgwnd, TIMER_TOPMOST, 2000, nullptr);
  SetEvent(g_ready);
  MSG m;
  while (GetMessageW(&m, nullptr, 0, 0) > 0) {
    TranslateMessage(&m);
    DispatchMessageW(&m);
  }
  return 0;
}

}  // namespace

// ==================================================================== 导出函数
extern "C" {

IM_API int32_t im_init(im_event_cb cb) {
  g_cb = cb;
  im_audio_set_callback(cb);
  if (g_thread) return 1;
  g_inst = GetModuleHandleW(nullptr);
  g_ready = CreateEventW(nullptr, TRUE, FALSE, nullptr);
  g_thread = CreateThread(nullptr, 0, ui_thread, nullptr, 0, &g_tid);
  if (!g_thread) return 0;
  WaitForSingleObject(g_ready, 5000);
  return g_msgwnd ? 1 : 0;
}

IM_API void im_shutdown(void) {
  if (!g_thread) return;
  run_on_ui([] {
    for (int id : g_hotkeys) UnregisterHotKey(g_msgwnd, id);
    g_hotkeys.clear();
    if (g_tray_added) {
      NOTIFYICONDATAW nid{};
      nid.cbSize = sizeof(nid);
      nid.hWnd = g_msgwnd;
      nid.uID = TRAY_ID;
      Shell_NotifyIconW(NIM_DELETE, &nid);
      g_tray_added = false;
    }
    for (auto& kv : g_overlays) {
      free_dib(kv.second);
      DestroyWindow(kv.second->hwnd);
      delete kv.second;
    }
    g_overlays.clear();
    if (g_input) DestroyWindow(g_input);
    g_input = nullptr;
  });
  g_cb = nullptr;
  im_audio_set_callback(nullptr);
  for (int ch = 0; ch < 2; ch++) im_audio_stop(ch);
  PostThreadMessageW(g_tid, WM_QUIT, 0, 0);
  WaitForSingleObject(g_thread, 2000);
  CloseHandle(g_thread);
  g_thread = nullptr;
  g_msgwnd = nullptr;
}

IM_API int32_t im_last_error(wchar_t* buf, int32_t cap) {
  std::lock_guard<std::mutex> lk(g_err_mu);
  if (!buf || cap <= 0) return static_cast<int32_t>(g_err.size());
  wcsncpy_s(buf, cap, g_err.c_str(), _TRUNCATE);
  return static_cast<int32_t>(std::min<size_t>(g_err.size(), static_cast<size_t>(cap - 1)));
}

IM_API int32_t im_overlay_create(int32_t id, int32_t x, int32_t y, int32_t w, int32_t h) {
  int32_t ok = 0;
  run_on_ui([&] {
    if (find_overlay(id)) {
      ok = 1;
      return;
    }
    auto* o = new Overlay();
    o->id = id;
    o->hwnd = CreateWindowExW(WS_EX_LAYERED | WS_EX_TOOLWINDOW | WS_EX_TOPMOST | WS_EX_NOACTIVATE | WS_EX_TRANSPARENT,
                              L"IMOverlay", L"InterviewMate overlay", WS_POPUP, x, y, std::max(w, 160), std::max(h, 48), nullptr,
                              nullptr, g_inst, nullptr);
    if (!o->hwnd) {
      delete o;
      set_error(L"创建浮窗失败");
      return;
    }
    g_overlays[id] = o;
    ok = 1;
  });
  return ok;
}

IM_API void im_overlay_destroy(int32_t id) {
  run_on_ui([&] {
    Overlay* o = find_overlay(id);
    if (!o) return;
    free_dib(o);
    DestroyWindow(o->hwnd);
    g_overlays.erase(id);
    delete o;
  });
}

IM_API void im_overlay_update(int32_t id, const uint8_t* bgra, int32_t w, int32_t h) {
  run_on_ui([&] {
    Overlay* o = find_overlay(id);
    if (o && bgra) present(o, bgra, w, h);
  });
}

IM_API void im_overlay_set_bounds(int32_t id, int32_t x, int32_t y, int32_t w, int32_t h) {
  run_on_ui([&] {
    Overlay* o = find_overlay(id);
    if (o) SetWindowPos(o->hwnd, HWND_TOPMOST, x, y, w, h, SWP_NOACTIVATE);
  });
}

IM_API int32_t im_overlay_get_bounds(int32_t id, int32_t* out) {
  int32_t ok = 0;
  run_on_ui([&] {
    Overlay* o = find_overlay(id);
    if (!o || !out) return;
    RECT r;
    GetWindowRect(o->hwnd, &r);
    out[0] = r.left;
    out[1] = r.top;
    out[2] = r.right - r.left;
    out[3] = r.bottom - r.top;
    out[4] = static_cast<int32_t>(GetDpiForWindow(o->hwnd));
    ok = 1;
  });
  return ok;
}

IM_API void im_overlay_show(int32_t id, int32_t show) {
  run_on_ui([&] {
    Overlay* o = find_overlay(id);
    if (!o) return;
    o->visible = show != 0;
    if (o->visible) {
      ShowWindow(o->hwnd, SW_SHOWNOACTIVATE);
      SetWindowPos(o->hwnd, HWND_TOPMOST, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
    } else {
      ShowWindow(o->hwnd, SW_HIDE);
    }
  });
}

IM_API void im_overlay_set_locked(int32_t id, int32_t locked) {
  run_on_ui([&] {
    Overlay* o = find_overlay(id);
    if (!o) return;
    o->locked = locked != 0;
    apply_locked(o);
  });
}

// 测试用：浮窗中心点能不能被鼠标点到。返回位：1 = 带 WS_EX_TRANSPARENT（鼠标穿透），
// 2 = 屏幕中心点最上层的窗口就是这个浮窗，4 = 浮窗自己的命中测试不是 HTTRANSPARENT，8 = 窗口可见。
IM_API int32_t im_overlay_hittest(int32_t id) {
  int32_t v = -1;
  run_on_ui([&] {
    Overlay* o = find_overlay(id);
    if (!o) return;
    v = 0;
    if (GetWindowLongPtrW(o->hwnd, GWL_EXSTYLE) & WS_EX_TRANSPARENT) v |= 1;
    RECT r;
    GetWindowRect(o->hwnd, &r);
    POINT pt{(r.left + r.right) / 2, (r.top + r.bottom) / 2};
    if (WindowFromPoint(pt) == o->hwnd) v |= 2;
    LRESULT ht = SendMessageW(o->hwnd, WM_NCHITTEST, 0, MAKELPARAM(pt.x, pt.y));
    if (ht != HTTRANSPARENT) v |= 4;
    if (IsWindowVisible(o->hwnd)) v |= 8;
  });
  return v;
}

IM_API int32_t im_overlay_set_exclude(int32_t id, int32_t exclude) {
  int32_t ok = 0;
  run_on_ui([&] {
    Overlay* o = find_overlay(id);
    if (!o) return;
    o->exclude = exclude != 0;
    ok = apply_exclude(o->hwnd, o->exclude) ? 1 : 0;
  });
  return ok;
}

IM_API int32_t im_overlay_get_affinity(int32_t id) {
  int32_t v = -1;
  run_on_ui([&] {
    Overlay* o = find_overlay(id);
    DWORD a = 0;
    if (o && GetWindowDisplayAffinity(o->hwnd, &a)) v = static_cast<int32_t>(a);
  });
  return v;
}

IM_API void im_main_set_exclude(int32_t exclude) {
  HWND h = find_main_window();
  if (h) PostMessageW(h, WM_RUNNER_AFFINITY, exclude ? 1 : 0, 0);
}

IM_API int32_t im_main_get_affinity(void) {
  HWND h = find_main_window();
  DWORD a = 0;
  if (h && GetWindowDisplayAffinity(h, &a)) return static_cast<int32_t>(a);
  return -1;
}

IM_API void im_main_show(int32_t cmd) {
  HWND h = find_main_window();
  if (!h) return;
  if (cmd == 0) {
    ShowWindowAsync(h, SW_HIDE);
  } else if (cmd == 2) {
    ShowWindowAsync(h, SW_MINIMIZE);
  } else {
    ShowWindowAsync(h, IsIconic(h) ? SW_RESTORE : SW_SHOW);
    SetForegroundWindow(h);
  }
}

IM_API void im_main_set_close_to_tray(int32_t on) {
  HWND h = find_main_window();
  if (!h) return;
  if (on) {
    SetPropW(h, L"IM_CLOSE_TO_TRAY", reinterpret_cast<HANDLE>(1));
  } else {
    RemovePropW(h, L"IM_CLOSE_TO_TRAY");
  }
}

IM_API void im_main_close(void) {
  HWND h = find_main_window();
  if (!h) return;
  RemovePropW(h, L"IM_CLOSE_TO_TRAY");
  PostMessageW(h, WM_CLOSE, 0, 0);
}

IM_API int32_t im_main_is_visible(void) {
  HWND h = find_main_window();
  return h && IsWindowVisible(h) && !IsIconic(h) ? 1 : 0;
}

IM_API int32_t im_hotkey_register(int32_t id, uint32_t mods, uint32_t vk) {
  int32_t ok = 0;
  run_on_ui([&] {
    if (RegisterHotKey(g_msgwnd, id, mods | MOD_NOREPEAT, vk)) {
      g_hotkeys.push_back(id);
      ok = 1;
    } else {
      ok = -static_cast<int32_t>(GetLastError());
    }
  });
  return ok;
}

IM_API void im_hotkey_unregister_all(void) {
  run_on_ui([] {
    for (int id : g_hotkeys) UnregisterHotKey(g_msgwnd, id);
    g_hotkeys.clear();
  });
}

IM_API int32_t im_tray_show(const wchar_t* tip) {
  std::wstring t = tip ? tip : L"InterviewMate";
  int32_t ok = 0;
  run_on_ui([&] {
    g_tray_tip = t;
    if (!g_tray_added) tray_apply(NIM_ADD);
    ok = g_tray_added ? 1 : 0;
  });
  return ok;
}

IM_API void im_tray_set_tip(const wchar_t* tip) {
  std::wstring t = tip ? tip : L"";
  run_on_ui([&] {
    g_tray_tip = t;
    if (g_tray_added) tray_apply(NIM_MODIFY);
  });
}

IM_API void im_tray_set_state(int32_t state) {
  run_on_ui([&] {
    if (g_tray_state == state) return;
    g_tray_state = state;
    if (g_tray_added) tray_apply(NIM_MODIFY);
  });
}

IM_API void im_tray_set_menu(const wchar_t* spec) {
  std::wstring s = spec ? spec : L"";
  run_on_ui([&] { g_tray_menu = s; });
}

IM_API void im_tray_balloon(const wchar_t* title, const wchar_t* text) {
  std::wstring a = title ? title : L"", b = text ? text : L"";
  run_on_ui([&] {
    if (!g_tray_added) return;
    NOTIFYICONDATAW nid{};
    nid.cbSize = sizeof(nid);
    nid.hWnd = g_msgwnd;
    nid.uID = TRAY_ID;
    nid.uFlags = NIF_INFO;
    nid.dwInfoFlags = NIIF_INFO;
    wcsncpy_s(nid.szInfoTitle, a.c_str(), _TRUNCATE);
    wcsncpy_s(nid.szInfo, b.c_str(), _TRUNCATE);
    Shell_NotifyIconW(NIM_MODIFY, &nid);
  });
}

IM_API void im_tray_hide(void) {
  run_on_ui([] {
    if (!g_tray_added) return;
    NOTIFYICONDATAW nid{};
    nid.cbSize = sizeof(nid);
    nid.hWnd = g_msgwnd;
    nid.uID = TRAY_ID;
    Shell_NotifyIconW(NIM_DELETE, &nid);
    g_tray_added = false;
  });
}

IM_API void im_input_show(const wchar_t* title, const wchar_t* text) {
  std::wstring a = title ? title : L"", b = text ? text : L"";
  run_on_ui([&] { input_show(a, b); });
}

// 关掉中译英输入框（一键隐藏界面时）。
IM_API void im_input_hide(void) {
  run_on_ui([] { input_close(false); });
}

IM_API void im_input_set_exclude(int32_t exclude) {
  run_on_ui([&] { g_input_exclude = exclude != 0; });
}

IM_API int32_t im_input_text(wchar_t* buf, int32_t cap) {
  std::lock_guard<std::mutex> lk(g_input_mu);
  if (!buf || cap <= 0) return static_cast<int32_t>(g_input_result.size());
  wcsncpy_s(buf, cap, g_input_result.c_str(), _TRUNCATE);
  return static_cast<int32_t>(std::min<size_t>(g_input_result.size(), static_cast<size_t>(cap - 1)));
}

IM_API int32_t im_window_titles(wchar_t* buf, int32_t cap) {
  std::wstring all;
  struct Ctx {
    DWORD pid;
    std::wstring* out;
  } ctx{GetCurrentProcessId(), &all};
  EnumWindows(
      [](HWND h, LPARAM lp) -> BOOL {
        auto* c = reinterpret_cast<Ctx*>(lp);
        if (!IsWindowVisible(h)) return TRUE;
        DWORD pid = 0;
        GetWindowThreadProcessId(h, &pid);
        if (pid == c->pid) return TRUE;
        int n = GetWindowTextLengthW(h);
        if (n <= 0) return TRUE;
        std::wstring t(static_cast<size_t>(n) + 1, L'\0');
        GetWindowTextW(h, &t[0], n + 1);
        t.resize(wcslen(t.c_str()));
        if (t.empty()) return TRUE;
        c->out->append(t);
        c->out->push_back(L'\n');
        return TRUE;
      },
      reinterpret_cast<LPARAM>(&ctx));
  if (!buf || cap <= 0) return static_cast<int32_t>(all.size());
  wcsncpy_s(buf, cap, all.c_str(), _TRUNCATE);
  return static_cast<int32_t>(std::min<size_t>(all.size(), static_cast<size_t>(cap - 1)));
}

IM_API int32_t im_monitors(int32_t* out, int32_t max) {
  struct Ctx {
    int32_t* out;
    int32_t max;
    int32_t n;
  } ctx{out, max, 0};
  EnumDisplayMonitors(
      nullptr, nullptr,
      [](HMONITOR m, HDC, LPRECT, LPARAM lp) -> BOOL {
        auto* c = reinterpret_cast<Ctx*>(lp);
        if (c->n >= c->max) return FALSE;
        MONITORINFO mi{sizeof(mi)};
        GetMonitorInfoW(m, &mi);
        UINT dx = 96, dy = 96;
        GetDpiForMonitor(m, MDT_EFFECTIVE_DPI, &dx, &dy);
        int32_t* p = c->out + c->n * 6;
        p[0] = mi.rcWork.left;
        p[1] = mi.rcWork.top;
        p[2] = mi.rcWork.right - mi.rcWork.left;
        p[3] = mi.rcWork.bottom - mi.rcWork.top;
        p[4] = static_cast<int32_t>(dx);
        p[5] = (mi.dwFlags & MONITORINFOF_PRIMARY) ? 1 : 0;
        c->n++;
        return TRUE;
      },
      reinterpret_cast<LPARAM>(&ctx));
  return ctx.n;
}

IM_API int32_t im_capture_rect(int32_t x, int32_t y, int32_t w, int32_t h, uint8_t* out) {
  if (w <= 0 || h <= 0 || !out) return 0;
  HDC screen = GetDC(nullptr);
  HDC mem = CreateCompatibleDC(screen);
  BITMAPINFO bi{};
  bi.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
  bi.bmiHeader.biWidth = w;
  bi.bmiHeader.biHeight = -h;
  bi.bmiHeader.biPlanes = 1;
  bi.bmiHeader.biBitCount = 32;
  bi.bmiHeader.biCompression = BI_RGB;
  void* bits = nullptr;
  HBITMAP bmp = CreateDIBSection(screen, &bi, DIB_RGB_COLORS, &bits, nullptr, 0);
  int ok = 0;
  if (bmp) {
    HGDIOBJ old = SelectObject(mem, bmp);
    ok = BitBlt(mem, 0, 0, w, h, screen, x, y, SRCCOPY | CAPTUREBLT) ? 1 : 0;
    GdiFlush();
    if (ok) {
      // 屏幕截图没有透明度通道，统一设为不透明
      const size_t n = static_cast<size_t>(w) * h;
      uint32_t* src_px = static_cast<uint32_t*>(bits);
      uint32_t* dst_px = reinterpret_cast<uint32_t*>(out);
      for (size_t i = 0; i < n; i++) dst_px[i] = src_px[i] | 0xFF000000u;
    }
    SelectObject(mem, old);
    DeleteObject(bmp);
  }
  DeleteDC(mem);
  ReleaseDC(nullptr, screen);
  return ok;
}

IM_API void im_runner_event(int32_t what) {
  if (what == 1) emit(IM_EV_CLOSE, 0, 0);
}

// ---------------------------------------------------------------- 自定义链接 interviewmate://
static std::mutex g_link_mu;
static std::deque<std::wstring> g_links;

IM_API int32_t im_register_scheme(const wchar_t* scheme, const wchar_t* name, const wchar_t* command) {
  if (!scheme || !name || !command) return 0;
  const std::wstring base = std::wstring(L"Software\\Classes\\") + scheme;
  auto set = [](const std::wstring& key, const wchar_t* value, const std::wstring& data) {
    return RegSetKeyValueW(HKEY_CURRENT_USER, key.c_str(), value, REG_SZ, data.c_str(),
                           static_cast<DWORD>((data.size() + 1) * sizeof(wchar_t))) == ERROR_SUCCESS;
  };
  const bool ok = set(base, nullptr, std::wstring(L"URL:") + name + L" Protocol") &&
                  set(base, L"URL Protocol", L"") &&
                  set(base + L"\\shell\\open\\command", nullptr, command);
  return ok ? 1 : 0;
}

IM_API void im_runner_link(const wchar_t* link) {
  if (!link || !*link) return;
  {
    std::lock_guard<std::mutex> lk(g_link_mu);
    g_links.emplace_back(link);
    while (g_links.size() > 20) g_links.pop_front();
  }
  emit(IM_EV_LINK, 0, 0);
}

// 取一个链接：返回长度；没有时返回 -1。
IM_API int32_t im_take_link(wchar_t* buf, int32_t cap) {
  std::lock_guard<std::mutex> lk(g_link_mu);
  if (g_links.empty() || !buf || cap <= 0) return -1;
  const std::wstring v = g_links.front();
  g_links.pop_front();
  wcsncpy_s(buf, cap, v.c_str(), _TRUNCATE);
  return static_cast<int32_t>(std::min<size_t>(v.size(), static_cast<size_t>(cap - 1)));
}

}  // extern "C"
