#include "flutter_window.h"
#include "window_state.h"

#include <desktop_multi_window/desktop_multi_window_plugin.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>

#include <optional>
#include <string>
#include <vector>

#include "flutter/generated_plugin_registrant.h"
#include "resource.h"

namespace {

std::wstring Utf16(const std::string& utf8) {
  const int size = ::MultiByteToWideChar(CP_UTF8, 0, utf8.data(),
                                         static_cast<int>(utf8.size()),
                                         nullptr, 0);
  std::wstring wide(size, L'\0');
  ::MultiByteToWideChar(CP_UTF8, 0, utf8.data(), static_cast<int>(utf8.size()),
                        wide.data(), size);
  return wide;
}

// The class desktop_multi_window gives the windows it opens.
constexpr const wchar_t kExtraWindowClass[] =
    L"FLUTTER_MULTI_WINDOW_WIN32_WINDOW";

// Flutter asks the app before quitting only when the last window closes, so the
// extra windows (which hold nothing unsaved) go first.
void CloseExtraWindows() {
  std::vector<HWND> extras;
  ::EnumThreadWindows(
      ::GetCurrentThreadId(),
      [](HWND window, LPARAM found) -> BOOL {
        wchar_t name[64] = {};
        ::GetClassNameW(window, name, 64);
        if (std::wstring(name) == kExtraWindowClass) {
          reinterpret_cast<std::vector<HWND>*>(found)->push_back(window);
        }
        return TRUE;
      },
      reinterpret_cast<LPARAM>(&extras));
  for (HWND window : extras) {
    ::DestroyWindow(window);
  }
}

// Serves "mizan/window" for one engine and the window it draws in.
void ServeWindowChannel(flutter::BinaryMessenger* messenger, HWND window) {
  flutter::MethodChannel<flutter::EncodableValue> channel(
      messenger, "mizan/window", &flutter::StandardMethodCodec::GetInstance());
  channel.SetMethodCallHandler([window](const auto& call, auto result) {
    if (call.method_name() == "closeExtraWindows") {
      CloseExtraWindows();
      result->Success();
      return;
    }
    const auto* title = std::get_if<std::string>(call.arguments());
    if (call.method_name() != "setTitle" || !title) {
      result->NotImplemented();
      return;
    }
    ::SetWindowTextW(window, Utf16(*title).c_str());
    result->Success();
  });
}

// Each extra window runs its own engine: it needs the plugins, the channel
// above, the program's icon and a usable size.
void SetUpExtraWindow(void* controller) {
  auto* view_controller =
      reinterpret_cast<flutter::FlutterViewController*>(controller);
  RegisterPlugins(view_controller->engine());
  HWND window =
      ::GetAncestor(view_controller->view()->GetNativeWindow(), GA_ROOT);
  ServeWindowChannel(view_controller->engine()->messenger(), window);
  const HICON icon = ::LoadIcon(::GetModuleHandle(nullptr),
                                MAKEINTRESOURCE(IDI_APP_ICON));
  ::SendMessage(window, WM_SETICON, ICON_BIG, reinterpret_cast<LPARAM>(icon));
  ::SendMessage(window, WM_SETICON, ICON_SMALL, reinterpret_cast<LPARAM>(icon));
  const double scale = ::GetDpiForWindow(window) / 96.0;
  ::SetWindowPos(window, nullptr, 0, 0, static_cast<int>(1100 * scale),
                 static_cast<int>(720 * scale),
                 SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE);
}

}  // namespace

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

  ServeWindowChannel(flutter_controller_->engine()->messenger(), GetHandle());
  DesktopMultiWindowSetWindowCreatedCallback(SetUpExtraWindow);

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    if (!window_state::Restore(this->GetHandle())) {
      this->Show();
    }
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
  if (message == WM_CLOSE) {
    window_state::Save(hwnd);
    CloseExtraWindows();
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
