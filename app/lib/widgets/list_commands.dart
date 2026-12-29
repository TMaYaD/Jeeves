/// The two list-screen commands — open Search, open Capture — the keys that
/// trigger them, and the host that listens for those keys (#1443).
///
/// The keys are a pure function of the platform, in [listShortcutKeysFor], so
/// the whole matrix can be read in one place. [ListCommandsHost] listens for
/// them wherever the focus happens to be, and offers the same two commands to
/// the Mac menu bar while its screen is the one in front.
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// ⌘K — the Mac menu bar's Search key. The menu owns it, so the app never
/// listens for it as well.
const macSearchShortcut = SingleActivator(
  LogicalKeyboardKey.keyK,
  meta: true,
  includeRepeats: false,
);

/// ⌘N — the Mac menu bar's New Capture key. The menu owns it, so the app
/// never listens for it as well.
const macCaptureShortcut = SingleActivator(
  LogicalKeyboardKey.keyN,
  meta: true,
  includeRepeats: false,
);

const _ctrlK = SingleActivator(
  LogicalKeyboardKey.keyK,
  control: true,
  includeRepeats: false,
);

const _ctrlN = SingleActivator(
  LogicalKeyboardKey.keyN,
  control: true,
  includeRepeats: false,
);

// The character, not the key that sits at the slash's place on a QWERTY
// layout: whichever key types a slash on the user's keyboard opens Search.
const _slash = CharacterActivator('/', includeRepeats: false);

/// The keys the app itself listens for on one platform, and the key the
/// drawer prints beside its Search tile.
class ListShortcutKeys {
  const ListShortcutKeys({
    required this.search,
    required this.capture,
    required this.drawerHint,
  });

  /// The keys that open Search.
  final List<ShortcutActivator> search;

  /// The keys that open Capture.
  final List<ShortcutActivator> capture;

  /// The Search key, as the drawer prints it.
  final String drawerHint;
}

/// The keys for [platform], which is the app's own platform unless [isWeb]
/// says the app is running in a browser.
///
/// - The Mac app listens for `/` only: its menu bar owns ⌘K and ⌘N, and
///   Ctrl+K stays the text-editing key the system makes it.
/// - Linux and Windows listen for Ctrl+K, `/` and Ctrl+N.
/// - Android, iOS and every browser keep Ctrl+K and `/`, and have no Capture
///   key: a browser owns Ctrl+N for a new window.
///
/// No key repeats: a held key must not reopen the screen it has just opened.
ListShortcutKeys listShortcutKeysFor(
  TargetPlatform platform, {
  required bool isWeb,
}) {
  if (platform == TargetPlatform.macOS && !isWeb) {
    return const ListShortcutKeys(
      search: [_slash],
      capture: [],
      drawerHint: '⌘K',
    );
  }
  final hasCaptureKey = !isWeb &&
      (platform == TargetPlatform.linux || platform == TargetPlatform.windows);
  return ListShortcutKeys(
    search: const [_ctrlK, _slash],
    capture: hasCaptureKey ? const [_ctrlN] : const [],
    drawerHint: 'Ctrl+K',
  );
}

/// What a list screen can be asked to do: open Search, or open Capture.
class ListCommands {
  const ListCommands({required this.openSearch, required this.openCapture});

  final VoidCallback openSearch;
  final VoidCallback openCapture;
}

/// The commands of the list screen that is in front, or null while none is:
/// a root-level page, the Capture sheet or a dialog stands above every list
/// screen then.
final listCommandsProvider =
    NotifierProvider<ListCommandsNotifier, ListCommands?>(
        ListCommandsNotifier.new);

class ListCommandsNotifier extends Notifier<ListCommands?> {
  @override
  ListCommands? build() => null;

  void offer(ListCommands commands) {
    if (!ref.mounted) return;
    state = commands;
  }

  /// Withdraws [commands], unless another screen has offered its own since.
  void withdraw(ListCommands commands) {
    if (!ref.mounted) return;
    if (identical(state, commands)) state = null;
  }
}

/// Listens for the list-screen keys wherever the focus is, and offers the two
/// commands to the menu bar while this screen is the route in front.
class ListCommandsHost extends ConsumerStatefulWidget {
  const ListCommandsHost({
    super.key,
    required this.openSearch,
    required this.openCapture,
    required this.child,
  });

  final VoidCallback openSearch;
  final VoidCallback openCapture;
  final Widget child;

  @override
  ConsumerState<ListCommandsHost> createState() => _ListCommandsHostState();
}

class _ListCommandsHostState extends ConsumerState<ListCommandsHost> {
  late final ListCommandsNotifier _notifier;
  late final ListCommands _commands;

  /// Whether a list screen was the route in front when the tree last rebuilt
  /// — false while a root-level page, the Capture sheet or a dialog covers it.
  /// This is what the menu bar is offered, and so which items it greys out. A
  /// key and a chosen menu item are checked against the route itself, which
  /// can be ahead of this flag.
  bool _inFront = false;

  /// Whether Search has been asked for since the tree last rebuilt.
  ///
  /// Search is pushed through the router, which hands the page to the
  /// navigator in the next frame. Until that frame the route still says this
  /// screen is in front, so a second Search chosen before it would open a
  /// second page, and a Capture chosen before it would open a sheet under
  /// the page that is on its way. A Capture sheet goes onto the navigator at
  /// once, so the route answers for a Capture chosen first without this.
  bool _searchAskedFor = false;

  @override
  void initState() {
    super.initState();
    _notifier = ref.read(listCommandsProvider.notifier);
    // Whoever calls these — the menu bar, a key — they act only while this
    // screen is the route in front. The menu bar can hold the commands of a
    // screen that a sheet has just covered, or of one that has gone, until it
    // is sent the next set of menus, and the route says so before that.
    _commands = ListCommands(
      openSearch: () {
        if (!mounted || !_routeIsInFront() || _searchAskedFor) return;
        _searchAskedFor = true;
        // The frame that brings the route up to date ends the wait.
        WidgetsBinding.instance.addPostFrameCallback((_) {
          _searchAskedFor = false;
        });
        widget.openSearch();
      },
      openCapture: () {
        if (!mounted || _searchAskedFor || !_routeIsInFront()) return;
        widget.openCapture();
      },
    );
    // A late handler runs after the focus tree has let a key through, so the
    // keys work with the focus anywhere: on a list row, on a button, or
    // parked on the app itself.
    FocusManager.instance.addLateKeyEventHandler(_handleKeyEvent);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // The shell page's own route decides this, so a sheet on the root
    // navigator — Search, Capture, a dialog — takes the commands away, while
    // a sheet inside the list screen's own navigator leaves them standing.
    final inFront = _routeIsInFront();
    if (inFront == _inFront) return;
    _inFront = inFront;
    // Riverpod refuses a write during a build, and this runs in one.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (_inFront) {
        _notifier.offer(_commands);
      } else {
        _notifier.withdraw(_commands);
      }
    });
  }

  @override
  void dispose() {
    FocusManager.instance.removeLateKeyEventHandler(_handleKeyEvent);
    // Post-frame for the same reason as above; `withdraw` leaves another
    // screen's commands alone.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _notifier.withdraw(_commands);
    });
    super.dispose();
  }

  /// Whether this screen's route is the one in front — false while a
  /// root-level page, the Capture sheet or a dialog covers it.
  bool _routeIsInFront() => ModalRoute.isCurrentOf(context) ?? false;

  KeyEventResult _handleKeyEvent(KeyEvent event) {
    // The route, not [_inFront]: a key can arrive before the tree rebuilds
    // and brings the flag up to date, and that window must not open a second
    // sheet, or Search over the sheet.
    if (!_routeIsInFront()) return KeyEventResult.ignored;

    final keys = listShortcutKeysFor(defaultTargetPlatform, isWeb: kIsWeb);
    for (final activator in keys.search) {
      if (!activator.accepts(event, HardwareKeyboard.instance)) continue;
      // `/` is a character, so a text field that has the focus types it. The
      // chords are left alone: Ctrl+K opens Search from a field as it always
      // has.
      if (activator is CharacterActivator && _aTextFieldHasFocus()) {
        return KeyEventResult.ignored;
      }
      _commands.openSearch();
      return KeyEventResult.handled;
    }
    for (final activator in keys.capture) {
      if (!activator.accepts(event, HardwareKeyboard.instance)) continue;
      _commands.openCapture();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  bool _aTextFieldHasFocus() =>
      FocusManager.instance.primaryFocus?.context
          ?.findAncestorWidgetOfExactType<EditableText>() !=
      null;

  @override
  Widget build(BuildContext context) => widget.child;
}
