/// The Mac menu bar (issue #1439).
library;

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// Gives [child] the macOS menu bar, and is [child] itself elsewhere. The web
/// app in a Mac browser is elsewhere: its menu bar is the browser's.
///
/// The standard Edit menu's AppKit commands do not reach a Flutter text field,
/// so each Edit item sends the intent Flutter's own macOS shortcut for it
/// sends, to whatever has the focus.
class MacMenuBar extends StatelessWidget {
  const MacMenuBar({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.macOS) return child;
    return PlatformMenuBar(menus: _menus(), child: child);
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

List<PlatformMenuItem> _menus() => [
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
