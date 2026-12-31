// Before any Windows Runtime header, which otherwise does not know classic COM.
#include <windows.h>

#include <appmodel.h>
#include <unknwn.h>

#include <winrt/Windows.ApplicationModel.Activation.h>
#include <winrt/Windows.ApplicationModel.DataTransfer.ShareTarget.h>
#include <winrt/Windows.ApplicationModel.DataTransfer.h>
#include <winrt/Windows.ApplicationModel.h>
#include <winrt/Windows.Foundation.h>

#include <thread>

#include "share_activation.h"
#include "share_queue.h"
#include "share_reader.h"

namespace share_target {
namespace {

namespace app_model = winrt::Windows::ApplicationModel;
namespace activation = winrt::Windows::ApplicationModel::Activation;
namespace sharing = winrt::Windows::ApplicationModel::DataTransfer::ShareTarget;

// Windows offers a share only to an installed, packaged app.
bool IsPackaged() {
  UINT32 length = 0;
  return ::GetCurrentPackageFullName(&length, nullptr) !=
         APPMODEL_ERROR_NO_PACKAGE;
}

// The share this process was started with, or null.
sharing::ShareOperation StartingShare() noexcept {
  try {
    const auto arguments = app_model::AppInstance::GetActivatedEventArgs();
    if (arguments &&
        arguments.Kind() == activation::ActivationKind::ShareTarget) {
      return arguments.as<activation::ShareTargetActivatedEventArgs>()
          .ShareOperation();
    }
  } catch (...) {
    // Then there is no share to take, and the app starts as usual.
  }
  return nullptr;
}

ShareOutcome QueueStartingShare() noexcept {
  const sharing::ShareOperation share = StartingShare();
  if (!share) {
    return ShareOutcome::kNotAShare;
  }
  try {
    share.ReportStarted();
    const SharedItem item = ReadSharedItem(share.Data());
    share.ReportDataRetrieved();
    QueueSharedItem(item, AppFolder());
  } catch (...) {
    try {
      share.ReportError(L"Couldn't add to Inbox");
    } catch (...) {
      // The message the user is shown says so too.
    }
    return ShareOutcome::kFailed;
  }
  try {
    share.ReportCompleted();
  } catch (...) {
    // The item is queued, so it is added all the same.
  }
  return ShareOutcome::kAdded;
}

}  // namespace

ShareOutcome ReceiveShare() noexcept {
  if (!IsPackaged()) {
    return ShareOutcome::kNotAShare;
  }
  // A thread of its own, in a multithreaded apartment: the main thread stays as
  // Flutter needs it, the reads may wait, and the ShareOperation stays on one
  // thread.
  ShareOutcome outcome = ShareOutcome::kNotAShare;
  std::thread receiver([&outcome]() {
    try {
      winrt::init_apartment(winrt::apartment_type::multi_threaded);
    } catch (...) {
      return;
    }
    outcome = QueueStartingShare();
    // Nothing made in this apartment may outlive it.
    winrt::clear_factory_cache();
    winrt::uninit_apartment();
  });
  receiver.join();
  return outcome;
}

}  // namespace share_target
