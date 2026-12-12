import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/capture/source_link_rules.dart';

const String _vectors = 'test/fixtures/source_link_vectors.txt';

void main() {
  group('the shared vectors', () {
    test('every allow line is allowed and every refuse line is refused', () {
      var checked = 0;
      for (final raw in File(_vectors).readAsLinesSync()) {
        final line = raw.trim();
        if (line.isEmpty || line.startsWith('#')) continue;
        final parts = line.split('\t');
        expect(parts, hasLength(2), reason: 'not <verdict><TAB><link>: $line');
        final (verdict, link) = (parts[0], parts[1]);
        final refusal = sourceLinkRefusal(link);
        if (verdict == 'allow') {
          expect(refusal, isNull, reason: 'refused: $link ($refusal)');
        } else {
          expect(verdict, 'refuse', reason: 'unknown verdict on: $line');
          expect(refusal, isNotNull, reason: 'allowed: $link');
        }
        checked++;
      }
      expect(checked, greaterThan(0), reason: 'no vectors were read');
    });
  });

  group('where Dart is stricter than Kotlin', () {
    test('an IPv6-literal host is refused', () {
      // `java.net.URI` allows it; Dart may only be stricter, so it does not.
      expect(sourceLinkRefusal('https://[::1]/path'), isNotNull);
    });

    test('a host with a trailing dot is refused', () {
      // Java allows `https://a.example./`; Dart may only be stricter.
      expect(sourceLinkRefusal('https://a.example./'), isNotNull);
    });

    test('a port a phone cannot use is refused', () {
      // Java allows any digits; Dart may only be stricter.
      expect(sourceLinkRefusal('https://a.example:70000/'), isNotNull);
      expect(sourceLinkRefusal('https://a.example:/x'), isNotNull);
    });
  });

  group('the rules Java holds a link to', () {
    test('a web link with no `//` after the scheme is refused', () {
      // Java reads `https:example.com` as a link with no host; a browser
      // reads it as `https://example.com/`.
      expect(sourceLinkRefusal('https:example.com'), isNotNull);
      expect(sourceLinkRefusal('https:/example.com/p'), isNotNull);
      expect(sourceLinkRefusal('http:a'), isNotNull);
      expect(sourceLinkRefusal('HTTPS:/a'), isNotNull);
    });

    test('a host with more than one label ends in a label that starts with a letter', () {
      expect(sourceLinkRefusal('https://example.1a/'), isNotNull);
      expect(sourceLinkRefusal('https://a.0x7f/'), isNotNull);
      expect(sourceLinkRefusal('https://a.1-a/'), isNotNull);
      // A host with one label is the sender's own business, as in Java.
      expect(sourceLinkRefusal('https://1a/'), isNull);
      expect(sourceLinkRefusal('https://localhost/'), isNull);
    });

    test('an app link may name no authority, but may not end at the `//`', () {
      // Java allows an empty authority when a path, a query or a fragment
      // follows the `//` (`myapp:///item/5`), and refuses a link that ends
      // right there (`myapp://`).
      expect(sourceLinkRefusal('myapp:///item/5'), isNull);
      expect(sourceLinkRefusal('myapp://?id=1'), isNull);
      expect(sourceLinkRefusal('myapp://'), isNotNull);
    });
  });

  group('the rules the vector file leaves to code', () {
    test('a link at the length limit is allowed, and over it is refused', () {
      const prefix = 'https://example.com/';
      final atLimit = '$prefix${'a' * (sourceLinkMaxLength - prefix.length)}';
      expect(atLimit.length, sourceLinkMaxLength);
      expect(sourceLinkRefusal(atLimit), isNull);

      final overLimit = '$prefix${'a' * (sourceLinkMaxLength - prefix.length + 1)}';
      expect(overLimit.length, sourceLinkMaxLength + 1);
      expect(sourceLinkRefusal(overLimit), isNotNull);
    });

    test('an empty link is refused', () {
      expect(sourceLinkRefusal(''), isNotNull);
    });
  });
}
