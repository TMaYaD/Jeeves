#include "sprint_indicator.h"

#include <flutter/standard_method_codec.h>
#include <windowsx.h>

#include <cstdint>
#include <vector>

#include "resource.h"

namespace {

constexpr UINT kTrayIconId = 1;
constexpr UINT kTrayMessage = WM_APP + 1;
constexpr UINT_PTR kOpenEntry = 1;
constexpr UINT_PTR kStopEntry = 2;

std::wstring Utf16FromUtf8(const std::string& utf8) {
  if (utf8.empty()) {
    return std::wstring();
  }
  const int length = static_cast<int>(utf8.size());
  const int size =
      ::MultiByteToWideChar(CP_UTF8, 0, utf8.data(), length, nullptr, 0);
  if (size <= 0) {
    return std::wstring();
  }
  std::wstring utf16(static_cast<size_t>(size), L'\0');
  ::MultiByteToWideChar(CP_UTF8, 0, utf8.data(), length, utf16.data(), size);
  return utf16;
}

// |text| cut to |limit| UTF-16 units, never through a surrogate pair.
std::wstring CutTo(const std::wstring& text, size_t limit) {
  if (text.size() <= limit) {
    return text;
  }
  size_t length = limit;
  if (length > 0 && IS_HIGH_SURROGATE(text[length - 1])) {
    --length;
  }
  return text.substr(0, length);
}

// An icon of |size| pixels square from RGBA bytes, or null.
HICON IconFromRgba(const std::vector<uint8_t>& rgba, int size) {
  if (size <= 0 || size > 256 ||
      rgba.size() != static_cast<size_t>(size) * size * 4) {
    return nullptr;
  }
  BITMAPINFO info = {};
  info.bmiHeader.biSize = sizeof(info.bmiHeader);
  info.bmiHeader.biWidth = size;
  info.bmiHeader.biHeight = -size;  // Rows from the top.
  info.bmiHeader.biPlanes = 1;
  info.bmiHeader.biBitCount = 32;
  info.bmiHeader.biCompression = BI_RGB;
  void* bits = nullptr;
  HBITMAP colour = ::CreateDIBSection(nullptr, &info, DIB_RGB_COLORS, &bits,
                                      nullptr, 0);
  if (colour == nullptr) {
    return nullptr;
  }
  auto* pixels = static_cast<uint8_t*>(bits);
  for (size_t i = 0; i < rgba.size(); i += 4) {
    pixels[i] = rgba[i + 2];
    pixels[i + 1] = rgba[i + 1];
    pixels[i + 2] = rgba[i];
    pixels[i + 3] = rgba[i + 3];
  }
  // An empty mask: the alpha bytes say what shows. Its rows are whole words.
  const std::vector<uint8_t> empty(
      static_cast<size_t>((size + 15) / 16) * 2 * size, 0);
  HBITMAP mask = ::CreateBitmap(size, size, 1, 1, empty.data());
  HICON icon = nullptr;
  if (mask != nullptr) {
    ICONINFO parts = {};
    parts.fIcon = TRUE;
    parts.hbmMask = mask;
    parts.hbmColor = colour;
    icon = ::CreateIconIndirect(&parts);
    ::DeleteObject(mask);
  }
  ::DeleteObject(colour);
  return icon;
}

template <typename T>
const T* Argument(const flutter::EncodableMap& arguments, const char* name) {
  const auto found = arguments.find(flutter::EncodableValue(name));
  return found == arguments.end() ? nullptr : std::get_if<T>(&found->second);
}

}  // namespace

SprintIndicator::SprintIndicator(HWND window,
                                 flutter::BinaryMessenger* messenger)
    : window_(window),
      channel_(std::make_unique<
               flutter::MethodChannel<flutter::EncodableValue>>(
          messenger, "jeeves/sprint_indicator",
          &flutter::StandardMethodCodec::GetInstance())),
      taskbar_created_(::RegisterWindowMessageW(L"TaskbarCreated")),
      taskbar_button_created_(
          ::RegisterWindowMessageW(L"TaskbarButtonCreated")) {
  channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        if (call.method_name() == "show") {
          const auto* arguments =
              std::get_if<flutter::EncodableMap>(call.arguments());
          if (arguments != nullptr) {
            Show(*arguments);
          }
          result->Success();
        } else if (call.method_name() == "hide") {
          Hide();
          result->Success();
        } else {
          result->NotImplemented();
        }
      });
}

SprintIndicator::~SprintIndicator() {
  channel_->SetMethodCallHandler(nullptr);
  // A tray icon left behind stays there, dead, until it is pointed at.
  Hide();
}

void SprintIndicator::Show(const flutter::EncodableMap& arguments) {
  const auto* summary = Argument<std::string>(arguments, "summary");
  if (summary == nullptr) {
    return;
  }
  const auto* rgba = Argument<std::vector<uint8_t>>(arguments, "icon");
  const auto* size = Argument<int32_t>(arguments, "iconSizePixels");
  HICON icon = rgba != nullptr && size != nullptr ? IconFromRgba(*rgba, *size)
                                                  : nullptr;
  if (icon == nullptr) {
    icon = ::CopyIcon(::LoadIconW(::GetModuleHandleW(nullptr),
                                  MAKEINTRESOURCEW(IDI_APP_ICON)));
  }

  const HICON previous = icon_;
  icon_ = icon;
  summary_ = Utf16FromUtf8(*summary);
  UpdateTray();
  UpdateBadge();
  // Only now that nothing shows it.
  if (previous != nullptr) {
    ::DestroyIcon(previous);
  }
}

void SprintIndicator::Hide() {
  RemoveTray();
  const HICON previous = icon_;
  icon_ = nullptr;
  summary_.clear();
  if (previous != nullptr) {
    UpdateBadge();
    ::DestroyIcon(previous);
  }
}

void SprintIndicator::UpdateTray() {
  if (icon_ == nullptr) {
    return;
  }
  NOTIFYICONDATAW data = {};
  data.cbSize = sizeof(data);
  data.hWnd = window_;
  data.uID = kTrayIconId;
  // Without NIF_SHOWTIP, version 4 shows no tooltip.
  data.uFlags = NIF_MESSAGE | NIF_ICON | NIF_TIP | NIF_SHOWTIP;
  data.uCallbackMessage = kTrayMessage;
  data.hIcon = icon_;
  CutTo(summary_, ARRAYSIZE(data.szTip) - 1)
      .copy(data.szTip, ARRAYSIZE(data.szTip) - 1);

  if (in_tray_) {
    in_tray_ = ::Shell_NotifyIconW(NIM_MODIFY, &data) != FALSE;
  }
  if (!in_tray_ && ::Shell_NotifyIconW(NIM_ADD, &data) != FALSE) {
    in_tray_ = true;
    data.uVersion = NOTIFYICON_VERSION_4;
    ::Shell_NotifyIconW(NIM_SETVERSION, &data);
  }
}

void SprintIndicator::RemoveTray() {
  if (!in_tray_) {
    return;
  }
  NOTIFYICONDATAW data = {};
  data.cbSize = sizeof(data);
  data.hWnd = window_;
  data.uID = kTrayIconId;
  ::Shell_NotifyIconW(NIM_DELETE, &data);
  in_tray_ = false;
}

void SprintIndicator::UpdateBadge() {
  if (!taskbar_) {
    Microsoft::WRL::ComPtr<ITaskbarList3> taskbar;
    if (FAILED(::CoCreateInstance(CLSID_TaskbarList, nullptr,
                                  CLSCTX_INPROC_SERVER,
                                  IID_PPV_ARGS(&taskbar))) ||
        FAILED(taskbar->HrInit())) {
      return;
    }
    taskbar_ = taskbar;
  }
  // Fails before the taskbar button is there; it is set again when it is.
  if (FAILED(taskbar_->SetOverlayIcon(
          window_, icon_, icon_ == nullptr ? nullptr : summary_.c_str()))) {
    ::OutputDebugStringW(L"Jeeves: the taskbar badge was not set\n");
  }
}

std::optional<LRESULT> SprintIndicator::HandleMessage(
    UINT const message, WPARAM const wparam, LPARAM const lparam) noexcept {
  if (message == kTrayMessage) {
    switch (LOWORD(lparam)) {
      case NIN_SELECT:
      case NIN_KEYSELECT:
        channel_->InvokeMethod("open", nullptr);
        break;
      case WM_CONTEXTMENU:
        ShowMenu(GET_X_LPARAM(wparam), GET_Y_LPARAM(wparam));
        break;
    }
    return 0;
  }
  // A failed registration leaves 0, which is `WM_NULL`.
  if (taskbar_created_ != 0 && message == taskbar_created_) {
    // The tray is new and empty.
    in_tray_ = false;
    UpdateTray();
  } else if (taskbar_button_created_ != 0 &&
             message == taskbar_button_created_ && icon_ != nullptr) {
    UpdateBadge();
  }
  return std::nullopt;
}

void SprintIndicator::ShowMenu(int x, int y) {
  if (icon_ == nullptr) {
    return;
  }
  HMENU menu = ::CreatePopupMenu();
  if (menu == nullptr) {
    return;
  }
  // A single `&` would mark a shortcut.
  std::wstring label;
  for (const wchar_t unit : summary_) {
    label += unit;
    if (unit == L'&') {
      label += unit;
    }
  }
  ::AppendMenuW(menu, MF_STRING | MF_GRAYED, 0, label.c_str());
  ::AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
  ::AppendMenuW(menu, MF_STRING, kOpenEntry, L"Open Focus Mode");
  ::AppendMenuW(menu, MF_STRING, kStopEntry, L"Stop");

  // Without these two the menu does not close on a click elsewhere.
  const std::weak_ptr<bool> alive = alive_;
  const HWND window = window_;
  ::SetForegroundWindow(window);
  const BOOL chosen =
      ::TrackPopupMenu(menu, TPM_RETURNCMD | TPM_NONOTIFY | TPM_RIGHTBUTTON, x,
                       y, 0, window, nullptr);
  ::PostMessageW(window, WM_NULL, 0, 0);
  ::DestroyMenu(menu);
  // The window can close while the menu is open.
  if (alive.expired()) {
    return;
  }
  if (chosen == static_cast<BOOL>(kOpenEntry)) {
    channel_->InvokeMethod("open", nullptr);
  } else if (chosen == static_cast<BOOL>(kStopEntry)) {
    channel_->InvokeMethod("stop", nullptr);
  }
}
