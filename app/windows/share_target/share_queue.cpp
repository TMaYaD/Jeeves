#include "share_queue.h"

#include <windows.h>

#include <objbase.h>
#include <shlobj.h>

#include <winrt/Windows.Data.Json.h>
#include <winrt/Windows.Foundation.h>

#include <algorithm>
#include <cwchar>
#include <cwctype>
#include <string>
#include <system_error>

namespace share_target {
namespace {

namespace json = winrt::Windows::Data::Json;

// What an image is filed as. One of no listed type is `bin`.
struct ImageType {
  const wchar_t* content_type;
  const wchar_t* extension;
};

constexpr ImageType kImageTypes[] = {
    {L"image/png", L"png"},   {L"image/jpeg", L"jpg"},
    {L"image/gif", L"gif"},   {L"image/webp", L"webp"},
    {L"image/bmp", L"bmp"},   {L"image/heic", L"heic"},
    {L"image/heif", L"heif"}, {L"image/avif", L"avif"},
    {L"image/tiff", L"tif"},
};

constexpr ImageType kOtherImage = {L"image/*", L"bin"};

ImageType TypeOfImage(const std::wstring& content_type) {
  for (const ImageType& type : kImageTypes) {
    if (::_wcsicmp(content_type.c_str(), type.content_type) == 0) {
      return type;
    }
  }
  return kOtherImage;
}

// A new GUID, lower case, without braces.
std::wstring NewShareId() {
  GUID guid;
  winrt::check_hresult(::CoCreateGuid(&guid));
  wchar_t braced[39];
  winrt::check_bool(::StringFromGUID2(guid, braced, ARRAYSIZE(braced)) > 0);
  std::wstring id(braced + 1, 36);
  for (wchar_t& c : id) {
    c = static_cast<wchar_t>(std::towlower(c));
  }
  return id;
}

// Now, in UTC, as ISO 8601.
std::wstring NowUtc() {
  SYSTEMTIME now;
  ::GetSystemTime(&now);
  wchar_t text[32];
  ::swprintf_s(text, L"%04u-%02u-%02uT%02u:%02u:%02u.%03uZ", now.wYear,
               now.wMonth, now.wDay, now.wHour, now.wMinute, now.wSecond,
               now.wMilliseconds);
  return text;
}

void CreateFolder(const std::filesystem::path& folder) {
  std::error_code error;
  std::filesystem::create_directories(folder, error);
  if (error) {
    winrt::throw_hresult(HRESULT_FROM_WIN32(error.value()));
  }
}

// Writes a new file and returns once its bytes are on the disk.
void WriteToDisk(const std::filesystem::path& path, const void* data,
                 size_t size) {
  const winrt::file_handle file{::CreateFileW(path.c_str(), GENERIC_WRITE, 0,
                                              nullptr, CREATE_NEW,
                                              FILE_ATTRIBUTE_NORMAL, nullptr)};
  winrt::check_bool(static_cast<bool>(file));
  const char* bytes = static_cast<const char*>(data);
  while (size > 0) {
    const DWORD chunk =
        static_cast<DWORD>(std::min<size_t>(size, 1 << 20));
    DWORD written = 0;
    winrt::check_bool(
        ::WriteFile(file.get(), bytes, chunk, &written, nullptr));
    // A write that takes nothing would otherwise be retried for ever.
    winrt::check_bool(written > 0);
    bytes += written;
    size -= written;
  }
  winrt::check_bool(::FlushFileBuffers(file.get()));
}

json::JsonValue StringOrNull(const std::optional<std::wstring>& value) {
  return value ? json::JsonValue::CreateStringValue(*value)
               : json::JsonValue::CreateNullValue();
}

}  // namespace

std::filesystem::path AppFolder() {
  PWSTR roaming = nullptr;
  const HRESULT result = ::SHGetKnownFolderPath(FOLDERID_RoamingAppData,
                                                KF_FLAG_DEFAULT, nullptr,
                                                &roaming);
  std::filesystem::path folder;
  if (SUCCEEDED(result)) {
    folder = std::filesystem::path(roaming) / L"loonyb.in" / L"Jeeves";
  }
  ::CoTaskMemFree(roaming);
  winrt::check_hresult(result);
  return folder;
}

void QueueSharedItem(const SharedItem& item,
                     const std::filesystem::path& folder) {
  const std::wstring id = NewShareId();

  json::JsonObject share;
  share.SetNamedValue(L"version", json::JsonValue::CreateNumberValue(1));
  share.SetNamedValue(L"shareId", json::JsonValue::CreateStringValue(id));
  share.SetNamedValue(L"receivedAt",
                      json::JsonValue::CreateStringValue(NowUtc()));
  share.SetNamedValue(L"text", StringOrNull(item.text));
  share.SetNamedValue(L"subject", StringOrNull(item.subject));
  std::filesystem::path image_file;
  if (item.image) {
    const ImageType type = TypeOfImage(item.image->content_type);
    const std::wstring name = id + L"." + type.extension;
    image_file = folder / L"capture_attachments" / name;
    json::JsonObject attachment;
    attachment.SetNamedValue(L"relativePath",
                             json::JsonValue::CreateStringValue(
                                 L"capture_attachments/" + name));
    attachment.SetNamedValue(
        L"mimeType",
        json::JsonValue::CreateStringValue(type.content_type));
    share.SetNamedValue(L"attachment", attachment);
  } else {
    share.SetNamedValue(L"attachment", json::JsonValue::CreateNullValue());
  }
  // UTF-8, without a byte order mark.
  const std::string contents = winrt::to_string(share.Stringify());

  const std::filesystem::path inbox = folder / L"share_inbox";
  CreateFolder(inbox);
  const std::filesystem::path queued = inbox / (id + L".json");
  const std::filesystem::path temporary = inbox / (id + L".json.tmp");
  try {
    if (item.image) {
      CreateFolder(image_file.parent_path());
      WriteToDisk(image_file, item.image->bytes.data(),
                  item.image->bytes.size());
    }
    WriteToDisk(temporary, contents.data(), contents.size());
    winrt::check_bool(::MoveFileExW(temporary.c_str(), queued.c_str(),
                                    MOVEFILE_WRITE_THROUGH));
  } catch (...) {
    ::DeleteFileW(temporary.c_str());
    if (item.image) {
      ::DeleteFileW(image_file.c_str());
    }
    throw;
  }
}

}  // namespace share_target
