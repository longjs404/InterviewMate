// InterviewMate 的 Windows 原生部分：浮窗（分层窗口）、全局快捷键、托盘、输入框、共享屏幕隐藏、系统声音录制。
// Dart 通过 FFI 调用；事件通过回调 im_event_cb(kind, a, b) 异步通知 Dart。
#pragma once
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define IM_API __declspec(dllexport)

// 事件类型
enum {
  IM_EV_HOTKEY = 1,          // a = 快捷键 id
  IM_EV_TRAY_MENU = 2,       // a = 菜单项 id
  IM_EV_TRAY_CLICK = 3,      // a = 1 单击，2 双击
  IM_EV_OVERLAY_MOVED = 4,   // a = 浮窗 id（拖动或改大小结束）
  IM_EV_OVERLAY_SIZED = 5,   // a = 浮窗 id，b = 宽 | (高 << 16)（改大小过程中）
  IM_EV_INPUT = 6,           // a = 1 确定，0 取消
  IM_EV_AUDIO = 7,           // a = 通道，b = 1 设备停止
  IM_EV_CLOSE = 8,           // 主窗口点了关闭（已隐藏到托盘）
  IM_EV_DISPLAY = 9,         // 显示器或缩放变化
  IM_EV_LINK = 10,           // 收到 interviewmate:// 链接（第二次启动时转来），用 im_take_link 取
};

typedef void (*im_event_cb)(int32_t kind, int32_t a, int32_t b);

IM_API int32_t im_init(im_event_cb cb);
IM_API void im_shutdown(void);
IM_API int32_t im_last_error(wchar_t* buf, int32_t cap);

// 浮窗：分层窗口，像素由 Dart 画好（预乘透明度的 RGBA，自上而下；原生这边转成 BGRA）
IM_API int32_t im_overlay_create(int32_t id, int32_t x, int32_t y, int32_t w, int32_t h);
IM_API void im_overlay_destroy(int32_t id);
IM_API void im_overlay_update(int32_t id, const uint8_t* bgra, int32_t w, int32_t h);
IM_API void im_overlay_set_bounds(int32_t id, int32_t x, int32_t y, int32_t w, int32_t h);
IM_API int32_t im_overlay_get_bounds(int32_t id, int32_t* out);  // x, y, w, h, dpi
IM_API void im_overlay_show(int32_t id, int32_t show);
IM_API void im_overlay_set_locked(int32_t id, int32_t locked);
IM_API int32_t im_overlay_set_exclude(int32_t id, int32_t exclude);
IM_API int32_t im_overlay_get_affinity(int32_t id);

// 主窗口（Flutter）
IM_API void im_main_set_exclude(int32_t exclude);
IM_API int32_t im_main_get_affinity(void);
IM_API void im_main_show(int32_t cmd);  // 0 隐藏，1 显示并置前，2 最小化
IM_API void im_main_set_close_to_tray(int32_t on);
IM_API int32_t im_main_is_visible(void);
IM_API void im_main_close(void);  // 真正退出

// 全局快捷键
IM_API int32_t im_hotkey_register(int32_t id, uint32_t mods, uint32_t vk);
IM_API void im_hotkey_unregister_all(void);

// 托盘
IM_API int32_t im_tray_show(const wchar_t* tip);
IM_API void im_tray_set_tip(const wchar_t* tip);
IM_API void im_tray_set_state(int32_t state);  // 0 空闲 1 运行 2 出错 3 模拟面试
IM_API void im_tray_set_menu(const wchar_t* spec);  // 每行 "id\tflags\t文字"，flags: 1 勾选 2 禁用 4 分隔线
IM_API void im_tray_balloon(const wchar_t* title, const wchar_t* text);
IM_API void im_tray_hide(void);

// 输入框（中译英）
IM_API void im_input_show(const wchar_t* title, const wchar_t* text);
IM_API int32_t im_input_text(wchar_t* buf, int32_t cap);
IM_API void im_input_set_exclude(int32_t exclude);

// 其他
IM_API int32_t im_window_titles(wchar_t* buf, int32_t cap);
IM_API int32_t im_monitors(int32_t* out, int32_t max);  // 每个显示器 6 个数：x, y, w, h（工作区）, dpi, 是否主显示器
IM_API int32_t im_capture_rect(int32_t x, int32_t y, int32_t w, int32_t h, uint8_t* out);
IM_API void im_runner_event(int32_t what);

// 声音：kind 0 系统声音（环回），1 麦克风；输出 16 kHz 单声道 float
IM_API int32_t im_audio_devices(int32_t kind, wchar_t* buf, int32_t cap);
IM_API int32_t im_audio_start(int32_t ch, int32_t kind, const wchar_t* device);
IM_API int32_t im_audio_read(int32_t ch, float* out, int32_t max);
IM_API void im_audio_stop(int32_t ch);
IM_API float im_audio_peak(int32_t ch);
IM_API void im_audio_set_callback(im_event_cb cb);

// 自定义链接：在当前用户下登记 interviewmate://；运行中的程序收到第二次启动转来的链接
IM_API int32_t im_register_scheme(const wchar_t* scheme, const wchar_t* name, const wchar_t* command);
IM_API void im_runner_link(const wchar_t* link);
IM_API int32_t im_take_link(wchar_t* buf, int32_t cap);

#ifdef __cplusplus
}
#endif
