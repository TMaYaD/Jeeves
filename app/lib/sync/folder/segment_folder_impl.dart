/// The platform's [SegmentFolder] over a path, chosen at build time
/// (docs/ARCHITECTURE.md § "Platform I/O Adapters", the rule `vault_folder_impl.dart`
/// follows): `dart:io` → a plain directory; otherwise → throws
/// [UnsupportedError].
library;

export 'segment_folder_stub.dart' if (dart.library.io) 'segment_folder_io.dart';
