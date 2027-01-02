// This file is a part of media_kit
// (https://github.com/media-kit/media-kit).
//
// Copyright © 2021 & onwards, Hitesh Kumar Saini <saini123hitesh@gmail.com>.
// All rights reserved.
// Use of this source code is governed by MIT license that can be found in the
// LICENSE file.

#ifndef FULLSCREEN_UTILS_H_
#define FULLSCREEN_UTILS_H_

#include <Windows.h>

class FullscreenUtils {
 public:
  bool SetFullscreen(HWND window, bool fullscreen);
  bool is_fullscreen() const { return fullscreen_; }

 private:
  bool fullscreen_ = false;
  RECT rect_before_fullscreen_{};
  LONG_PTR style_before_fullscreen_ = 0;
};

#endif  // FULLSCREEN_UTILS_H_
