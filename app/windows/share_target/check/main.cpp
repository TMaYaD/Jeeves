// Checks what `jeeves.exe` does with a share, on Windows, with a real
// `DataPackage` in place of another app's.
//
//   share_check    reads and queues each kind of share into a temporary folder
//                  and compares what it queued; exit code 1 names what failed
//
// Built by `cmake --build <build folder> --config Release --target share_check`.

#include <windows.h>

#include <winrt/Windows.ApplicationModel.DataTransfer.h>
#include <winrt/Windows.Data.Json.h>
#include <winrt/Windows.Foundation.h>

#include <cstdio>
#include <filesystem>
#include <fstream>
#include <iterator>
#include <optional>
#include <string>
#include <system_error>
#include <vector>

#include "share_queue.h"
#include "share_reader.h"

namespace {

namespace foundation = winrt::Windows::Foundation;
namespace transfer = winrt::Windows::ApplicationModel::DataTransfer;
namespace json = winrt::Windows::Data::Json;
namespace fs = std::filesystem;

int failures = 0;

void Expect(bool holds, const char* test_case, const char* what) {
  if (holds) {
    return;
  }
  std::printf("FAILED %s: %s\n", test_case, what);
  ++failures;
}

// An empty folder of its own for one case.
fs::path NewFolder(const char* test_case) {
  std::error_code error;
  const fs::path folder =
      fs::temp_directory_path(error) /
      (L"share_check-" + std::to_wstring(::GetCurrentProcessId())) / test_case;
  fs::remove_all(folder, error);
  fs::create_directories(folder, error);
  return folder;
}

std::vector<fs::path> Files(const fs::path& folder) {
  std::vector<fs::path> files;
  std::error_code error;
  for (fs::recursive_directory_iterator entry(folder, error), end;
       !error && entry != end; entry.increment(error)) {
    if (entry->is_regular_file(error)) {
      files.push_back(entry->path());
    }
  }
  return files;
}

std::string Contents(const fs::path& file) {
  std::ifstream stream(file, std::ios::binary);
  return std::string(std::istreambuf_iterator<char>(stream),
                     std::istreambuf_iterator<char>());
}

bool Holds(const json::JsonObject& share, const wchar_t* key,
           const std::optional<std::wstring>& expected) {
  if (!share.HasKey(key)) {
    return false;
  }
  const json::IJsonValue value = share.GetNamedValue(key);
  if (!expected) {
    return value.ValueType() == json::JsonValueType::Null;
  }
  return value.ValueType() == json::JsonValueType::String &&
         std::wstring_view(value.GetString()) == *expected;
}

// Reads `package` as `jeeves.exe` would, queues it, and compares what was
// queued.
void ExpectQueued(const char* test_case, const transfer::DataPackage& package,
                  const std::optional<std::wstring>& text,
                  const std::optional<std::wstring>& subject) {
  try {
    const fs::path folder = NewFolder(test_case);
    share_target::QueueSharedItem(
        share_target::ReadSharedItem(package.GetView()), folder);

    const std::vector<fs::path> files = Files(folder);
    Expect(files.size() == 1, test_case, "not exactly one file was queued");
    if (files.size() != 1) {
      return;
    }
    const fs::path queued = files.front();
    Expect(queued.parent_path().filename() == L"share_inbox" &&
               queued.extension() == L".json",
           test_case, "the file is not share_inbox/<id>.json");

    const std::string contents = Contents(queued);
    Expect(!contents.empty() && contents.front() == '{', test_case,
           "the file does not start with its object");
    const json::JsonObject share =
        json::JsonObject::Parse(winrt::to_hstring(contents));
    Expect(share.GetNamedNumber(L"version") == 1, test_case, "version");
    const std::wstring id(share.GetNamedString(L"shareId"));
    Expect(id.size() == 36 && queued.stem() == id, test_case,
           "the file is not named for its id");
    const std::wstring received(share.GetNamedString(L"receivedAt"));
    Expect(!received.empty() && received.back() == L'Z', test_case,
           "receivedAt is not UTC");
    Expect(Holds(share, L"text", text), test_case, "text");
    Expect(Holds(share, L"subject", subject), test_case, "subject");
    Expect(share.GetNamedValue(L"attachment").ValueType() ==
               json::JsonValueType::Null,
           test_case, "attachment");
  } catch (...) {
    Expect(false, test_case, "it threw");
  }
}

void ExpectRefused(const char* test_case,
                   const transfer::DataPackage& package) {
  const fs::path folder = NewFolder(test_case);
  bool refused = false;
  try {
    share_target::QueueSharedItem(
        share_target::ReadSharedItem(package.GetView()), folder);
  } catch (...) {
    refused = true;
  }
  Expect(refused, test_case, "it was not refused");
  Expect(Files(folder).empty(), test_case, "a file was left");
}

int CheckCases() {
  const std::wstring link = L"https://example.com/article";
  const foundation::Uri uri(link);
  {
    transfer::DataPackage package;
    package.SetText(L"Call the plumber");
    ExpectQueued("text", package, L"Call the plumber", std::nullopt);
  }
  {
    // Quotes, line breaks, an emoji and Hindi.
    const std::wstring text =
        L"Say \"hello\"\r\nthen \\ wave \U0001F44B \u0928\u092E\u0938\u094D"
        L"\u0924\u0947";
    transfer::DataPackage package;
    package.SetText(text);
    ExpectQueued("awkward-text", package, text, std::nullopt);
  }
  {
    transfer::DataPackage package;
    package.SetWebLink(uri);
    package.Properties().Title(L"An interesting article");
    ExpectQueued("link-with-title", package, link, L"An interesting article");
  }
  {
    transfer::DataPackage package;
// The format older apps share links in.
#pragma warning(push)
#pragma warning(disable : 4996)
    package.SetUri(uri);
#pragma warning(pop)
    ExpectQueued("older-uri", package, link, std::nullopt);
  }
  {
    transfer::DataPackage package;
    package.SetText(L"Read this");
    package.SetWebLink(uri);
    ExpectQueued("text-and-link", package, L"Read this\n" + link,
                 std::nullopt);
  }
  {
    transfer::DataPackage package;
    package.SetText(L"Read " + link + L" today");
    package.SetWebLink(uri);
    ExpectQueued("text-holding-the-link", package,
                 L"Read " + link + L" today", std::nullopt);
  }
  {
    transfer::DataPackage package;
    package.SetText(L"Call the plumber");
    package.Properties().Title(L"   ");
    ExpectQueued("blank-title", package, L"Call the plumber", std::nullopt);
  }
  {
    transfer::DataPackage package;
    ExpectRefused("nothing", package);
  }

  if (failures > 0) {
    return 1;
  }
  std::printf("Every share was read and queued as expected.\n");
  return 0;
}

}  // namespace

int wmain() {
  winrt::init_apartment(winrt::apartment_type::multi_threaded);
  return CheckCases();
}
