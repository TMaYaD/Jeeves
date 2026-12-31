#ifndef SHARE_TARGET_SHARE_QUEUE_H_
#define SHARE_TARGET_SHARE_QUEUE_H_

#include <filesystem>

#include "shared_item.h"

namespace share_target {

// The folder the app keeps its data in: what `getApplicationSupportDirectory()`
// gives the Dart side, from the CompanyName and ProductName in Runner.rc. In
// the installed app Windows redirects it into the package's own folder.
std::filesystem::path AppFolder();

// Queues `item` under `folder` for the app to take in, and throws if it cannot.
//
// Writes `share_inbox/<id>.json`, version 1, as the fixtures in
// `app/test/fixtures/share_inbox/` show, and any image to
// `capture_attachments/<id>.<extension>` before it. The extension comes from a
// fixed list of image types, never from a name the sender gave. The JSON file
// appears by a rename once both are on the disk, so the app never reads half of
// a share.
void QueueSharedItem(const SharedItem& item,
                     const std::filesystem::path& folder);

}  // namespace share_target

#endif  // SHARE_TARGET_SHARE_QUEUE_H_
