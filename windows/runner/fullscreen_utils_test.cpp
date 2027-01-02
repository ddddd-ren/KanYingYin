#include "fullscreen_utils.h"

#include <cstdlib>
#include <iostream>

namespace {
struct WindowState {
  FullscreenUtils fullscreen;
  int resize_count = 0;
};

LRESULT CALLBACK TestWindowProc(HWND window, UINT message, WPARAM w, LPARAM l) {
  if (message == WM_NCCREATE) {
    const auto* params = reinterpret_cast<CREATESTRUCT*>(l);
    ::SetWindowLongPtr(window, GWLP_USERDATA,
                       reinterpret_cast<LONG_PTR>(params->lpCreateParams));
  }
  auto* state = reinterpret_cast<WindowState*>(
      ::GetWindowLongPtr(window, GWLP_USERDATA));
  if (state) {
    if (message == WM_NCCALCSIZE && state->fullscreen.is_fullscreen()) return 0;
    if (message == WM_WINDOWPOSCHANGING &&
        !(reinterpret_cast<WINDOWPOS*>(l)->flags & SWP_NOSIZE)) {
      ++state->resize_count;
    }
  }
  return ::DefWindowProc(window, message, w, l);
}

void Check(bool condition, const char* message) {
  if (!condition) {
    std::cerr << message << std::endl;
    std::exit(1);
  }
}

void RoundTrip(bool maximized) {
  WindowState state;
  // 直接创建隐藏的最大化窗口，检查还原位置且不改变桌面焦点。
  const auto window = ::CreateWindowEx(
      0, L"KanYingYinFullscreenTest", L"fullscreen test",
      WS_OVERLAPPEDWINDOW | (maximized ? WS_MAXIMIZE : 0), 120, 100, 640, 480,
      nullptr, nullptr, ::GetModuleHandle(nullptr), &state);
  Check(window != nullptr, "test window creation failed");
  Check(!::IsWindowVisible(window) &&
            (::IsZoomed(window) != FALSE) == maximized,
        "unexpected initial window state");
  WINDOWPLACEMENT saved{};
  saved.length = sizeof(saved);
  Check(::GetWindowPlacement(window, &saved) != FALSE, "no initial placement");
  const auto style = ::GetWindowLongPtr(window, GWL_STYLE);
  MONITORINFO monitor{};
  monitor.cbSize = sizeof(monitor);
  Check(::GetMonitorInfo(::MonitorFromWindow(window, MONITOR_DEFAULTTONEAREST),
                         &monitor) != FALSE,
        "monitor query failed");
  RECT before{}, client_before{};
  ::GetWindowRect(window, &before);
  ::GetClientRect(window, &client_before);
  state.resize_count = 0;

  auto& fullscreen = state.fullscreen;
  Check(!fullscreen.SetFullscreen(nullptr, true) && !fullscreen.is_fullscreen(),
        "failed entry changed state");
  Check(fullscreen.SetFullscreen(window, true) && fullscreen.is_fullscreen(),
        "enter did not complete synchronously");
  Check(fullscreen.SetFullscreen(window, true), "duplicate entry failed");
  Check(state.resize_count == 1, "entry did not resize exactly once");
  RECT bounds{}, client{};
  ::GetWindowRect(window, &bounds);
  ::GetClientRect(window, &client);
  Check(::EqualRect(&bounds, &monitor.rcMonitor), "monitor was not filled");
  Check(client.right == bounds.right - bounds.left &&
            client.bottom == bounds.bottom - bounds.top,
        "fullscreen retained a non-client border");
  Check((::GetWindowLongPtr(window, GWL_STYLE) & WS_OVERLAPPEDWINDOW) == 0,
        "fullscreen retained the title bar");

  Check(!fullscreen.SetFullscreen(nullptr, false) && fullscreen.is_fullscreen(),
        "failed exit lost the restore state");
  Check(fullscreen.SetFullscreen(window, false) && !fullscreen.is_fullscreen(),
        "exit did not complete synchronously");
  Check(fullscreen.SetFullscreen(window, false), "duplicate exit failed");
  Check(state.resize_count == 2, "exit did not resize exactly once");
  ::GetWindowRect(window, &bounds);
  ::GetClientRect(window, &client);
  Check(::EqualRect(&before, &bounds), "window bounds were not restored");
  Check(::EqualRect(&client_before, &client), "client area was not restored");
  Check(::GetWindowLongPtr(window, GWL_STYLE) == style,
        "window style was not restored");
  Check((::IsZoomed(window) != FALSE) == maximized,
        "maximized state was not restored");
  WINDOWPLACEMENT restored{};
  restored.length = sizeof(restored);
  Check(::GetWindowPlacement(window, &restored) &&
            ::EqualRect(&saved.rcNormalPosition, &restored.rcNormalPosition),
        "original restore position was lost");
  ::DestroyWindow(window);
}
}  // namespace

int main() {
  WNDCLASS window_class{};
  window_class.lpfnWndProc = TestWindowProc;
  window_class.hInstance = ::GetModuleHandle(nullptr);
  window_class.lpszClassName = L"KanYingYinFullscreenTest";
  Check(::RegisterClass(&window_class) != 0, "window class registration failed");
  RoundTrip(false);
  RoundTrip(true);
  std::cout << "2 native fullscreen round trips passed" << std::endl;
  return 0;
}
