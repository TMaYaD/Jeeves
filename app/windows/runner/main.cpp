#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include <commctrl.h>

#include "flutter_window.h"
#include "share_activation.h"
#include "utils.h"

namespace {

// Brings the window of the copy that is already running to the front. There is
// none yet if that copy is still starting.
void ShowRunningCopy() {
  HWND window = ::FindWindowW(L"FLUTTER_RUNNER_WIN32_WINDOW", L"Jeeves");
  if (window == nullptr) {
    return;
  }
  if (::IsIconic(window)) {
    ::ShowWindow(window, SW_RESTORE);
  }
  ::SetForegroundWindow(window);
}

constexpr WPARAM kAddedMessageMs = 1500;

// Closes the message that something was added, once it has had time to be read.
HRESULT CALLBACK CloseAfterDelay(HWND dialog, UINT notification,
                                 WPARAM elapsed_ms, LPARAM, LONG_PTR) {
  if (notification == TDN_TIMER && elapsed_ms >= kAddedMessageMs) {
    ::SendMessageW(dialog, TDM_CLICK_BUTTON, IDCLOSE, 0);
  }
  return S_OK;
}

// "Added to Inbox" closes by itself; a failure stays until it is closed.
void ShowShareOutcome(HINSTANCE instance, share_target::ShareOutcome outcome) {
  const bool added = outcome == share_target::ShareOutcome::kAdded;
  TASKDIALOGCONFIG dialog = {};
  dialog.cbSize = sizeof(dialog);
  dialog.hInstance = instance;
  dialog.pszWindowTitle = L"Jeeves";
  dialog.pszContent = added ? L"Added to Inbox" : L"Couldn't add to Inbox";
  dialog.dwCommonButtons = TDCBF_CLOSE_BUTTON;
  dialog.dwFlags = TDF_ALLOW_DIALOG_CANCELLATION;
  if (added) {
    dialog.dwFlags |= TDF_CALLBACK_TIMER;
    dialog.pfCallback = &CloseAfterDelay;
  }
  ::TaskDialogIndirect(&dialog, nullptr, nullptr, nullptr);
}

}  // namespace

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  // Before the one-copy check: Windows starts a process of its own for a share,
  // also while Jeeves is open, and that process only queues what was shared.
  // The running app takes it in from the queue.
  const share_target::ShareOutcome share = share_target::ReceiveShare();
  if (share != share_target::ShareOutcome::kNotAShare) {
    ShowShareOutcome(instance, share);
    return EXIT_SUCCESS;
  }

  // One copy at a time: two would share the file that holds the session and the
  // Device keys, and the credential plugin deletes that file if it reads it half
  // written. The handle is never closed, so the mutex lasts as long as the
  // process.
  ::CreateMutexW(nullptr, FALSE, L"Local\\loonyb.in.jeeves");
  if (::GetLastError() == ERROR_ALREADY_EXISTS) {
    ShowRunningCopy();
    return EXIT_SUCCESS;
  }

  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  flutter::DartProject project(L"data");

  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project);
  Win32Window::Point origin(10, 10);
  Win32Window::Size size(800, 600);
  if (!window.Create(L"Jeeves", origin, size)) {
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  ::CoUninitialize();
  return EXIT_SUCCESS;
}
