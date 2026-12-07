/// The rules a Capture's source link has to pass before Jeeves opens it.
///
/// The same five rules a push is held to when it arrives
/// (`PushedCaptureRequest.checkLink`, docs/PUSH_CAPTURE.md), run again here
/// because a link also reaches a Device by sync, export/import and the vault,
/// none of which pass the Android side. `sourceLinkRefusal` is pure, so the
/// widget and the opener can both ask it before touching the platform.
///
/// Dart's `Uri.parse` is more lenient than `java.net.URI`: it percent-encodes
/// or accepts what Java refuses. So the characters and escapes Java rejects are
/// refused here explicitly, before parsing, and the host rule is spelled out
/// rather than read off `Uri.host`. Where the two differ, this check may only
/// be stricter — it refuses an IPv6-literal host, which Java allows.
library;

/// The most a link may be, in characters — the push limit.
const int sourceLinkMaxLength = 2048;

/// Schemes that can start a hidden app component, read private files or run
/// script. Everything else is allowed: chat and mail apps use their own
/// (`slack:`, `tg:`, `mailto:`, `tel:`).
const Set<String> _refusedSchemes = {
  'intent',
  'android-app',
  'android.resource',
  'file',
  'content',
  'javascript',
  'vbscript',
  'data',
  'blob',
  'about',
  'jar',
};

/// Characters `java.net.URI` refuses that Dart's parser would take.
const String _charactersJavaRefuses = '"<>\\^`{|}[]';

/// Why [link] may not be opened, or null when it may.
String? sourceLinkRefusal(String link) {
  if (link.length > sourceLinkMaxLength) {
    return 'the link is over $sourceLinkMaxLength characters';
  }
  // 1. Printable ASCII without spaces. An international host name has to
  // arrive in its `xn--` form, so look-alike letters cannot hide a host.
  for (final unit in link.codeUnits) {
    if (unit < 0x21 || unit > 0x7E) {
      return 'the link has a character outside printable ASCII';
    }
  }
  // 2. What Java's parser refuses and Dart's would let through.
  for (final character in link.split('')) {
    if (_charactersJavaRefuses.contains(character)) {
      return 'the link has a character a URI may not carry';
    }
  }
  for (var index = 0; index < link.length; index++) {
    if (link[index] != '%') continue;
    if (index + 2 >= link.length ||
        !_isHexDigit(link.codeUnitAt(index + 1)) ||
        !_isHexDigit(link.codeUnitAt(index + 2))) {
      return 'the link has a broken percent escape';
    }
  }
  // 3. Parses, and is absolute.
  final Uri uri;
  try {
    uri = Uri.parse(link);
  } on FormatException {
    return 'the link is not a URI';
  }
  if (!uri.hasScheme) {
    return 'the link is not absolute';
  }
  // 4. Not a scheme that can reach inside the phone.
  final scheme = uri.scheme.toLowerCase();
  if (_refusedSchemes.contains(scheme)) {
    return 'the link uses the refused scheme $scheme';
  }
  // 5. A web link names a plain host and carries no credentials
  // (`https://bank.com@evil.example`).
  if (scheme == 'http' || scheme == 'https') {
    if (uri.userInfo.isNotEmpty) {
      return 'the link carries a user name or password';
    }
    if (!_isPlainHost(uri.host)) {
      return 'the link has no host';
    }
  }
  return null;
}

bool _isHexDigit(int unit) =>
    (unit >= 0x30 && unit <= 0x39) || // 0-9
    (unit >= 0x41 && unit <= 0x46) || // A-F
    (unit >= 0x61 && unit <= 0x66); // a-f

/// A host made of dot-separated labels of letters, digits and inner hyphens.
///
/// `under_score.example` and an IPv6 literal both fail, as does an empty host.
bool _isPlainHost(String host) {
  if (host.isEmpty) return false;
  for (final label in host.split('.')) {
    if (label.isEmpty) return false;
    if (label.startsWith('-') || label.endsWith('-')) return false;
    for (final unit in label.codeUnits) {
      final isDigit = unit >= 0x30 && unit <= 0x39;
      final isLetter =
          (unit >= 0x41 && unit <= 0x5A) || (unit >= 0x61 && unit <= 0x7A);
      if (!isDigit && !isLetter && unit != 0x2D) return false;
    }
  }
  return true;
}
