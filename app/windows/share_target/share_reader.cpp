// Before any Windows Runtime header, which otherwise does not know classic COM.
#include <windows.h>

#include <unknwn.h>

#include <shcore.h>

#include <winrt/Windows.Foundation.Collections.h>
#include <winrt/Windows.Foundation.h>
#include <winrt/Windows.Storage.Streams.h>
#include <winrt/Windows.Storage.h>

#include "share_reader.h"

#include <cwchar>
#include <string>
#include <string_view>
#include <utility>
#include <vector>

namespace share_target {
namespace {

namespace transfer = winrt::Windows::ApplicationModel::DataTransfer;
namespace storage = winrt::Windows::Storage;
namespace streams = winrt::Windows::Storage::Streams;

// What Dart's `String.trim()` removes. The app takes a value of nothing else as
// empty, so it must not be queued as though it held something.
constexpr std::wstring_view kBlank =
    L"\t\n\v\f\r \u0085\u00A0\u1680\u2000\u2001\u2002\u2003\u2004\u2005"
    L"\u2006\u2007\u2008\u2009\u200A\u2028\u2029\u202F\u205F\u3000\uFEFF";

// A value of nothing but blanks was not shared.
std::optional<std::wstring> NonBlank(std::wstring_view value) {
  if (value.find_first_not_of(kBlank) == std::wstring_view::npos) {
    return std::nullopt;
  }
  return std::wstring(value);
}

// A sender can offer a format and then hand over nothing. Calling a method on
// that null object is an access violation, which no `catch` stops, so every
// object read from the sender is checked and a null one counts as absent.

// The link as the sender wrote it, so that one already in the text is found.
std::optional<std::wstring> ReadLink(const transfer::DataPackageView& view) {
  if (view.Contains(transfer::StandardDataFormats::WebLink())) {
    if (const auto link = view.GetWebLinkAsync().get()) {
      return NonBlank(link.RawUri());
    }
  }
// Windows calls this format old, but older apps still share links in it.
#pragma warning(push)
#pragma warning(disable : 4996)
  if (view.Contains(transfer::StandardDataFormats::Uri())) {
    if (const auto link = view.GetUriAsync().get()) {
      return NonBlank(link.RawUri());
    }
  }
#pragma warning(pop)
  return std::nullopt;
}

// Every byte of an image the sender offers as a stream.
std::vector<uint8_t> ReadBytes(
    const streams::IRandomAccessStreamWithContentType& source) {
  winrt::com_ptr<IStream> stream;
  winrt::check_hresult(::CreateStreamOverRandomAccessStream(
      winrt::get_unknown(source), IID_PPV_ARGS(stream.put())));
  std::vector<uint8_t> bytes;
  std::vector<uint8_t> chunk(1 << 16);
  for (;;) {
    ULONG read = 0;
    winrt::check_hresult(stream->Read(
        chunk.data(), static_cast<ULONG>(chunk.size()), &read));
    if (read == 0) {
      return bytes;
    }
    bytes.insert(bytes.end(), chunk.begin(), chunk.begin() + read);
  }
}

// The first shared file that is an image, or else the shared bitmap. An image
// of no bytes counts as absent.
std::optional<SharedImage> ReadImage(const transfer::DataPackageView& view) {
  if (view.Contains(transfer::StandardDataFormats::StorageItems())) {
    if (const auto entries = view.GetStorageItemsAsync().get()) {
      for (const auto& entry : entries) {
        const auto file = entry.try_as<storage::StorageFile>();
        if (!file) {
          continue;
        }
        const winrt::hstring type = file.ContentType();
        if (::_wcsnicmp(type.c_str(), L"image/", 6) != 0) {
          continue;
        }
        if (const auto stream = file.OpenReadAsync().get()) {
          std::vector<uint8_t> bytes = ReadBytes(stream);
          if (!bytes.empty()) {
            return SharedImage{std::move(bytes), std::wstring(type)};
          }
        }
      }
    }
  }
  if (view.Contains(transfer::StandardDataFormats::Bitmap())) {
    if (const auto bitmap = view.GetBitmapAsync().get()) {
      if (const auto stream = bitmap.OpenReadAsync().get()) {
        std::vector<uint8_t> bytes = ReadBytes(stream);
        if (!bytes.empty()) {
          return SharedImage{std::move(bytes),
                             std::wstring(stream.ContentType())};
        }
      }
    }
  }
  return std::nullopt;
}

}  // namespace

SharedItem ReadSharedItem(const transfer::DataPackageView& view) {
  SharedItem item;
  if (view.Contains(transfer::StandardDataFormats::Text())) {
    item.text = NonBlank(view.GetTextAsync().get());
  }
  const std::optional<std::wstring> link = ReadLink(view);
  if (link) {
    if (!item.text) {
      item.text = link;
    } else if (item.text->find(*link) == std::wstring::npos) {
      *item.text += L"\n" + *link;
    }
  }
  item.subject = NonBlank(view.Properties().Title());
  item.image = ReadImage(view);

  if (!item.text && !item.image) {
    winrt::throw_hresult(E_INVALIDARG);
  }
  return item;
}

}  // namespace share_target
