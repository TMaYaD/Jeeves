/// A folder the person picked on Linux or Windows.
///
/// There the path is all it takes to reach the folder again, after a restart
/// too. It names the folder for this device only and is not specific to the
/// vault.
library;

import 'package:file_picker/file_picker.dart';

/// Show the folder picker; the folder's path, or null if cancelled.
Future<String?> pickDesktopFolder() async {
  // Without a title, the Linux dialog is headed "flutter picker".
  final picked =
      await FilePicker.pickDirectory(dialogTitle: 'Choose a folder');
  return picked?.toFilePath();
}
