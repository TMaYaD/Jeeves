/// The Mac menu bar (issue #1439).
///
/// The platform is mocked underneath the real `PlatformMenuBar`: the test reads
/// the menus the app sends to macOS, and picks an item the way macOS does, by
/// sending its id back.
@TestOn('!browser')
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/database/store_file_probe.dart';
import 'package:jeeves/database/store_schema.dart';
import 'package:jeeves/main.dart';
import 'package:jeeves/providers/build_version_provider.dart';
import 'package:jeeves/widgets/mac_menu_bar.dart';
import 'package:jeeves/widgets/list_commands.dart';

void main() {
  late List<MethodCall> menuCalls;
  late String? clipboard;

  final mac = TargetPlatformVariant.only(TargetPlatform.macOS);

  setUp(() {
    menuCalls = [];
    clipboard = null;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.menu, (call) async {
      menuCalls.add(call);
      return null;
    });
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      switch (call.method) {
        case 'Clipboard.setData':
          clipboard = (call.arguments as Map)['text'] as String?;
        case 'Clipboard.getData':
          return clipboard == null ? null : {'text': clipboard};
        case 'Clipboard.hasStrings':
          return {'value': clipboard?.isNotEmpty ?? false};
      }
      return null;
    });
  });

  tearDown(() {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.menu, null);
    messenger.setMockMethodCallHandler(SystemChannels.platform, null);
  });

  /// Every map in [node] that has [key], however the menus are nested.
  Iterable<Map<Object?, Object?>> mapsWith(Object? node, String key) sync* {
    if (node is Map) {
      if (node.containsKey(key)) yield node.cast<Object?, Object?>();
      for (final value in node.values) {
        yield* mapsWith(value, key);
      }
    } else if (node is List) {
      for (final value in node) {
        yield* mapsWith(value, key);
      }
    }
  }

  Object? sentMenus() =>
      menuCalls.lastWhere((call) => call.method == 'Menu.setMenus').arguments;

  Map<Object?, Object?> itemLabelled(String label) => mapsWith(
        sentMenus(),
        'label',
      ).singleWhere((item) => item['label'] == label);

  /// Picks [label] from the menu bar.
  Future<void> choose(WidgetTester tester, String label) async {
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      SystemChannels.menu.name,
      SystemChannels.menu.codec.encodeMethodCall(
        MethodCall('Menu.selectedCallback', itemLabelled(label)['id']),
      ),
      (_) {},
    );
    await tester.pumpAndSettle();
  }

  Future<TextEditingController> pumpTextField(WidgetTester tester) async {
    final controller = TextEditingController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MacMenuBar(
        child: MaterialApp(
          home: Scaffold(
            body: TextField(controller: controller, autofocus: true),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return controller;
  }

  /// Types [text] and waits past the undo history's throttle, so it is one
  /// step to undo.
  Future<void> type(WidgetTester tester, String text) async {
    await tester.enterText(find.byType(TextField), text);
    await tester.pump(const Duration(milliseconds: 600));
  }

  testWidgets('the menu bar has the standard menus', (tester) async {
    await pumpTextField(tester);

    final labels = mapsWith(sentMenus(), 'label').map((item) => item['label']);
    expect(labels, containsAll(['Jeeves', 'Edit', 'View', 'Window']));
    expect(
      mapsWith(sentMenus(), 'platformProvidedMenu')
          .map((item) => item['platformProvidedMenu']),
      containsAll([
        for (final type in const [
          PlatformProvidedMenuItemType.about,
          PlatformProvidedMenuItemType.servicesSubmenu,
          PlatformProvidedMenuItemType.hide,
          PlatformProvidedMenuItemType.hideOtherApplications,
          PlatformProvidedMenuItemType.showAllApplications,
          PlatformProvidedMenuItemType.quit,
          PlatformProvidedMenuItemType.toggleFullScreen,
          PlatformProvidedMenuItemType.minimizeWindow,
          PlatformProvidedMenuItemType.zoomWindow,
          PlatformProvidedMenuItemType.arrangeWindowsInFront,
        ])
          type.index,
      ]),
    );
  }, variant: mac);

  testWidgets('each Edit item has its Mac shortcut', (tester) async {
    await pumpTextField(tester);

    for (final (label, key, shift) in [
      ('Undo', LogicalKeyboardKey.keyZ, false),
      ('Redo', LogicalKeyboardKey.keyZ, true),
      ('Cut', LogicalKeyboardKey.keyX, false),
      ('Copy', LogicalKeyboardKey.keyC, false),
      ('Paste', LogicalKeyboardKey.keyV, false),
      ('Select All', LogicalKeyboardKey.keyA, false),
    ]) {
      final expected =
          SingleActivator(key, meta: true, shift: shift).serializeForMenu();
      final item = itemLabelled(label);
      expect(
        {
          for (final entry in expected.toChannelRepresentation().entries)
            entry.key: item[entry.key],
        },
        expected.toChannelRepresentation(),
        reason: label,
      );
    }
  }, variant: mac);

  testWidgets('Select All, Cut, Copy and Paste act on the focused field',
      (tester) async {
    final controller = await pumpTextField(tester);
    await type(tester, 'Buy oat milk');

    await choose(tester, 'Select All');
    expect(
      controller.selection,
      const TextSelection(baseOffset: 0, extentOffset: 12),
    );

    await choose(tester, 'Copy');
    expect(clipboard, 'Buy oat milk');
    expect(controller.text, 'Buy oat milk');

    await choose(tester, 'Cut');
    expect(controller.text, isEmpty);

    clipboard = 'Call the bank';
    await choose(tester, 'Paste');
    expect(controller.text, 'Call the bank');
  }, variant: mac);

  testWidgets('Undo and Redo act on the focused field', (tester) async {
    final controller = await pumpTextField(tester);
    await type(tester, 'Buy milk');
    await type(tester, 'Buy milk and eggs');

    await choose(tester, 'Undo');
    expect(controller.text, 'Buy milk');

    await choose(tester, 'Redo');
    expect(controller.text, 'Buy milk and eggs');
  }, variant: mac);

  /// The menu bar over a bare app, offering [commands] — null when no list
  /// screen is in front.
  Future<void> pumpWithCommands(
    WidgetTester tester,
    ListCommands? commands,
  ) async {
    await tester.pumpWidget(
      MacMenuBar(
        commands: commands,
        child: const MaterialApp(home: Scaffold(body: Text('body'))),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('File → New Capture and Edit → Search carry ⌘N and ⌘K',
      (tester) async {
    await pumpWithCommands(
      tester,
      ListCommands(openSearch: () {}, openCapture: () {}),
    );

    expect(
      mapsWith(sentMenus(), 'children').map((menu) => menu['label']),
      ['Jeeves', 'File', 'Edit', 'View', 'Window'],
    );
    for (final (label, shortcut) in [
      ('New Capture', macCaptureShortcut),
      ('Search', macSearchShortcut),
    ]) {
      final expected =
          shortcut.serializeForMenu().toChannelRepresentation();
      final item = itemLabelled(label);
      expect(
        {
          for (final entry in expected.entries) entry.key: item[entry.key],
        },
        expected,
        reason: label,
      );
    }

    // Mac apps keep Find at the end of Edit.
    final edit = mapsWith(sentMenus(), 'children')
        .singleWhere((menu) => menu['label'] == 'Edit');
    final editItems = (edit['children']! as List)
        .whereType<Map>()
        .where((item) => item['isDivider'] != true)
        .map((item) => item['label']);
    expect(editItems.last, 'Search');
  }, variant: mac);

  testWidgets('picking New Capture runs it once, and so does Search',
      (tester) async {
    var searches = 0;
    var captures = 0;
    await pumpWithCommands(
      tester,
      ListCommands(
        openSearch: () => searches++,
        openCapture: () => captures++,
      ),
    );

    await choose(tester, 'New Capture');
    expect(captures, 1);
    expect(searches, 0);

    await choose(tester, 'Search');
    expect(captures, 1);
    expect(searches, 1);
  }, variant: mac);

  testWidgets('without commands both items are greyed out', (tester) async {
    await pumpWithCommands(tester, null);

    expect(itemLabelled('New Capture')['enabled'], isFalse);
    expect(itemLabelled('Search')['enabled'], isFalse);

    await pumpWithCommands(
      tester,
      ListCommands(openSearch: () {}, openCapture: () {}),
    );

    expect(itemLabelled('New Capture')['enabled'], isTrue);
    expect(itemLabelled('Search')['enabled'], isTrue);
  }, variant: mac);

  testWidgets('the app carries the menu bar', (tester) async {
    // The blocking screen needs no database, so it is the cheap way to build
    // the whole app.
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          buildVersionLabelProvider.overrideWith((ref) async => 'Version 1'),
        ],
        child: JeevesApp(
          storeVersions: LocalStoreVersions(
            domainStore: StoreFileProbe.readable(
              GtdDatabase.supportedSchemaVersion + 1,
            ),
            syncStore: const StoreFileProbe.absent(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(itemLabelled('Edit'), isNotEmpty);
  }, variant: mac);

  testWidgets('there is no menu bar on Android', (tester) async {
    await pumpTextField(tester);

    expect(menuCalls, isEmpty);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));
}
