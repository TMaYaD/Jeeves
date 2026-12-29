#include "flutter_window.h"

#include <appmodel.h>
#include <flutter/standard_method_codec.h>
#include <roapi.h>
#include <windows.ui.notifications.h>
#include <wrl/client.h>
#include <wrl/wrappers/corewrappers.h>

#include <optional>
#include <string>

#include "flutter/generated_plugin_registrant.h"

namespace {

// Windows' NotificationSetting for this app's toasts, or nothing if it cannot
// be read. |app_user_model_id| is used when the app has no package identity.
// WRL rather than C++/WinRT, which reports failures by throwing.
std::optional<int> ReadNotificationSetting(
    const std::string& app_user_model_id) {
  namespace notifications = ABI::Windows::UI::Notifications;
  using Microsoft::WRL::ComPtr;
  using Microsoft::WRL::Wrappers::HStringReference;

  ComPtr<notifications::IToastNotificationManagerStatics> manager;
  if (FAILED(::RoGetActivationFactory(
          HStringReference(
              RuntimeClass_Windows_UI_Notifications_ToastNotificationManager)
              .Get(),
          IID_PPV_ARGS(&manager)))) {
    return std::nullopt;
  }

  ComPtr<notifications::IToastNotifier> notifier;
  UINT32 length = 0;
  HRESULT created;
  if (::GetCurrentPackageFullName(&length, nullptr) ==
      APPMODEL_ERROR_NO_PACKAGE) {
    // The id is ASCII, so each byte is one UTF-16 unit.
    const std::wstring id(app_user_model_id.begin(), app_user_model_id.end());
    created = manager->CreateToastNotifierWithId(
        HStringReference(id.c_str(), static_cast<unsigned int>(id.size()))
            .Get(),
        &notifier);
  } else {
    created = manager->CreateToastNotifier(&notifier);
  }
  if (FAILED(created)) {
    return std::nullopt;
  }

  notifications::NotificationSetting setting;
  if (FAILED(notifier->get_Setting(&setting))) {
    return std::nullopt;
  }
  return static_cast<int>(setting);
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
  RegisterShellChannel();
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

void FlutterWindow::RegisterShellChannel() {
  shell_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "jeeves/windows_shell",
          &flutter::StandardMethodCodec::GetInstance());
  shell_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        if (call.method_name() == "notificationSetting") {
          const auto* id = std::get_if<std::string>(call.arguments());
          const std::optional<int> setting =
              id == nullptr ? std::nullopt : ReadNotificationSetting(*id);
          if (setting) {
            result->Success(flutter::EncodableValue(*setting));
          } else {
            result->Success();
          }
        } else if (call.method_name() == "bringToFront") {
          BringToFront();
          result->Success();
        } else {
          result->NotImplemented();
        }
      });
}

void FlutterWindow::BringToFront() {
  const HWND window = GetHandle();
  // Before the first frame the window is not shown, and will be by itself.
  if (!::IsWindowVisible(window)) {
    return;
  }
  if (::IsIconic(window)) {
    ::ShowWindow(window, SW_RESTORE);
  }
  // Windows allows this just after a toast was pressed; otherwise the taskbar
  // button flashes.
  ::SetForegroundWindow(window);
}

void FlutterWindow::OnDestroy() {
  shell_channel_ = nullptr;
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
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
