/// The port for opening the link a pushed Capture came from (issue #1205). A
/// journey overrides it with a recording fake.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/source_link_opener.dart';

final sourceLinkOpenerProvider = Provider<SourceLinkOpener>(
  (ref) => const PlatformSourceLinkOpener(),
);
