#ifndef RUNNER_SPRINT_INDICATOR_H_
#define RUNNER_SPRINT_INDICATOR_H_

// Before the other Windows headers, which need it.
#include <windows.h>

#include <flutter/binary_messenger.h>
#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>
#include <shellapi.h>
#include <shobjidl.h>
#include <wrl/client.h>

#include <memory>
#include <optional>
#include <string>

// The running Sprint on the taskbar button and in the tray: Windows' side of
// `jeeves/sprint_indicator` (lib/services/sprint_indicator_surface.dart).
class SprintIndicator {
 public:
  SprintIndicator(HWND window, flutter::BinaryMessenger* messenger);
  ~SprintIndicator();

  SprintIndicator(const SprintIndicator&) = delete;
  SprintIndicator& operator=(const SprintIndicator&) = delete;

  // A message of the app's window that Flutter did not take. Returns a result
  // when it was the indicator's alone.
  std::optional<LRESULT> HandleMessage(UINT const message, WPARAM const wparam,
                                       LPARAM const lparam) noexcept;

 private:
  void Show(const flutter::EncodableMap& arguments);
  void Hide();

  // Adds the tray icon, or changes the one that is there.
  void UpdateTray();
  void RemoveTray();

  // Sets the badge on the taskbar button, or with no icon takes it away.
  void UpdateBadge();

  void ShowMenu(int x, int y);

  HWND window_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel_;
  Microsoft::WRL::ComPtr<ITaskbarList3> taskbar_;

  // What Explorer sends when it has started again, and when the taskbar button
  // is there to take a badge.
  UINT taskbar_created_;
  UINT taskbar_button_created_;

  // Null while there is nothing to show. Owned.
  HICON icon_ = nullptr;
  std::wstring summary_;
  bool in_tray_ = false;

  // Outlived by nothing: tells a menu that was open whether this is still here.
  std::shared_ptr<bool> alive_ = std::make_shared<bool>(true);
};

#endif  // RUNNER_SPRINT_INDICATOR_H_
