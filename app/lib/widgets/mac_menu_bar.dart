/// The Mac menu bar (issue #1439).
library;

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'list_commands.dart';

/// Gives [child] the macOS menu bar, and is [child] itself elsewhere. The web
/// app in a Mac browser is elsewhere: its menu bar is the browser's.
///
/// The standard Edit menu's AppKit commands do not reach a Flutter text field,
/// so each Edit item sends the intent Flutter's own macOS shortcut for it
/// sends, to whatever has the focus.
///
/// The two list-screen commands — New Capture and Search — are listed here as
/// well, so macOS shows their keys and runs them from anywhere in the app.
class MacMenuBar extends StatelessWidget {
  const MacMenuBar({super.key, required this.child, this.commands});

  final Widget child;

  /// The commands of the list screen in front, or null while none is: both
  /// items are greyed out then, and macOS lets ⌘N and ⌘K through to the app.
  final ListCommands? commands;

  @override
  Widget build(BuildContext context) {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.macOS) return child;
    return PlatformMenuBar(menus: _menus(commands), child: child);
  }
}

/// A menu item macOS supplies and handles itself.
PlatformMenuItem _provided(PlatformProvidedMenuItemType type) =>
    PlatformProvidedMenuItem(type: type);

PlatformMenuItemGroup _group(List<PlatformMenuItem> members) =>
    PlatformMenuItemGroup(members: members);

/// An Edit item: ⌘[key], with ⇧ when [shift].
PlatformMenuItem _edit(
  String label,
  LogicalKeyboardKey key,
  Intent intent, {
  bool shift = false,
}) =>
    PlatformMenuItem(
      label: label,
      shortcut: SingleActivator(key, meta: true, shift: shift),
      onSelectedIntent: intent,
    );

/// A list-screen command. Without [onSelected] the item is greyed out, and
/// macOS ignores its key.
PlatformMenuItem _command(
  String label,
  MenuSerializableShortcut shortcut,
  VoidCallback? onSelected,
) =>
    PlatformMenuItem(label: label, shortcut: shortcut, onSelected: onSelected);

List<PlatformMenuItem> _menus(ListCommands? commands) => [
      // macOS shows the first menu under the app's own name.
      PlatformMenu(
        label: 'Jeeves',
        menus: [
          _group([_provided(PlatformProvidedMenuItemType.about)]),
          _group([_provided(PlatformProvidedMenuItemType.servicesSubmenu)]),
          _group([
            _provided(PlatformProvidedMenuItemType.hide),
            _provided(PlatformProvidedMenuItemType.hideOtherApplications),
            _provided(PlatformProvidedMenuItemType.showAllApplications),
          ]),
          _group([_provided(PlatformProvidedMenuItemType.quit)]),
        ],
      ),
      PlatformMenu(
        label: 'File',
        menus: [
          _group([
            _command('New Capture', macCaptureShortcut, commands?.openCapture),
          ]),
        ],
      ),
      PlatformMenu(
        label: 'Edit',
        menus: [
          _group([
            _edit(
              'Undo',
              LogicalKeyboardKey.keyZ,
              const UndoTextIntent(SelectionChangedCause.keyboard),
            ),
            _edit(
              'Redo',
              LogicalKeyboardKey.keyZ,
              const RedoTextIntent(SelectionChangedCause.keyboard),
              shift: true,
            ),
          ]),
          _group([
            _edit(
              'Cut',
              LogicalKeyboardKey.keyX,
              const CopySelectionTextIntent.cut(SelectionChangedCause.keyboard),
            ),
            _edit('Copy', LogicalKeyboardKey.keyC, CopySelectionTextIntent.copy),
            _edit(
              'Paste',
              LogicalKeyboardKey.keyV,
              const PasteTextIntent(SelectionChangedCause.keyboard),
            ),
            _edit(
              'Select All',
              LogicalKeyboardKey.keyA,
              const SelectAllTextIntent(SelectionChangedCause.keyboard),
            ),
          ]),
          // Mac apps keep Find at the end of Edit.
          _group([
            _command('Search', macSearchShortcut, commands?.openSearch),
          ]),
        ],
      ),
      PlatformMenu(
        label: 'View',
        menus: [_provided(PlatformProvidedMenuItemType.toggleFullScreen)],
      ),
      PlatformMenu(
        label: 'Window',
        menus: [
          _group([
            _provided(PlatformProvidedMenuItemType.minimizeWindow),
            _provided(PlatformProvidedMenuItemType.zoomWindow),
          ]),
          _group(
              [_provided(PlatformProvidedMenuItemType.arrangeWindowsInFront)]),
        ],
      ),
    ];
