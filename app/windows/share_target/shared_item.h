#ifndef SHARE_TARGET_SHARED_ITEM_H_
#define SHARE_TARGET_SHARED_ITEM_H_

#include <cstdint>
#include <optional>
#include <string>
#include <vector>

namespace share_target {

struct SharedImage {
  std::vector<uint8_t> bytes;
  // What the sender says it is; the queue decides what to call it.
  std::wstring content_type;
};

// What one share holds that Jeeves takes. An absent value was not shared.
struct SharedItem {
  std::optional<std::wstring> text;
  std::optional<std::wstring> subject;
  std::optional<SharedImage> image;
};

}  // namespace share_target

#endif  // SHARE_TARGET_SHARED_ITEM_H_
