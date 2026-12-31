// Before any Windows Runtime header, which otherwise does not know classic COM.
#include <windows.h>

#include <unknwn.h>

#include <winrt/Windows.Foundation.h>

#include "share_reader.h"

#include <algorithm>
#include <cwctype>
#include <string>
#include <string_view>

namespace share_target {
namespace {

namespace transfer = winrt::Windows::ApplicationModel::DataTransfer;

// A value of nothing but spaces was not shared.
std::optional<std::wstring> NonBlank(std::wstring_view value) {
  const bool blank = std::all_of(value.begin(), value.end(), [](wchar_t c) {
    return std::iswspace(c) != 0;
  });
  if (blank) {
    return std::nullopt;
  }
  return std::wstring(value);
}

// The link as the sender wrote it, so that one already in the text is found.
std::optional<std::wstring> ReadLink(const transfer::DataPackageView& view) {
  if (view.Contains(transfer::StandardDataFormats::WebLink())) {
    return NonBlank(view.GetWebLinkAsync().get().RawUri());
  }
// Windows calls this format old, but older apps still share links in it.
#pragma warning(push)
#pragma warning(disable : 4996)
  if (view.Contains(transfer::StandardDataFormats::Uri())) {
    return NonBlank(view.GetUriAsync().get().RawUri());
  }
#pragma warning(pop)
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

  if (!item.text && !item.image) {
    winrt::throw_hresult(E_INVALIDARG);
  }
  return item;
}

}  // namespace share_target
