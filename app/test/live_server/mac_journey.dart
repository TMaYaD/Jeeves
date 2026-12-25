/// What the real Mac app and the device without a screen beside it make, so
/// that each can look for what the other made (issue #1440).
///
/// `integration_test/macos_sync_journey.dart` drives the app and
/// `second_device_test.dart` is the other device; `infra/ci/macos-sync-check.sh`
/// takes turns between them.
library;

/// Made on the Mac before it has an account: a Capture left in the Inbox, one
/// that is clarified, and the Outcome it became, on Next and on today's plan.
const String macCapture = 'Buy oat milk';
const String macClarifiedCapture = 'insurance thing';
const String macOutcome = 'Car insurance renewed';

/// Made on the Mac while the server is unreachable.
const String offlineCapture = 'Call the plumber';
const String offlineClarifiedCapture = 'passport thing';
const String offlineOutcome = 'Passport renewed';

/// Made on the other device while the Mac app is open.
const String otherDeviceCapture = 'Book the train';
