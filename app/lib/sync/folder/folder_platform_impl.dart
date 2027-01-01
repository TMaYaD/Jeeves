/// The platform's [FolderPlatform], chosen at build time
/// (docs/ARCHITECTURE.md § "Platform I/O Adapters"): `dart:io` → Android's
/// picker on Android, the Mac's on the Mac; otherwise → none.
library;

export 'folder_platform_stub.dart' if (dart.library.io) 'folder_platform_io.dart';
