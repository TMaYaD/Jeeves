/// The rules a Capture's source link has to pass before Jeeves opens it.
///
/// The same five rules a push is held to when it arrives
/// (`PushedCaptureRequest.checkLink`, docs/PUSH_CAPTURE.md), run again here
/// because a link also reaches a Device by sync, export/import and the vault,
/// none of which pass the Android side. `sourceLinkRefusal` is pure, so the
/// widget and the opener can both ask it before touching the platform.
///
/// Dart's `Uri.parse` is more lenient than `java.net.URI`: it percent-encodes
/// or accepts what Java refuses, and it cannot say why Java said no. So the
/// link is read here the way Java reads it — scheme, then authority, then
/// host and port — and a link Java would refuse is refused here too. Where the
/// two differ, this check may only be stricter: it refuses an IPv6-literal
/// host and a trailing dot in a host, both of which Java allows.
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

/// Characters `java.net.URI` refuses that Dart's parser would let through.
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
  final colon = link.indexOf(':');
  if (colon <= 0) {
    return 'the link is not absolute';
  }
  final scheme = link.substring(0, colon);
  if (!_isSchemeName(scheme)) {
    return 'the link is not a URI';
  }
  // Java's parser gives a fragment everything after the first `#`, and
  // refuses a `#` inside it (`https://a.example/#a#b`).
  if ('#'.allMatches(link).length > 1) {
    return 'the link is not a URI';
  }
  final body = _bodyBeforeFragment(link, colon + 1);
  final lowerScheme = scheme.toLowerCase();
  // 4. Not a scheme that can reach inside the phone.
  if (_refusedSchemes.contains(lowerScheme)) {
    return 'the link uses the refused scheme $lowerScheme';
  }
  if (!body.startsWith('//')) {
    // An opaque link (`mailto:a@example.com`) needs something after its colon:
    // Java refuses `mailto:` and `x:` outright.
    if (body.isEmpty) {
      return 'the link is not a URI';
    }
    // A web link with no `//` names no host in Java (`https:example.com`),
    // and a browser reads it as `https://example.com/`.
    if (lowerScheme == 'http' || lowerScheme == 'https') {
      return 'the link has no host';
    }
    return null;
  }
  // A web link names an authority. Another scheme may leave it empty when a
  // path, a query or a fragment follows the `//`, as Java allows
  // (`myapp:///item/5`).
  final authority = _authorityOf(body);
  if (authority.isEmpty) {
    // Java refuses a link that ends right after the `//` (`myapp://`): there
    // is nothing left to name. `colon + 3` is the length of `scheme://`.
    if (link.length == colon + 3) {
      return 'the link is not a URI';
    }
    if (lowerScheme == 'http' || lowerScheme == 'https') {
      return 'the link has no host';
    }
    return null;
  }
  // 5. A web link names a plain host and carries no credentials
  // (`https://bank.com@evil.example`).
  if (lowerScheme == 'http' || lowerScheme == 'https') {
    if (authority.contains('@')) {
      return 'the link carries a user name or password';
    }
    final host = _hostOf(authority);
    if (host == null) {
      return 'the link has no host';
    }
    final port = _portOf(authority);
    if (port != null && !_isValidPort(port)) {
      return 'the link has no host';
    }
    if (!_isPlainHost(host)) {
      return 'the link has no host';
    }
  }
  return null;
}

/// Everything between the scheme's colon and the fragment.
String _bodyBeforeFragment(String link, int start) {
  final hash = link.indexOf('#', start);
  return hash < 0 ? link.substring(start) : link.substring(start, hash);
}

/// The authority of a hierarchical link: what sits between `//` and the
/// path, the query or the fragment.
String _authorityOf(String body) {
  var end = body.length;
  for (var index = 2; index < body.length; index++) {
    final character = body[index];
    if (character == '/' || character == '?' || character == '#') {
      end = index;
      break;
    }
  }
  return body.substring(2, end);
}

/// The host of an authority, or null when the authority carries no host
/// (`a.example:-1`, `a.example:99999999999`).
String? _hostOf(String authority) {
  final colon = authority.lastIndexOf(':');
  if (colon < 0) return authority.isEmpty ? null : authority;
  final host = authority.substring(0, colon);
  return host.isEmpty ? null : host;
}

/// The port of an authority, or null when it carries none.
String? _portOf(String authority) {
  final colon = authority.lastIndexOf(':');
  if (colon < 0) return null;
  return authority.substring(colon + 1);
}

/// A scheme name: a letter, then letters, digits, `+`, `-` or `.`.
bool _isSchemeName(String scheme) {
  if (scheme.isEmpty) return false;
  if (!_isAsciiLetter(scheme.codeUnitAt(0))) return false;
  for (var index = 1; index < scheme.length; index++) {
    final unit = scheme.codeUnitAt(index);
    final isDigit = unit >= 0x30 && unit <= 0x39;
    final isAllowed = unit == 0x2B || unit == 0x2D || unit == 0x2E;
    if (!isDigit && !isAllowed && !_isAsciiLetter(unit)) return false;
  }
  return true;
}

bool _isAsciiLetter(int unit) =>
    (unit >= 0x41 && unit <= 0x5A) || (unit >= 0x61 && unit <= 0x7A);

bool _isHexDigit(int unit) =>
    (unit >= 0x30 && unit <= 0x39) || // 0-9
    (unit >= 0x41 && unit <= 0x46) || // A-F
    (unit >= 0x61 && unit <= 0x66); // a-f

/// A port: digits only, and a value a phone can use.
bool _isValidPort(String port) {
  if (port.isEmpty) return false;
  for (final unit in port.codeUnits) {
    if (unit < 0x30 || unit > 0x39) return false;
  }
  return int.tryParse(port) != null && int.parse(port) <= 65535;
}

/// A host Java would name: an IPv4 address, or a domain name.
///
/// `java.net.URI` reads a host whose last label is all digits as an attempt
/// at an IPv4 address, and leaves the host empty when the attempt fails
/// (`https://example.123/`, `https://0x7f.1/`, `https://1.2.3/`). With more
/// than one label the last label has to start with a letter, or the host is
/// empty (`https://example.1a/`, `https://a.0x7f/`). A host with an
/// underscore, an empty label or a character a domain name may not carry
/// fails the same way.
bool _isPlainHost(String host) {
  if (host.isEmpty) return false;
  if (_isIpv4Address(host)) return true;
  final labels = host.split('.');
  for (final label in labels) {
    if (label.isEmpty) return false;
    if (label.startsWith('-') || label.endsWith('-')) return false;
    for (final unit in label.codeUnits) {
      final isDigit = unit >= 0x30 && unit <= 0x39;
      final isLetter =
          (unit >= 0x41 && unit <= 0x5A) || (unit >= 0x61 && unit <= 0x7A);
      if (!isDigit && !isLetter && unit != 0x2D) return false;
    }
  }
  final lastLabel = labels.last;
  if (labels.length > 1) {
    // Java reads the last label of a host with more than one label as a
    // domain name, and it has to start with a letter. A label that starts
    // with a digit is read as an IPv4 attempt that fails, and the host is
    // left empty (`https://example.1a/`, `https://a.0x7f/`).
    if (!_isAsciiLetter(lastLabel.codeUnitAt(0))) return false;
  }
  // A last label of only digits is read as an IPv4 address, and a broken one
  // leaves the host empty.
  for (final unit in lastLabel.codeUnits) {
    if (unit < 0x30 || unit > 0x39) return true;
  }
  return false;
}

/// Whether [host] is a dotted-quad IPv4 address, each part 0 to 255.
bool _isIpv4Address(String host) {
  final parts = host.split('.');
  if (parts.length != 4) return false;
  for (final part in parts) {
    if (part.isEmpty || part.length > 3) return false;
    for (final unit in part.codeUnits) {
      if (unit < 0x30 || unit > 0x39) return false;
    }
    if (int.parse(part) > 255) return false;
  }
  return true;
}
