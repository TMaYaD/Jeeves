// Checks what `jeeves.exe` does with a share, on Windows, with a real
// `DataPackage` in place of another app's.
//
//   share_check    reads and queues each kind of share into a temporary folder
//                  and compares what it queued; exit code 1 names what failed
//   share_check queue <text|link|image> <value> <result file>
//                  reads and queues one share, of the text, the link or the
//                  image file named, into the app's own folder, and writes `ok`
//                  or what failed to the result file. Run inside the installed
//                  package, so that Windows redirects its files as the app's.
//   share_check offer <text>
//                  opens a window and Windows' own share sheet on it, offering
//                  the text as any app's Share button would. It closes itself
//                  after a minute.
//
// Built by `cmake --build <build folder> --config Release --target share_check`.

// Before any Windows Runtime header, which otherwise does not know classic COM.
#include <windows.h>

#include <unknwn.h>

#include <shobjidl_core.h>

#include <winrt/Windows.ApplicationModel.DataTransfer.h>
#include <winrt/Windows.Data.Json.h>
#include <winrt/Windows.Foundation.Collections.h>
#include <winrt/Windows.Foundation.h>
#include <winrt/Windows.Storage.Streams.h>
#include <winrt/Windows.Storage.h>

#include <cstdio>
#include <filesystem>
#include <fstream>
#include <iterator>
#include <optional>
#include <string>
#include <system_error>
#include <utility>
#include <vector>

#include "share_queue.h"
#include "share_reader.h"

namespace {

namespace foundation = winrt::Windows::Foundation;
namespace transfer = winrt::Windows::ApplicationModel::DataTransfer;
namespace json = winrt::Windows::Data::Json;
namespace storage = winrt::Windows::Storage;
namespace streams = winrt::Windows::Storage::Streams;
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

// What an image is expected to be queued as.
struct QueuedImage {
  std::string bytes;
  std::wstring extension;
  std::wstring mime_type;
};

// A PNG's first bytes and then enough others that it is read in several parts.
std::string ImageBytes() {
  std::string bytes("\x89PNG\r\n\x1a\n", 8);
  for (int i = 0; i < 200000; ++i) {
    bytes.push_back(static_cast<char>(i % 251));
  }
  return bytes;
}

storage::StorageFile NewFile(const fs::path& folder, const wchar_t* name,
                             const std::string& contents) {
  const fs::path file = folder / name;
  std::ofstream(file, std::ios::binary) << contents;
  return storage::StorageFile::GetFileFromPathAsync(file.wstring()).get();
}

void SetFiles(const transfer::DataPackage& package,
              std::vector<storage::IStorageItem> files) {
  package.SetStorageItems(
      winrt::single_threaded_vector<storage::IStorageItem>(std::move(files)));
}

// A bitmap held in memory, which says nothing of what kind it is.
void SetBitmap(const transfer::DataPackage& package,
               const std::string& contents) {
  const streams::InMemoryRandomAccessStream stream;
  const streams::DataWriter writer(stream);
  const auto* bytes = reinterpret_cast<const uint8_t*>(contents.data());
  writer.WriteBytes({bytes, bytes + contents.size()});
  writer.StoreAsync().get();
  writer.DetachStream();
  stream.Seek(0);
  package.SetBitmap(
      streams::RandomAccessStreamReference::CreateFromStream(stream));
}

// Reads `package` as `jeeves.exe` would, queues it, and compares what was
// queued.
void ExpectQueued(const char* test_case, const transfer::DataPackage& package,
                  const std::optional<std::wstring>& text,
                  const std::optional<std::wstring>& subject,
                  const std::optional<QueuedImage>& image = std::nullopt) {
  try {
    const fs::path folder = NewFolder(test_case);
    share_target::QueueSharedItem(
        share_target::ReadSharedItem(package.GetView()), folder);

    const std::vector<fs::path> files = Files(folder);
    const size_t expected_files = image ? 2 : 1;
    Expect(files.size() == expected_files, test_case,
           "the wrong number of files was queued");
    const std::vector<fs::path> queue = Files(folder / L"share_inbox");
    Expect(queue.size() == 1 && queue.front().extension() == L".json",
           test_case, "the queue is not one share_inbox/<id>.json");
    if (files.size() != expected_files || queue.size() != 1) {
      return;
    }
    const fs::path queued = queue.front();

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
    if (!image) {
      Expect(share.GetNamedValue(L"attachment").ValueType() ==
                 json::JsonValueType::Null,
             test_case, "attachment");
      return;
    }
    const json::JsonObject attachment = share.GetNamedObject(L"attachment");
    const std::wstring name = id + L"." + image->extension;
    Expect(std::wstring_view(attachment.GetNamedString(L"relativePath")) ==
               L"capture_attachments/" + name,
           test_case, "relativePath");
    Expect(std::wstring_view(attachment.GetNamedString(L"mimeType")) ==
               image->mime_type,
           test_case, "mimeType");
    Expect(Contents(folder / L"capture_attachments" / name) == image->bytes,
           test_case, "the image is not the one shared");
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
  const std::string image = ImageBytes();
  const QueuedImage png = {image, L"png", L"image/png"};
  {
    const fs::path sent = NewFolder("png-file-sent");
    transfer::DataPackage package;
    SetFiles(package, {NewFile(sent, L"photo.png", image)});
    ExpectQueued("png-file", package, std::nullopt, std::nullopt, png);
  }
  {
    transfer::DataPackage package;
    SetBitmap(package, image);
    ExpectQueued("bitmap", package, std::nullopt, std::nullopt,
                 QueuedImage{image, L"bin", L"image/*"});
  }
  {
    const fs::path sent = NewFolder("png-after-text-file-sent");
    transfer::DataPackage package;
    SetFiles(package, {NewFile(sent, L"notes.txt", "Not an image"),
                       NewFile(sent, L"photo.png", image)});
    ExpectQueued("png-after-text-file", package, std::nullopt, std::nullopt,
                 png);
  }
  {
    const fs::path sent = NewFolder("image-with-text-sent");
    transfer::DataPackage package;
    package.SetText(L"Look at this");
    SetFiles(package, {NewFile(sent, L"photo.png", image)});
    ExpectQueued("image-with-text", package, L"Look at this", std::nullopt,
                 png);
  }
  {
    const fs::path sent = NewFolder("only-a-text-file-sent");
    transfer::DataPackage package;
    SetFiles(package, {NewFile(sent, L"notes.txt", "Not an image")});
    ExpectRefused("only-a-text-file", package);
  }

  if (failures > 0) {
    return 1;
  }
  std::printf("Every share was read and queued as expected.\n");
  return 0;
}

// Queues one share where the app looks for it, and says how that went. Whoever
// started this does not wait for it, so the result file appears complete.
int QueueIntoApp(const std::wstring& kind, const std::wstring& value,
                 const fs::path& result_file) {
  std::string outcome = "ok";
  try {
    transfer::DataPackage package;
    if (kind == L"text") {
      package.SetText(value);
    } else if (kind == L"link") {
      package.SetWebLink(foundation::Uri(value));
    } else if (kind == L"image") {
      SetFiles(package,
               {storage::StorageFile::GetFileFromPathAsync(value).get()});
    } else {
      winrt::throw_hresult(E_INVALIDARG);
    }
    share_target::QueueSharedItem(
        share_target::ReadSharedItem(package.GetView()),
        share_target::AppFolder());
  } catch (const winrt::hresult_error& error) {
    outcome = "failed: " + winrt::to_string(error.message());
  } catch (...) {
    outcome = "failed";
  }

  fs::path temporary = result_file;
  temporary += L".tmp";
  std::ofstream(temporary, std::ios::binary) << outcome;
  std::error_code error;
  fs::rename(temporary, result_file, error);
  return outcome == "ok" && !error ? 0 : 1;
}

// Offers `text` through Windows' own share sheet, over a window of this
// program's, and keeps serving it until a minute has passed.
int Offer(const std::wstring& text) {
  constexpr UINT kGiveUpMs = 60000;

  WNDCLASSW window_class = {};
  window_class.lpfnWndProc = ::DefWindowProcW;
  window_class.hInstance = ::GetModuleHandleW(nullptr);
  window_class.lpszClassName = L"ShareCheckOffer";
  ::RegisterClassW(&window_class);
  const HWND window = ::CreateWindowExW(
      WS_EX_TOPMOST, window_class.lpszClassName, L"Share check",
      WS_OVERLAPPEDWINDOW | WS_VISIBLE, CW_USEDEFAULT, CW_USEDEFAULT, 400, 300,
      nullptr, nullptr, window_class.hInstance, nullptr);
  if (window == nullptr) {
    std::printf("No window to share from.\n");
    return 1;
  }
  ::SetTimer(window, 1, kGiveUpMs, nullptr);

  try {
    const auto interop = winrt::get_activation_factory<
        transfer::DataTransferManager, IDataTransferManagerInterop>();
    transfer::DataTransferManager manager{nullptr};
    winrt::check_hresult(interop->GetForWindow(
        window, winrt::guid_of<transfer::IDataTransferManager>(),
        winrt::put_abi(manager)));
    manager.DataRequested(
        [text](const transfer::DataTransferManager&,
               const transfer::DataRequestedEventArgs& arguments) {
          const transfer::DataPackage data = arguments.Request().Data();
          data.Properties().Title(L"Share check");
          data.SetText(text);
          std::printf("The sheet asked for what is shared.\n");
          std::fflush(stdout);
        });

    MSG message;
    // Until the minute is up: only this window's own timer ends it.
    while (::GetMessageW(&message, nullptr, 0, 0) > 0 &&
           !(message.hwnd == window && message.message == WM_TIMER &&
             message.wParam == 1)) {
      // Windows opens the sheet only over the foreground window, which a
      // click makes this one.
      if (message.hwnd == window && message.message == WM_LBUTTONUP) {
        std::printf("Clicked; in the foreground: %s.\n",
                    ::GetForegroundWindow() == window ? "yes" : "no");
        std::fflush(stdout);
        winrt::check_hresult(interop->ShowShareUIForWindow(window));
      }
      ::TranslateMessage(&message);
      ::DispatchMessageW(&message);
    }
  } catch (const winrt::hresult_error& error) {
    std::printf("The share sheet did not open: %s\n",
                winrt::to_string(error.message()).c_str());
    return 1;
  }
  return 0;
}

}  // namespace

int wmain(int argument_count, wchar_t** arguments) {
  if (argument_count == 3 && std::wstring_view(arguments[1]) == L"offer") {
    // A share sheet belongs to a window's thread.
    winrt::init_apartment(winrt::apartment_type::single_threaded);
    return Offer(arguments[2]);
  }
  winrt::init_apartment(winrt::apartment_type::multi_threaded);
  if (argument_count == 1) {
    return CheckCases();
  }
  if (argument_count == 5 && std::wstring_view(arguments[1]) == L"queue") {
    return QueueIntoApp(arguments[2], arguments[3], arguments[4]);
  }
  std::printf(
      "Usage: share_check [queue <text|link|image> <value> <result> | offer "
      "<text>]\n");
  return 1;
}
