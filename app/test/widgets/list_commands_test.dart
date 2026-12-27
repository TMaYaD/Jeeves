/// The keys the app listens for on each platform (#1443).
///
/// The table is a pure function of the platform, so every row can be read
/// without a widget. What the keys do is checked in `app_shell_test.dart`,
/// which presses the real keys through the real shell, and in
/// `list_shortcuts_journey_test.dart`, which runs the real Inbox.
library;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/widgets/list_commands.dart';

/// The name of [activator] the way the table writes it: `Ctrl+K`, `⌘N`, `/`.
String _nameOf(ShortcutActivator activator) => switch (activator) {
      SingleActivator(:final trigger, :final control, :final meta) =>
        '${meta ? '⌘' : ''}${control ? 'Ctrl+' : ''}${trigger.keyLabel}',
      CharacterActivator(:final character) => character,
      _ => throw ArgumentError('unexpected activator: $activator'),
    };

/// Whether [activator] fires again while its key is held down.
bool _repeats(ShortcutActivator activator) => switch (activator) {
      SingleActivator(:final includeRepeats) => includeRepeats,
      CharacterActivator(:final includeRepeats) => includeRepeats,
      _ => throw ArgumentError('unexpected activator: $activator'),
    };

void main() {
  group('the keys the app listens for', () {
    test('macOS app: / opens Search; the menu bar owns ⌘K and ⌘N', () {
      final keys = listShortcutKeysFor(TargetPlatform.macOS, isWeb: false);

      expect(keys.search.map(_nameOf), ['/'],
          reason: '⌘K belongs to the menu bar, so the app never sees it twice');
      expect(keys.capture, isEmpty,
          reason: '⌘N belongs to the menu bar');
      expect(keys.drawerHint, '⌘K');
    });

    test('Linux: Ctrl+K and / open Search, Ctrl+N opens Capture', () {
      final keys = listShortcutKeysFor(TargetPlatform.linux, isWeb: false);

      expect(keys.search.map(_nameOf), ['Ctrl+K', '/']);
      expect(keys.capture.map(_nameOf), ['Ctrl+N']);
      expect(keys.drawerHint, 'Ctrl+K');
    });

    test('Windows: Ctrl+K and / open Search, Ctrl+N opens Capture', () {
      final keys = listShortcutKeysFor(TargetPlatform.windows, isWeb: false);

      expect(keys.search.map(_nameOf), ['Ctrl+K', '/']);
      expect(keys.capture.map(_nameOf), ['Ctrl+N']);
      expect(keys.drawerHint, 'Ctrl+K');
    });

    test('Android: Ctrl+K and / open Search, and there is no Capture key', () {
      final keys = listShortcutKeysFor(TargetPlatform.android, isWeb: false);

      expect(keys.search.map(_nameOf), ['Ctrl+K', '/']);
      expect(keys.capture, isEmpty);
      expect(keys.drawerHint, 'Ctrl+K');
    });

    test('iOS: Ctrl+K and / open Search, and there is no Capture key', () {
      final keys = listShortcutKeysFor(TargetPlatform.iOS, isWeb: false);

      expect(keys.search.map(_nameOf), ['Ctrl+K', '/']);
      expect(keys.capture, isEmpty);
      expect(keys.drawerHint, 'Ctrl+K');
    });

    test('a Mac browser: Ctrl+K and / open Search, and there is no Capture key',
        () {
      // The browser owns ⌘N and ⌘K, and no menu bar carries them for us.
      final keys = listShortcutKeysFor(TargetPlatform.macOS, isWeb: true);

      expect(keys.search.map(_nameOf), ['Ctrl+K', '/']);
      expect(keys.capture, isEmpty);
      expect(keys.drawerHint, 'Ctrl+K');
    });

    test('a Linux browser: Ctrl+K and / open Search, and there is no Capture key',
        () {
      // The browser owns Ctrl+N for a new window, whatever system it runs on.
      final keys = listShortcutKeysFor(TargetPlatform.linux, isWeb: true);

      expect(keys.search.map(_nameOf), ['Ctrl+K', '/']);
      expect(keys.capture, isEmpty);
      expect(keys.drawerHint, 'Ctrl+K');
    });

    test('a Windows browser: Ctrl+K and / open Search, and there is no '
        'Capture key', () {
      final keys = listShortcutKeysFor(TargetPlatform.windows, isWeb: true);

      expect(keys.search.map(_nameOf), ['Ctrl+K', '/']);
      expect(keys.capture, isEmpty);
      expect(keys.drawerHint, 'Ctrl+K');
    });

    test('a held key opens nothing a second time', () {
      for (final (platform, isWeb) in const [
        (TargetPlatform.macOS, false),
        (TargetPlatform.linux, false),
        (TargetPlatform.windows, false),
        (TargetPlatform.android, false),
        (TargetPlatform.iOS, false),
        (TargetPlatform.macOS, true),
        (TargetPlatform.linux, true),
        (TargetPlatform.windows, true),
      ]) {
        final keys = listShortcutKeysFor(platform, isWeb: isWeb);
        expect([...keys.search, ...keys.capture].map(_repeats),
            everyElement(isFalse),
            reason: 'holding a key must not reopen the screen it just opened');
      }
    });
  });

  test('the menu bar keys are ⌘K for Search and ⌘N for Capture', () {
    expect(_nameOf(macSearchShortcut), '⌘K');
    expect(_nameOf(macCaptureShortcut), '⌘N');
  });
}
