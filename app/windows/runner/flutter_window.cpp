#include "flutter_window.h"

#include <appmodel.h>
#include <flutter/standard_method_codec.h>
#include <roapi.h>
#include <windows.data.xml.dom.h>
#include <windows.foundation.h>
#include <windows.ui.notifications.h>
#include <wrl/client.h>
#include <wrl/wrappers/corewrappers.h>

#include <optional>
#include <string>

#include "flutter/generated_plugin_registrant.h"

namespace {

// The notifier for this app's toasts, or nothing if Windows gives none.
// |app_user_model_id| is used when the app has no package identity.
// WRL rather than C++/WinRT, which reports failures by throwing.
Microsoft::WRL::ComPtr<ABI::Windows::UI::Notifications::IToastNotifier>
ToastNotifierFor(const std::string& app_user_model_id) {
  namespace notifications = ABI::Windows::UI::Notifications;
  using Microsoft::WRL::ComPtr;
  using Microsoft::WRL::Wrappers::HStringReference;

  ComPtr<notifications::IToastNotifier> notifier;
  ComPtr<notifications::IToastNotificationManagerStatics> manager;
  if (FAILED(::RoGetActivationFactory(
          HStringReference(
              RuntimeClass_Windows_UI_Notifications_ToastNotificationManager)
              .Get(),
          IID_PPV_ARGS(&manager)))) {
    return notifier;
  }

  UINT32 length = 0;
  if (::GetCurrentPackageFullName(&length, nullptr) ==
      APPMODEL_ERROR_NO_PACKAGE) {
    // The id is ASCII, so each byte is one UTF-16 unit.
    const std::wstring id(app_user_model_id.begin(), app_user_model_id.end());
    manager->CreateToastNotifierWithId(
        HStringReference(id.c_str(), static_cast<unsigned int>(id.size()))
            .Get(),
        &notifier);
  } else {
    manager->CreateToastNotifier(&notifier);
  }
  return notifier;
}

// Windows' NotificationSetting for this app's toasts, or nothing if it cannot
// be read, as for an app that has shown none.
std::optional<int> ReadNotificationSetting(
    const std::string& app_user_model_id) {
  const auto notifier = ToastNotifierFor(app_user_model_id);
  ABI::Windows::UI::Notifications::NotificationSetting setting;
  if (!notifier || FAILED(notifier->get_Setting(&setting))) {
    return std::nullopt;
  }
  return static_cast<int>(setting);
}

// Shows a toast with no banner and no sound, which Windows drops from the
// notification centre seconds later. It makes the app known to the
// notification platform. Its tag is not a number, so the plugin ignores it.
// A failure leaves things as they were, to be tried at the next start.
void ShowHiddenToast(const std::string& app_user_model_id) {
  namespace dom = ABI::Windows::Data::Xml::Dom;
  namespace foundation = ABI::Windows::Foundation;
  namespace notifications = ABI::Windows::UI::Notifications;
  using Microsoft::WRL::ComPtr;
  using Microsoft::WRL::Wrappers::HStringReference;

  const auto notifier = ToastNotifierFor(app_user_model_id);
  if (!notifier) {
    return;
  }

  ComPtr<IInspectable> inspectable;
  ComPtr<dom::IXmlDocumentIO> document_io;
  ComPtr<dom::IXmlDocument> document;
  if (FAILED(::RoActivateInstance(
          HStringReference(RuntimeClass_Windows_Data_Xml_Dom_XmlDocument).Get(),
          &inspectable)) ||
      FAILED(inspectable.As(&document_io)) ||
      FAILED(document_io->LoadXml(
          HStringReference(L"<toast><visual><binding template=\"ToastGeneric\">"
                           L"<text>Jeeves</text></binding></visual></toast>")
              .Get())) ||
      FAILED(document_io.As(&document))) {
    return;
  }

  ComPtr<notifications::IToastNotificationFactory> factory;
  ComPtr<notifications::IToastNotification> toast;
  ComPtr<notifications::IToastNotification2> toast2;
  if (FAILED(::RoGetActivationFactory(
          HStringReference(
              RuntimeClass_Windows_UI_Notifications_ToastNotification)
              .Get(),
          IID_PPV_ARGS(&factory))) ||
      FAILED(factory->CreateToastNotification(document.Get(), &toast)) ||
      FAILED(toast.As(&toast2)) ||
      FAILED(toast2->put_SuppressPopup(true)) ||
      FAILED(toast2->put_Tag(HStringReference(L"register").Get())) ||
      FAILED(toast2->put_Group(HStringReference(L"jeeves-setup").Get()))) {
    return;
  }

  // A DateTime counts the same 100 ns ticks since 1601 as a FILETIME.
  FILETIME now;
  ::GetSystemTimeAsFileTime(&now);
  ULARGE_INTEGER ticks;
  ticks.LowPart = now.dwLowDateTime;
  ticks.HighPart = now.dwHighDateTime;
  const foundation::DateTime expires_at{
      static_cast<INT64>(ticks.QuadPart) + 5 * 10'000'000LL};

  ComPtr<foundation::IPropertyValueStatics> values;
  ComPtr<IInspectable> boxed;
  ComPtr<foundation::IReference<foundation::DateTime>> expiry;
  if (FAILED(::RoGetActivationFactory(
          HStringReference(RuntimeClass_Windows_Foundation_PropertyValue).Get(),
          IID_PPV_ARGS(&values))) ||
      FAILED(values->CreateDateTime(expires_at, &boxed)) ||
      FAILED(boxed.As(&expiry)) ||
      FAILED(toast->put_ExpirationTime(expiry.Get()))) {
    return;
  }

  notifier->Show(toast.Get());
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
  sprint_indicator_ = std::make_unique<SprintIndicator>(
      GetHandle(), flutter_controller_->engine()->messenger());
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
        } else if (call.method_name() == "showHiddenToast") {
          const auto* id = std::get_if<std::string>(call.arguments());
          if (id != nullptr) {
            ShowHiddenToast(*id);
          }
          result->Success();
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
  // Before the window goes, or a dead icon stays in the tray.
  sprint_indicator_ = nullptr;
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

  if (sprint_indicator_) {
    const std::optional<LRESULT> result =
        sprint_indicator_->HandleMessage(message, wparam, lparam);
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
