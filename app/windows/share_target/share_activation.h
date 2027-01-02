#ifndef SHARE_TARGET_SHARE_ACTIVATION_H_
#define SHARE_TARGET_SHARE_ACTIVATION_H_

namespace share_target {

enum class ShareOutcome {
  // Windows did not start this process with a share: start the app as usual.
  kNotAShare,
  kAdded,
  kFailed,
};

// Queues what another app shared, if that is why Windows started this process,
// and tells Windows how it went. Never throws.
//
// Windows answers what started the process only once, so call this first and
// once.
ShareOutcome ReceiveShare() noexcept;

}  // namespace share_target

#endif  // SHARE_TARGET_SHARE_ACTIVATION_H_
