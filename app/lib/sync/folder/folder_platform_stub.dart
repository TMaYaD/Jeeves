/// The web half of the folder platform: there is no folder to sync through.
library;

import 'folder_platform.dart';

FolderPlatform createFolderPlatform() => const UnavailableFolderPlatform();
