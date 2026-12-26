// The main window's size and place between runs, and F11 full screen.
#ifndef RUNNER_WINDOW_STATE_H_
#define RUNNER_WINDOW_STATE_H_

#include <windows.h>

namespace window_state {

constexpr wchar_t kKey[] = L"Software\\Maliha\\Mizan";
constexpr wchar_t kValue[] = L"window";

inline void Save(HWND window) {
  WINDOWPLACEMENT place{sizeof(WINDOWPLACEMENT)};
  // full screen is a passing state: the window before it is what is kept
  if (!(GetWindowLongPtr(window, GWL_STYLE) & WS_CAPTION) ||
      !GetWindowPlacement(window, &place)) {
    return;
  }
  RegSetKeyValueW(HKEY_CURRENT_USER, kKey, kValue, REG_BINARY, &place,
                  sizeof(place));
}

// Shows the window where it was. Windows moves a place that is off every
// screen back onto one. False when nothing was saved.
inline bool Restore(HWND window) {
  WINDOWPLACEMENT place{};
  DWORD size = sizeof(place);
  if (RegGetValueW(HKEY_CURRENT_USER, kKey, kValue, RRF_RT_REG_BINARY, nullptr,
                   &place, &size) != ERROR_SUCCESS ||
      size != sizeof(place) || place.length != sizeof(place)) {
    return false;
  }
  if (place.showCmd != SW_SHOWMAXIMIZED) place.showCmd = SW_SHOWNORMAL;
  return SetWindowPlacement(window, &place) != 0;
}

inline void ToggleFullScreen(HWND window) {
  static WINDOWPLACEMENT before{sizeof(WINDOWPLACEMENT)};
  const LONG_PTR style = GetWindowLongPtr(window, GWL_STYLE);
  if (style & WS_CAPTION) {
    MONITORINFO screen{sizeof(MONITORINFO)};
    if (!GetWindowPlacement(window, &before) ||
        !GetMonitorInfo(MonitorFromWindow(window, MONITOR_DEFAULTTONEAREST),
                        &screen)) {
      return;
    }
    SetWindowLongPtr(window, GWL_STYLE, style & ~WS_OVERLAPPEDWINDOW);
    const RECT& r = screen.rcMonitor;
    SetWindowPos(window, HWND_TOP, r.left, r.top, r.right - r.left,
                 r.bottom - r.top, SWP_NOOWNERZORDER | SWP_FRAMECHANGED);
  } else {
    SetWindowLongPtr(window, GWL_STYLE, style | WS_OVERLAPPEDWINDOW);
    SetWindowPlacement(window, &before);
    SetWindowPos(window, nullptr, 0, 0, 0, 0,
                 SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOOWNERZORDER |
                     SWP_FRAMECHANGED);
  }
}

}  // namespace window_state

#endif  // RUNNER_WINDOW_STATE_H_
