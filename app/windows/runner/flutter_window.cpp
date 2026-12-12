#include "flutter_window.h"

#include <optional>
#include <shellapi.h>
#include "resource.h"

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
  // tray_manager registers icon 1 and sends WM_USER + 1 to this window.
  constexpr UINT trayMessage = WM_USER + 1;
  constexpr UINT_PTR flashTimer = 0x5959;
  static bool flash = false, highlighted = false;
  auto setTrayIcon = [&](bool highlight) {
    NOTIFYICONDATAW icon{};
    icon.cbSize = sizeof(icon); icon.hWnd = hwnd; icon.uID = 1; icon.uFlags = NIF_ICON;
    icon.hIcon = highlight ? LoadIconW(nullptr, IDI_INFORMATION)
                           : LoadIconW(GetModuleHandleW(nullptr), MAKEINTRESOURCEW(IDI_APP_ICON));
    Shell_NotifyIconW(NIM_MODIFY, &icon);
  };
  if (message == WM_APP + 73) {
    FLASHWINFO info{sizeof(FLASHWINFO), hwnd, FLASHW_TRAY, 5, 0};
    FlashWindowEx(&info);
    flash = true; highlighted = true; setTrayIcon(true); SetTimer(hwnd, flashTimer, 550, nullptr);
    return 0;
  }
  if (message == WM_TIMER && wparam == flashTimer && flash) {
    highlighted = !highlighted; setTrayIcon(highlighted); return 0;
  }
  const bool balloonClick = message == trayMessage && LOWORD(lparam) == NIN_BALLOONUSERCLICK;
  if (flash && (balloonClick || (message == trayMessage && LOWORD(lparam) == WM_LBUTTONUP)
                || (message == WM_ACTIVATE && LOWORD(wparam) != WA_INACTIVE) || message == WM_APP + 74)) {
    KillTimer(hwnd, flashTimer); flash = false; setTrayIcon(false);
  }
  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      balloonClick ? WM_LBUTTONUP : lparam);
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
