#ifndef SHARE_TARGET_SHARE_READER_H_
#define SHARE_TARGET_SHARE_READER_H_

#include <winrt/Windows.ApplicationModel.DataTransfer.h>

#include "shared_item.h"

namespace share_target {

// Reads what Jeeves takes from a share: the text, a link on a line below it if
// the text does not hold it already, the title as the subject, and one image,
// the first among shared files or else a shared bitmap. Throws if there is
// nothing to take; a title alone, or files that are not images, are nothing.
//
// Waits for the sender, so the calling thread must be in a multithreaded
// apartment. Never logs what it reads.
SharedItem ReadSharedItem(
    const winrt::Windows::ApplicationModel::DataTransfer::DataPackageView&
        view);

}  // namespace share_target

#endif  // SHARE_TARGET_SHARE_READER_H_
