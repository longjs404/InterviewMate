#include "flutter_window.h"

#include <optional>
#include <string>

#include "flutter/generated_plugin_registrant.h"

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  switch (message) {
    case WM_CLOSE:
      // 设置了“关闭时最小化到托盘”：隐藏窗口，告诉 Dart（im_native.dll）
      if (::GetPropW(hwnd, L"IM_CLOSE_TO_TRAY") != nullptr) {
        ::ShowWindow(hwnd, SW_HIDE);
        HMODULE native = ::GetModuleHandleW(L"im_native.dll");
        if (native != nullptr) {
          using RunnerEvent = void (*)(int32_t);
          auto fn = reinterpret_cast<RunnerEvent>(::GetProcAddress(native, "im_runner_event"));
          if (fn != nullptr) fn(1);
        }
        return 0;
      }
      break;
    case WM_COPYDATA: {
      // 第二次启动转来的 interviewmate:// 链接，交给 im_native.dll 转给 Dart
      auto* cds = reinterpret_cast<COPYDATASTRUCT*>(lparam);
      if (cds != nullptr && cds->dwData == 0x494D4C4B && cds->lpData != nullptr && cds->cbData >= sizeof(wchar_t)) {
        std::wstring link(static_cast<const wchar_t*>(cds->lpData), cds->cbData / sizeof(wchar_t));
        while (!link.empty() && link.back() == L'\0') link.pop_back();
        HMODULE native = ::GetModuleHandleW(L"im_native.dll");
        if (native != nullptr) {
          using RunnerLink = void (*)(const wchar_t*);
          auto fn = reinterpret_cast<RunnerLink>(::GetProcAddress(native, "im_runner_link"));
          if (fn != nullptr) fn(link.c_str());
        }
        return TRUE;
      }
      break;
    }
    case WM_APP + 0x101:
      // 共享屏幕时隐藏控制面板（im_native.dll 发来，在窗口所属线程里设置）
      ::SetWindowDisplayAffinity(hwnd, wparam != 0 ? 0x00000011 : WDA_NONE);
      return 0;
  }
  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
