// This file is a part of media_kit
// (https://github.com/media-kit/media-kit).
//
// Copyright © 2021 & onwards, Hitesh Kumar Saini <saini123hitesh@gmail.com>.
// All rights reserved.
// Use of this source code is governed by MIT license that can be found in the
// LICENSE file.

#include "fullscreen_utils.h"

#include <algorithm>
#include <atomic>
#include <cmath>
#include <dwmapi.h>
#include <memory>
#include <vector>
#include <cstdio>

namespace {
LONGLONG Counter() {
  LARGE_INTEGER value{};
  ::QueryPerformanceCounter(&value);
  return value.QuadPart;
}

LONGLONG Frequency() {
  LARGE_INTEGER value{};
  ::QueryPerformanceFrequency(&value);
  return value.QuadPart;
}

const LONGLONG frequency = Frequency();
RECT last_rect{};
LONGLONG last_tick = 0;
LONGLONG max_gap = 0;
unsigned int frames = 0;
WPARAM generation = 0;
std::vector<LONGLONG> gaps;
std::string report;
FullscreenUtils::FrameRequest request_frame;
bool target_ready = false;
bool target_resized = false;
bool waiting_for_frame = false;
bool fallback = false;
LONGLONG wait_started = 0;

// 过渡窗不接收焦点或输入。只缩放 DWM 预览，Flutter 窗口保持在较小的一端。
LRESULT CALLBACK PreviewProc(HWND hwnd, UINT msg, WPARAM w, LPARAM l) {
  if (msg == WM_NCHITTEST) return HTTRANSPARENT;
  if (msg == WM_MOUSEACTIVATE) return MA_NOACTIVATE;
  return ::DefWindowProcW(hwnd, msg, w, l);
}

struct LivePreview {
  HWND host = nullptr;
  HTHUMBNAIL thumbnail = nullptr;

  void Reset() {
    if (thumbnail) ::DwmUnregisterThumbnail(thumbnail);
    thumbnail = nullptr;
    if (host && ::IsWindow(host)) ::DestroyWindow(host);
    host = nullptr;
  }

  bool Update(const RECT& bounds) {
    const LONG width = bounds.right - bounds.left;
    const LONG height = bounds.bottom - bounds.top;
    SIZE source{};
    if (!thumbnail || width <= 0 || height <= 0 ||
        FAILED(::DwmQueryThumbnailSourceSize(thumbnail, &source)) ||
        source.cx <= 0 || source.cy <= 0) return false;
    const double scale = std::min(static_cast<double>(width) / source.cx,
                                  static_cast<double>(height) / source.cy);
    const LONG w = std::lround(source.cx * scale);
    const LONG h = std::lround(source.cy * scale);
    const LONG x = (width - w) / 2, y = (height - h) / 2;
    DWM_THUMBNAIL_PROPERTIES props{};
    props.dwFlags = DWM_TNP_VISIBLE | DWM_TNP_RECTDESTINATION | DWM_TNP_OPACITY;
    props.fVisible = TRUE;
    props.opacity = 255;
    props.rcDestination = {x, y, x + w, y + h};
    if (FAILED(::DwmUpdateThumbnailProperties(thumbnail, &props))) return false;
    return ::SetWindowPos(host, nullptr, bounds.left, bounds.top, width, height,
                          SWP_NOACTIVATE | SWP_NOOWNERZORDER | SWP_NOZORDER |
                          SWP_NOCOPYBITS) != FALSE;
  }

  bool Begin(HWND owner, const RECT& start, const RECT& end) {
    BOOL enabled = FALSE;
    if (!::IsWindowVisible(owner) || ::IsIconic(owner) ||
        FAILED(::DwmIsCompositionEnabled(&enabled)) || !enabled) return false;
    // 跨屏或超出目标屏的窗口无法被过渡窗完整覆盖，沿用原动画。
    const bool entering = start.right - start.left <= end.right - end.left;
    const RECT& smaller = entering ? start : end;
    const RECT& larger = entering ? end : start;
    if (smaller.left < larger.left - 16 || smaller.top < larger.top - 16 ||
        smaller.right > larger.right + 16 || smaller.bottom > larger.bottom + 16) return false;
    const auto instance = ::GetModuleHandleW(nullptr);
    WNDCLASSW wc{};
    wc.lpfnWndProc = PreviewProc;
    wc.hInstance = instance;
    wc.hbrBackground = static_cast<HBRUSH>(::GetStockObject(BLACK_BRUSH));
    wc.lpszClassName = L"KanYingYinLiveFullscreenPreview";
    if (!::RegisterClassW(&wc) && ::GetLastError() != ERROR_CLASS_ALREADY_EXISTS) return false;
    host = ::CreateWindowExW(WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE | WS_EX_TRANSPARENT,
                             wc.lpszClassName, L"", WS_POPUP, start.left, start.top,
                             start.right - start.left, start.bottom - start.top,
                             owner, nullptr, instance, nullptr);
    if (!host || FAILED(::DwmRegisterThumbnail(host, owner, &thumbnail)) ||
        !Update(start)) {
      Reset();
      return false;
    }
    ::ShowWindow(host, SW_SHOWNOACTIVATE);
    return true;
  }
};
LivePreview preview;

struct FrameClock {
  HWND window;
  WPARAM id;
  LONGLONG period;
  LONGLONG phase;
  LONGLONG deadline;
  std::atomic_bool pending{false};
  std::atomic_bool stopped{false};
};

std::shared_ptr<FrameClock> active_clock;

// 多屏时以窗口所在屏幕为准。合成器与该屏刷新率相符时，沿用垂直消隐相位。
void ConfigureClock(FrameClock* clock) {
  MONITORINFOEXW monitor{};
  monitor.cbSize = sizeof(monitor);
  DEVMODEW mode{};
  mode.dmSize = sizeof(mode);
  if (::GetMonitorInfoW(::MonitorFromWindow(clock->window,
                                           MONITOR_DEFAULTTONEAREST),
                        &monitor) &&
      ::EnumDisplaySettingsW(monitor.szDevice, ENUM_CURRENT_SETTINGS, &mode) &&
      mode.dmDisplayFrequency >= 24 && mode.dmDisplayFrequency <= 500) {
    clock->period = frequency / mode.dmDisplayFrequency;
  }
  DWM_TIMING_INFO timing{};
  timing.cbSize = sizeof(timing);
  if (SUCCEEDED(::DwmGetCompositionTimingInfo(nullptr, &timing))) {
    const auto period = static_cast<LONGLONG>(timing.qpcRefreshPeriod);
    if (period >= frequency / 500 && period <= frequency / 24 &&
        (clock->period == 0 ||
         std::abs(period - clock->period) < clock->period / 20)) {
      clock->period = period;
      clock->phase = static_cast<LONGLONG>(timing.qpcVBlank);
    }
  }
  if (!clock->period) clock->period = frequency / 60;
}

// 等待只在线程池内进行。主线程忙时仅保留一个消息，过期帧直接跳过。
DWORD WINAPI RunClock(void* data) {
  std::unique_ptr<std::shared_ptr<FrameClock>> owner(
      static_cast<std::shared_ptr<FrameClock>*>(data));
  const auto& clock = *owner;
  const auto timer = ::CreateWaitableTimerExW(
      nullptr, nullptr, CREATE_WAITABLE_TIMER_HIGH_RESOLUTION,
      TIMER_MODIFY_STATE | SYNCHRONIZE);
  if (!timer) return 0;
  while (!clock->stopped.load()) {
    const auto now = Counter();
    if (now >= clock->deadline) break;
    const auto delta = clock->period -
        ((now - clock->phase) % clock->period + clock->period) % clock->period;
    LARGE_INTEGER due{};
    due.QuadPart = -std::max<LONGLONG>(
        1, std::min(delta, clock->deadline - now) * 10000000 / frequency);
    if (!::SetWaitableTimer(timer, &due, 0, nullptr, nullptr, FALSE) ||
        ::WaitForSingleObject(timer, 100) != WAIT_OBJECT_0) break;
    if (!clock->stopped.load() && !clock->pending.exchange(true) &&
        !::PostMessage(clock->window, FullscreenUtils::kFrameMessage,
                       clock->id, 0)) break;
  }
  ::CloseHandle(timer);
  return 0;
}
}  // namespace

void FullscreenUtils::EnterNativeFullscreen(HWND window, Completion completion, FrameRequest redraw) {
  if (transition_active_) {
    DeferTransition([window, completion = std::move(completion), redraw = std::move(redraw)]() mutable {
      EnterNativeFullscreen(window, std::move(completion), std::move(redraw));
    });
    return;
  }
  if (fullscreen_) {
    if (completion) {
      completion();
    }
    return;
  }
  fullscreen_ = true;

  // The primary idea here is to revolve around |WS_OVERLAPPEDWINDOW| &
  // detect/set fullscreen based on it. In the window procedure, this is
  // separately handled. If there is no |WS_OVERLAPPEDWINDOW| style on the
  // window i.e. in fullscreen, then no area is left for |WM_NCHITTEST|,
  // accordingly client area is also expanded to fill whole monitor using
  // |WM_NCCALCSIZE|.

  auto style = ::GetWindowLongPtr(window, GWL_STYLE);
  if (style & WS_OVERLAPPEDWINDOW) {
    auto monitor = MONITORINFO{};
    monitor.cbSize = sizeof(MONITORINFO);
    // 保存实际屏幕坐标，兼容最大化和任务栏不在屏幕底部的情况。
    ::GetWindowRect(window, &rect_before_fullscreen_);
    style_before_fullscreen_ = style;
    ::GetMonitorInfo(::MonitorFromWindow(window, MONITOR_DEFAULTTONEAREST),
                     &monitor);
    ::SetWindowLongPtr(window, GWL_STYLE, style & ~WS_OVERLAPPEDWINDOW);
    auto start = RECT{};
    ::GetWindowRect(window, &start);
    const auto end = RECT{monitor.rcMonitor.left, monitor.rcMonitor.top,
                          monitor.rcMonitor.right, monitor.rcMonitor.bottom};
    StartTransition(window, start, end, std::move(completion), std::move(redraw));
  } else if (completion) {
    completion();
  }
}

void FullscreenUtils::ExitNativeFullscreen(HWND window, Completion completion, FrameRequest redraw) {
  if (transition_active_) {
    DeferTransition([window, completion = std::move(completion), redraw = std::move(redraw)]() mutable {
      ExitNativeFullscreen(window, std::move(completion), std::move(redraw));
    });
    return;
  }
  if (!fullscreen_) {
    if (completion) {
      completion();
    }
    return;
  }
  fullscreen_ = false;

  auto style = ::GetWindowLongPtr(window, GWL_STYLE);
  if (!(style & WS_OVERLAPPEDWINDOW)) {
    auto start = RECT{};
    ::GetWindowRect(window, &start);
    ::SetWindowLongPtr(window, GWL_STYLE, style_before_fullscreen_);
    StartTransition(window, start, rect_before_fullscreen_,
                    std::move(completion), std::move(redraw));
  } else if (completion) {
    completion();
  }
}

void FullscreenUtils::DeferTransition(Completion next) {
  auto previous = std::move(transition_completion_);
  transition_completion_ =
      [previous = std::move(previous), next = std::move(next)]() mutable {
        if (previous) {
          previous();
        }
        next();
      };
}

void FullscreenUtils::StartTransition(HWND window, const RECT& start,
                                      const RECT& end,
                                      Completion completion, FrameRequest redraw) {
  transition_active_ = true;
  transition_window_ = window;
  transition_start_ = start;
  transition_end_ = end;
  last_rect = start;
  frames = 0;
  max_gap = 0;
  gaps.clear();
  request_frame = std::move(redraw);
  waiting_for_frame = target_ready = target_resized = false;
  fallback = request_frame && !preview.Begin(window, start, end);
  active_clock = std::make_shared<FrameClock>();
  active_clock->window = window;
  active_clock->id = ++generation;
  // 退出时先将真实窗口缩到目标大小。进入时等预览铺满屏幕再放大真实窗口。
  if (preview.host && !fullscreen_ && !ResizeTarget()) {
    preview.Reset();
    fallback = true;
  }
  if (!preview.host) {
    ::SetWindowPos(window, nullptr, start.left, start.top, start.right - start.left,
                   start.bottom - start.top, SWP_NOACTIVATE | SWP_NOOWNERZORDER |
                   SWP_NOZORDER | SWP_FRAMECHANGED);
  }
  active_clock->period = 0;
  active_clock->phase = Counter();
  ConfigureClock(active_clock.get());
  transition_started_at_ = last_tick = Counter();
  active_clock->deadline =
      transition_started_at_ + frequency * kTransitionDurationMs / 1000;
  transition_completion_ = std::move(completion);
  // 消息定时器仅在高精度时钟不可用或停止送帧时兜底。
  if (::SetTimer(window, kTransitionTimerId, 24, TransitionTimerProc) == 0) {
    FinishTransition();
    return;
  }
  auto* task = new std::shared_ptr<FrameClock>(active_clock);
  if (!::QueueUserWorkItem(RunClock, task, WT_EXECUTEDEFAULT)) {
    delete task;
  }
}

void FullscreenUtils::OnFrame(HWND window, WPARAM id) {
  if (!active_clock || id != active_clock->id || window != transition_window_) return;
  active_clock->pending = false;
  TransitionTimerProc(window, kFrameMessage, kTransitionTimerId, 0);
}

void FullscreenUtils::OnWindowDestroyed(HWND window) {
  if (window != transition_window_ || !active_clock) return;
  active_clock->stopped = true;
  active_clock.reset();
  ::KillTimer(window, kTransitionTimerId);
  preview.Reset();
  request_frame = {};
  waiting_for_frame = false;
  transition_completion_ = {};
  transition_window_ = nullptr;
  transition_active_ = false;
  fullscreen_ = false;
}

const std::string& FullscreenUtils::LastReport() { return report; }

bool FullscreenUtils::ResizeTarget() {
  const auto window = transition_window_;
  const auto& end = transition_end_;
  if (!::SetWindowPos(window, nullptr, end.left, end.top, end.right - end.left,
                      end.bottom - end.top, SWP_NOACTIVATE | SWP_NOOWNERZORDER |
                      SWP_NOZORDER | SWP_FRAMECHANGED)) return false;
  target_resized = true;
  const auto id = generation;
  request_frame([window, id] {
    // 回调只投递消息，避免在 Flutter 清理回调时直接开始下一次切换。
    ::PostMessage(window, FullscreenUtils::kFrameReadyMessage, id, 0);
  });
  return true;
}

void FullscreenUtils::OnFrameReady(HWND window, WPARAM id) {
  if (!transition_active_ || window != transition_window_ ||
      generation != id || !preview.host) return;
  target_ready = true;
  if (waiting_for_frame) CompleteTransition();
}

void FullscreenUtils::FinishTransition() {
  if (!transition_active_ || waiting_for_frame) return;
  active_clock->stopped = true;
  if (preview.host) {
    if (!preview.Update(transition_end_) || (!target_resized && !ResizeTarget())) {
      fallback = true;
      preview.Reset();
    } else if (!target_ready) {
      waiting_for_frame = true;
      wait_started = Counter();
      // 首帧没有到达也必须释放过渡窗，避免关闭、设备重置时遮住播放器。
      if (::SetTimer(transition_window_, kTransitionTimerId, 24, TransitionTimerProc)) return;
    }
  }
  CompleteTransition();
}

void FullscreenUtils::CompleteTransition() {
  ::KillTimer(transition_window_, kTransitionTimerId);
  active_clock.reset();
  if (!target_resized && (!::EqualRect(&last_rect, &transition_end_) || fallback)) {
    ::SetWindowPos(transition_window_, nullptr, transition_end_.left,
                   transition_end_.top, transition_end_.right - transition_end_.left,
                   transition_end_.bottom - transition_end_.top,
                   SWP_NOACTIVATE | SWP_NOOWNERZORDER | SWP_NOZORDER | SWP_FRAMECHANGED);
  }
  std::sort(gaps.begin(), gaps.end());
  const auto p95 = gaps.empty() ? 0 : gaps[(95 * gaps.size() - 1) / 100];
  char text[320]{};
  sprintf_s(text, "Fullscreen %s · 动画调度 %u 次 · P95 %.1f ms · 最长 %.1f ms · 总耗时 %.1f ms%s",
            preview.host ? "实时过渡" : (fallback ? "原动画（已回退）" : "原动画"),
            frames, p95 * 1000.0 / frequency, max_gap * 1000.0 / frequency,
            (Counter() - transition_started_at_) * 1000.0 / frequency,
            preview.host && !target_ready ? " · 首帧等待超时" : "");
  report = text;
  preview.Reset();
  request_frame = {};
  waiting_for_frame = false;
  transition_active_ = false;
  auto completion = std::move(transition_completion_);
  transition_window_ = nullptr;
  if (completion) completion();
}

void CALLBACK FullscreenUtils::TransitionTimerProc(HWND window, UINT message,
                                                   UINT_PTR timer_id,
                                                   DWORD tick) {
  if (timer_id != kTransitionTimerId || !transition_active_ ||
      window != transition_window_) {
    return;
  }
  const auto now = Counter();
  if (waiting_for_frame) {
    if (now - wait_started >= frequency / 4) CompleteTransition();
    return;
  }
  if (!active_clock ||
      (message == WM_TIMER && now < active_clock->deadline &&
       now - last_tick < active_clock->period * 2)) return;
  gaps.push_back(now - last_tick);
  max_gap = std::max(max_gap, now - last_tick);
  last_tick = now;
  ++frames;
  const auto elapsed = (now - transition_started_at_) * 1000.0 / frequency;
  const auto linear = std::min(
      1.0, elapsed / kTransitionDurationMs);
  if (linear >= 1.0) {
    FinishTransition();
    return;
  }
  const auto progress = linear < 0.5
                            ? 4.0 * linear * linear * linear
                            : 1.0 - std::pow(-2.0 * linear + 2.0, 3.0) / 2.0;
  const auto left = Interpolate(transition_start_.left, transition_end_.left,
                                progress);
  const auto top = Interpolate(transition_start_.top, transition_end_.top,
                               progress);
  const auto right = Interpolate(transition_start_.right, transition_end_.right,
                                 progress);
  const auto bottom = Interpolate(transition_start_.bottom,
                                  transition_end_.bottom, progress);
  const RECT next{left, top, right, bottom};
  if (::EqualRect(&last_rect, &next)) return;
  if (preview.host) {
    if (preview.Update(next)) {
      last_rect = next;
      return;
    }
    preview.Reset();
    target_resized = false;
    fallback = true;
  }
  if (::SetWindowPos(window, nullptr, left, top, right - left, bottom - top,
                     SWP_NOACTIVATE | SWP_NOOWNERZORDER | SWP_NOZORDER)) {
    last_rect = next;
  }
}

LONG FullscreenUtils::Interpolate(LONG start, LONG end, double progress) {
  return static_cast<LONG>(std::lround(
      static_cast<double>(start) + (end - start) * progress));
}

bool FullscreenUtils::fullscreen_ = false;

RECT FullscreenUtils::rect_before_fullscreen_ = RECT{};
LONG_PTR FullscreenUtils::style_before_fullscreen_ = 0;
bool FullscreenUtils::transition_active_ = false;
RECT FullscreenUtils::transition_start_ = RECT{};
RECT FullscreenUtils::transition_end_ = RECT{};
LONGLONG FullscreenUtils::transition_started_at_ = 0;
HWND FullscreenUtils::transition_window_ = nullptr;
FullscreenUtils::Completion FullscreenUtils::transition_completion_ = {};
