// 声音采集：系统声音（WASAPI 环回，会议软件里对方的声音）和麦克风，统一转成 16 kHz 单声道 float。
// Dart 每 50 毫秒左右调用 im_audio_read 取走数据；没人说话时环回没有数据，由 Dart 按时间补静音。
#ifndef NOMINMAX
#define NOMINMAX
#endif
#define MA_NO_ENCODING
#define MA_NO_DECODING
#define MA_NO_GENERATION
#define MA_NO_RESOURCE_MANAGER
#define MA_NO_NODE_GRAPH
#define MA_NO_ENGINE
#define MA_ENABLE_ONLY_SPECIFIC_BACKENDS
#define MA_ENABLE_WASAPI
#define MINIAUDIO_IMPLEMENTATION
#include "miniaudio.h"

#include <windows.h>

#include <algorithm>
#include <cmath>
#include <cstring>
#include <mutex>
#include <string>
#include <vector>

#include "im_native.h"

void im_audio_emit(int ch);

namespace {

const int kChannels = 2;
const int kRate = 16000;
const size_t kCap = kRate * 60;  // 每路最多缓存 60 秒

struct Capture {
  ma_device device{};
  bool running = false;
  std::mutex mu;
  std::vector<float> ring = std::vector<float>(kCap);
  size_t head = 0;  // 读位置
  size_t size = 0;  // 未读样本数
  float peak = 0;
  int ch = 0;
};

ma_context g_ctx;
bool g_ctx_ok = false;
std::mutex g_ctx_mu;
Capture g_caps[kChannels];

std::wstring utf8_to_w(const char* s) {
  int n = MultiByteToWideChar(CP_UTF8, 0, s, -1, nullptr, 0);
  if (n <= 0) return L"";
  std::wstring w(static_cast<size_t>(n), L'\0');
  MultiByteToWideChar(CP_UTF8, 0, s, -1, &w[0], n);
  w.resize(static_cast<size_t>(n - 1));
  return w;
}

bool ensure_context() {
  std::lock_guard<std::mutex> lk(g_ctx_mu);
  if (g_ctx_ok) return true;
  ma_backend backends[] = {ma_backend_wasapi};
  if (ma_context_init(backends, 1, nullptr, &g_ctx) != MA_SUCCESS) return false;
  g_ctx_ok = true;
  return true;
}

void on_data(ma_device* dev, void* out, const void* in, ma_uint32 frames) {
  (void)out;
  auto* c = static_cast<Capture*>(dev->pUserData);
  if (!in || frames == 0) return;
  const float* x = static_cast<const float*>(in);
  float pk = 0;
  for (ma_uint32 i = 0; i < frames; i++) pk = std::max(pk, std::fabs(x[i]));
  std::lock_guard<std::mutex> lk(c->mu);
  c->peak = std::max(c->peak * 0.9f, pk);
  for (ma_uint32 i = 0; i < frames; i++) {
    size_t tail = (c->head + c->size) % kCap;
    c->ring[tail] = x[i];
    if (c->size < kCap) {
      c->size++;
    } else {
      c->head = (c->head + 1) % kCap;  // 满了丢最旧的
    }
  }
}

void on_notify(const ma_device_notification* n) {
  auto* c = static_cast<Capture*>(n->pDevice->pUserData);
  if (n->type == ma_device_notification_type_stopped && c->running) {
    // 设备被拔出或停止：通知 Dart，由 Dart 稍后重新打开
    im_audio_emit(c->ch);
  }
}

bool find_device(ma_device_type kind, const std::wstring& name, ma_device_id* out) {
  if (name.empty() || name == L"default") return false;
  ma_device_info* play = nullptr;
  ma_device_info* cap = nullptr;
  ma_uint32 np = 0, nc = 0;
  if (ma_context_get_devices(&g_ctx, &play, &np, &cap, &nc) != MA_SUCCESS) return false;
  ma_device_info* list = kind == ma_device_type_capture ? cap : play;
  ma_uint32 n = kind == ma_device_type_capture ? nc : np;
  for (ma_uint32 i = 0; i < n; i++) {
    std::wstring w = utf8_to_w(list[i].name);
    if (w == name || w.find(name) != std::wstring::npos) {
      *out = list[i].id;
      return true;
    }
  }
  return false;
}

}  // namespace

static im_event_cb g_audio_cb = nullptr;

void im_audio_emit(int ch) {
  if (g_audio_cb) g_audio_cb(IM_EV_AUDIO, ch, 1);
}

extern "C" {

IM_API void im_audio_set_callback(im_event_cb cb) { g_audio_cb = cb; }

IM_API int32_t im_audio_devices(int32_t kind, wchar_t* buf, int32_t cap) {
  if (!ensure_context()) return -1;
  ma_device_info* play = nullptr;
  ma_device_info* capt = nullptr;
  ma_uint32 np = 0, nc = 0;
  if (ma_context_get_devices(&g_ctx, &play, &np, &capt, &nc) != MA_SUCCESS) return -1;
  ma_device_info* list = kind == 1 ? capt : play;
  ma_uint32 n = kind == 1 ? nc : np;
  std::wstring all;
  for (ma_uint32 i = 0; i < n; i++) {
    all += utf8_to_w(list[i].name);
    all += L"\t";
    all += list[i].isDefault ? L"1" : L"0";
    all += L"\n";
  }
  if (!buf || cap <= 0) return static_cast<int32_t>(all.size());
  wcsncpy_s(buf, cap, all.c_str(), _TRUNCATE);
  return static_cast<int32_t>(std::min<size_t>(all.size(), static_cast<size_t>(cap - 1)));
}

IM_API int32_t im_audio_start(int32_t ch, int32_t kind, const wchar_t* device) {
  if (ch < 0 || ch >= kChannels) return 0;
  if (!ensure_context()) return -1;
  Capture& c = g_caps[ch];
  if (c.running) {
    c.running = false;
    ma_device_uninit(&c.device);
  }
  {
    std::lock_guard<std::mutex> lk(c.mu);
    c.head = c.size = 0;
    c.peak = 0;
  }
  c.ch = ch;
  const ma_device_type type = kind == 0 ? ma_device_type_loopback : ma_device_type_capture;
  ma_device_config cfg = ma_device_config_init(type);
  cfg.capture.format = ma_format_f32;
  cfg.capture.channels = 1;
  cfg.sampleRate = kRate;
  cfg.dataCallback = on_data;
  cfg.notificationCallback = on_notify;
  cfg.pUserData = &c;
  cfg.periodSizeInMilliseconds = 20;
  ma_device_id id;
  std::wstring name = device ? device : L"";
  // 环回录的是“播放设备”
  if (find_device(kind == 0 ? ma_device_type_playback : ma_device_type_capture, name, &id)) cfg.capture.pDeviceID = &id;
  if (ma_device_init(&g_ctx, &cfg, &c.device) != MA_SUCCESS) return -2;
  if (ma_device_start(&c.device) != MA_SUCCESS) {
    ma_device_uninit(&c.device);
    return -3;
  }
  c.running = true;
  return 1;
}

IM_API int32_t im_audio_read(int32_t ch, float* out, int32_t max) {
  if (ch < 0 || ch >= kChannels || !out || max <= 0) return 0;
  Capture& c = g_caps[ch];
  std::lock_guard<std::mutex> lk(c.mu);
  size_t n = std::min(c.size, static_cast<size_t>(max));
  for (size_t i = 0; i < n; i++) out[i] = c.ring[(c.head + i) % kCap];
  c.head = (c.head + n) % kCap;
  c.size -= n;
  return static_cast<int32_t>(n);
}

IM_API void im_audio_stop(int32_t ch) {
  if (ch < 0 || ch >= kChannels) return;
  Capture& c = g_caps[ch];
  if (!c.running) return;
  c.running = false;
  ma_device_uninit(&c.device);
}

IM_API float im_audio_peak(int32_t ch) {
  if (ch < 0 || ch >= kChannels) return 0;
  Capture& c = g_caps[ch];
  std::lock_guard<std::mutex> lk(c.mu);
  return c.peak;
}

}  // extern "C"
