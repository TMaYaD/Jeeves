/// What the real desktop app and the device without a screen beside it make, so
/// that each can look for what the other made (issues #1440, #1473).
///
/// `integration_test/sync_journey.dart` drives the app and
/// `second_device_test.dart` is the other device; `infra/ci/macos-sync-check.sh`
/// takes turns between them.
library;

/// Made in the app before it has an account: a Capture left in the Inbox, one
/// that is clarified, and the Outcome it became, on Next and on today's plan.
const String firstCapture = 'Buy oat milk';
const String firstClarifiedCapture = 'insurance thing';
const String firstOutcome = 'Car insurance renewed';

/// Made in the app while the server is unreachable.
const String offlineCapture = 'Call the plumber';
const String offlineClarifiedCapture = 'passport thing';
const String offlineOutcome = 'Passport renewed';

/// Made on the other device while the app is open.
const String otherDeviceCapture = 'Book the train';
