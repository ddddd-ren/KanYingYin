// This file is a part of media_kit
// (https://github.com/media-kit/media-kit).
//
// Copyright © 2021 & onwards, Hitesh Kumar Saini <saini123hitesh@gmail.com>.
// All rights reserved.
// Use of this source code is governed by MIT license that can be found in the
// LICENSE file.

#include "fullscreen_utils.h"

bool FullscreenUtils::SetFullscreen(HWND window, bool fullscreen) {
  if (!::IsWindow(window)) return false;
  if (fullscreen_ == fullscreen) return true;

  ::SetLastError(ERROR_SUCCESS);
  const auto style = ::GetWindowLongPtr(window, GWL_STYLE);
  if (style == 0 && ::GetLastError() != ERROR_SUCCESS) return false;

  RECT target = rect_before_fullscreen_;
  auto target_style = style_before_fullscreen_;
  if (fullscreen) {
    MONITORINFO monitor{};
    monitor.cbSize = sizeof(monitor);
    if (!::GetMonitorInfo(::MonitorFromWindow(window, MONITOR_DEFAULTTONEAREST),
                          &monitor) ||
        !::GetWindowRect(window, &rect_before_fullscreen_)) {
      return false;
    }
    // 保留屏幕坐标和最大化标志，不经过还原窗口的中间尺寸。
    style_before_fullscreen_ = style;
    target = monitor.rcMonitor;
    target_style = style & ~WS_OVERLAPPEDWINDOW;
  }

  ::SetLastError(ERROR_SUCCESS);
  if (!::SetWindowLongPtr(window, GWL_STYLE, target_style) &&
      ::GetLastError() != ERROR_SUCCESS) {
    return false;
  }
  // SetWindowPos 会同步触发 WM_NCCALCSIZE，须先切换客户区计算方式。
  fullscreen_ = fullscreen;
  if (!::SetWindowPos(window, nullptr, target.left, target.top,
                      target.right - target.left, target.bottom - target.top,
                      SWP_NOACTIVATE | SWP_NOOWNERZORDER | SWP_NOZORDER |
                          SWP_FRAMECHANGED)) {
    fullscreen_ = !fullscreen;
    ::SetWindowLongPtr(window, GWL_STYLE, style);
    return false;
  }
  return true;
}
