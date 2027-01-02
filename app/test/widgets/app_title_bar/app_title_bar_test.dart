import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/widgets/app_title_bar/app_title_bar.dart';

import '../../helpers/app_title_bar_test_helpers.dart';

const _phone = Size(375, 800);
const _mid = Size(800, 900);
const _desktop = Size(1280, 900);

AppTitleBarAction _action(String id, {VoidCallback? onPressed}) =>
    AppTitleBarAction(
      key: Key(id),
      icon: Icons.star_outline,
      label: id,
      onPressed: onPressed ?? () {},
    );

Widget _harness(
  AppTitleBar bar, {
  Size size = _phone,
  Widget? drawer,
  Widget? endDrawer,
}) =>
    MaterialApp(
      home: MediaQuery(
        data: MediaQueryData(size: size),
        child: Scaffold(
          appBar: bar,
          drawer: drawer,
          endDrawer: endDrawer,
          body: const SizedBox.expand(),
        ),
      ),
    );

/// A bar mounted as the first child of the body, as a wrapping bar is.
Widget _inBody(AppTitleBar bar, {double textScale = 1}) => MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(textScale)),
        child: child!,
      ),
      home: Scaffold(
        body: Column(children: [bar, const Expanded(child: SizedBox())]),
      ),
    );

void main() {
  group('menu actions', () {
    testWidgets('are in the ⋮ on a wide surface, with the page actions in the '
        'bar', (tester) async {
      var chosen = 0;
      await tester.pumpWidget(_harness(
        AppTitleBar(
          title: 'Title',
          leading: AppTitleBarLeading.none,
          pageActions: [_action('a1')],
          menuActions: [_action('m1', onPressed: () => chosen++)],
        ),
        size: _desktop,
      ));

      expect(find.byKey(const Key('a1')), findsOneWidget);
      expect(find.byKey(const Key('m1')), findsNothing);

      await tapBarAction(tester, const Key('m1'));

      expect(chosen, 1);
    });

    testWidgets('share the ⋮ with the page actions that overflowed',
        (tester) async {
      await tester.pumpWidget(_harness(
        AppTitleBar(
          title: 'Title',
          leading: AppTitleBarLeading.none,
          pageActions: [_action('a1'), _action('a2'), _action('a3')],
          menuActions: [_action('m1')],
        ),
      ));

      await tester.tap(find.byKey(appTitleBarOverflowKey));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('a3')), findsOneWidget);
      expect(find.byKey(const Key('m1')), findsOneWidget);
    });
  });

  group('wrapTitle', () {
    final longName = 'Wodehouse ' * 10;

    testWidgets('off, a long title stays on one line in a bar of fixed height',
        (tester) async {
      await tester.pumpWidget(_harness(AppTitleBar(title: longName)));

      expect(tester.widget<Text>(find.text(longName)).maxLines, 1);
      expect(tester.getSize(find.byType(AppTitleBar)).height, kToolbarHeight);
    });

    testWidgets('on, a short title keeps the usual height', (tester) async {
      await tester.pumpWidget(
          _inBody(const AppTitleBar(title: 'Title', wrapTitle: true)));

      expect(tester.getSize(find.byType(AppTitleBar)).height, kToolbarHeight);
    });

    testWidgets('on, 100 characters are all shown at 320 dp and 130% text',
        (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 800);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(_inBody(
        AppTitleBar(
          title: longName,
          wrapTitle: true,
          leading: AppTitleBarLeading.back,
          overline: const AppTitleBarOverline(label: 'PROJECT'),
          pinnedAction: _action('capture'),
          menuActions: [_action('m1')],
        ),
        textScale: 1.3,
      ));

      final title = tester.renderObject<RenderParagraph>(find.text(longName));
      expect(title.didExceedMaxLines, isFalse);
      expect(title.size.height, greaterThan(100));
      expect(tester.getSize(find.byType(AppTitleBar)).height,
          greaterThanOrEqualTo(title.size.height));
      expect(tester.takeException(), isNull);
    });
  });

  group('action budget by breakpoint', () {
    testWidgets('phone shows three actions and no ⋮ when they fit',
        (tester) async {
      await tester.pumpWidget(_harness(
        AppTitleBar(
          title: 'Title',
          leading: AppTitleBarLeading.none,
          pageActions: [_action('a1'), _action('a2'), _action('a3')],
        ),
      ));

      expect(find.byKey(const Key('a1')), findsOneWidget);
      expect(find.byKey(const Key('a2')), findsOneWidget);
      expect(find.byKey(const Key('a3')), findsOneWidget);
      expect(find.byKey(appTitleBarOverflowKey), findsNothing);
    });

    testWidgets('phone overflows the tail once the budget is exceeded',
        (tester) async {
      await tester.pumpWidget(_harness(
        AppTitleBar(
          title: 'Title',
          leading: AppTitleBarLeading.none,
          pageActions: [
            _action('a1'),
            _action('a2'),
            _action('a3'),
            _action('a4'),
          ],
        ),
      ));

      // budget 3, no pinned → 2 visible + ⋮.
      expect(find.byKey(const Key('a1')), findsOneWidget);
      expect(find.byKey(const Key('a2')), findsOneWidget);
      expect(find.byKey(const Key('a3')), findsNothing);
      expect(find.byKey(const Key('a4')), findsNothing);
      expect(find.byKey(appTitleBarOverflowKey), findsOneWidget);
    });

    testWidgets('mid width fits one more action than phone', (tester) async {
      await tester.pumpWidget(_harness(
        AppTitleBar(
          title: 'Title',
          leading: AppTitleBarLeading.none,
          pageActions: [
            _action('a1'),
            _action('a2'),
            _action('a3'),
            _action('a4'),
          ],
        ),
        size: _mid,
      ));

      expect(find.byKey(const Key('a4')), findsOneWidget);
      expect(find.byKey(appTitleBarOverflowKey), findsNothing);
    });

    testWidgets('desktop fits five actions', (tester) async {
      await tester.pumpWidget(_harness(
        AppTitleBar(
          title: 'Title',
          leading: AppTitleBarLeading.none,
          pageActions: [
            _action('a1'),
            _action('a2'),
            _action('a3'),
            _action('a4'),
            _action('a5'),
          ],
        ),
        size: _desktop,
      ));

      expect(find.byKey(const Key('a5')), findsOneWidget);
      expect(find.byKey(appTitleBarOverflowKey), findsNothing);
    });
  });

  group('slot order (owner ruling)', () {
    testWidgets(
        'two actions + pinned on a phone render [a2][a1][pinned] with no ⋮',
        (tester) async {
      await tester.pumpWidget(_harness(
        AppTitleBar(
          title: 'Title',
          leading: AppTitleBarLeading.none,
          pageActions: [_action('a1'), _action('a2')],
          pinnedAction: _action('pinned'),
        ),
      ));

      expect(find.byKey(appTitleBarOverflowKey), findsNothing);
      final a2 = tester.getCenter(find.byKey(const Key('a2'))).dx;
      final a1 = tester.getCenter(find.byKey(const Key('a1'))).dx;
      final pinned = tester.getCenter(find.byKey(const Key('pinned'))).dx;
      expect(a2, lessThan(a1),
          reason: 'page actions ascend in priority left to right');
      expect(a1, lessThan(pinned),
          reason: 'the highest-priority action sits nearest the pinned slot');
    });

    testWidgets(
        'three actions + pinned on a phone render [a1][pinned][⋮ → a2, a3]',
        (tester) async {
      await tester.pumpWidget(_harness(
        AppTitleBar(
          title: 'Title',
          leading: AppTitleBarLeading.none,
          pageActions: [_action('a1'), _action('a2'), _action('a3')],
          pinnedAction: _action('pinned'),
        ),
      ));

      expect(find.byKey(const Key('a1')), findsOneWidget);
      expect(find.byKey(const Key('a2')), findsNothing);
      expect(find.byKey(const Key('a3')), findsNothing);

      final a1 = tester.getCenter(find.byKey(const Key('a1'))).dx;
      final pinned = tester.getCenter(find.byKey(const Key('pinned'))).dx;
      final overflow = tester.getCenter(find.byKey(appTitleBarOverflowKey)).dx;
      expect(a1, lessThan(pinned));
      expect(pinned, lessThan(overflow),
          reason: 'the ⋮ is rightmost when it renders at all');
    });

    testWidgets('overflowed actions appear in the ⋮ menu in priority order',
        (tester) async {
      await tester.pumpWidget(_harness(
        AppTitleBar(
          title: 'Title',
          leading: AppTitleBarLeading.none,
          pageActions: [_action('a1'), _action('a2'), _action('a3')],
          pinnedAction: _action('pinned'),
        ),
      ));

      await tester.tap(find.byKey(appTitleBarOverflowKey));
      await tester.pumpAndSettle();

      final a2 = tester.getCenter(find.byKey(const Key('a2'))).dy;
      final a3 = tester.getCenter(find.byKey(const Key('a3'))).dy;
      expect(a2, lessThan(a3));
      expect(find.text('a2'), findsOneWidget);
      expect(find.text('a3'), findsOneWidget);
      expect(find.byKey(const Key('pinned')), findsOneWidget,
          reason: 'the pinned action stays in the bar, never in the menu');
    });

    testWidgets('the pinned action holds the same slot at every breakpoint',
        (tester) async {
      for (final size in [_phone, _mid, _desktop]) {
        await tester.pumpWidget(_harness(
          AppTitleBar(
            title: 'Title',
            leading: AppTitleBarLeading.none,
            pageActions: [
              _action('a1'),
              _action('a2'),
              _action('a3'),
              _action('a4'),
            ],
            pinnedAction: _action('pinned'),
          ),
          size: size,
        ));

        final pinned = tester.getCenter(find.byKey(const Key('pinned'))).dx;
        final overflow = find.byKey(appTitleBarOverflowKey);
        if (overflow.evaluate().isNotEmpty) {
          expect(pinned, lessThan(tester.getCenter(overflow).dx),
              reason: 'the ⋮ is the only thing right of the pinned slot');
        }
        for (var i = 1; i <= 4; i++) {
          final action = find.byKey(Key('a$i'));
          if (action.evaluate().isEmpty) continue;
          expect(tester.getCenter(action).dx, lessThan(pinned),
              reason: 'every visible page action sits left of the pinned slot '
                  'at width ${size.width}');
        }
      }
    });

    testWidgets('an action with a null callback renders disabled',
        (tester) async {
      await tester.pumpWidget(_harness(
        AppTitleBar(
          title: 'Title',
          leading: AppTitleBarLeading.none,
          pageActions: [
            AppTitleBarAction(
              key: const Key('a1'),
              icon: Icons.star_outline,
              label: 'a1',
              onPressed: null,
            ),
          ],
        ),
      ));

      final button = tester.widget<IconButton>(find.byKey(const Key('a1')));
      expect(button.onPressed, isNull);
    });
  });

  group('pinned filter slot', () {
    testWidgets('renders nothing when no filter is given', (tester) async {
      await tester.pumpWidget(_harness(
        const AppTitleBar(
          title: 'Title',
          leading: AppTitleBarLeading.none,
        ),
      ));

      expect(find.byKey(appTitleBarFilterKey), findsNothing);
    });

    testWidgets('sits immediately right of the pinned capture action',
        (tester) async {
      await tester.pumpWidget(_harness(
        AppTitleBar(
          title: 'Title',
          leading: AppTitleBarLeading.none,
          pageActions: [_action('a1')],
          pinnedAction: _action('pinned'),
          filter: const AppTitleBarFilter(active: false),
        ),
      ));

      final pinned = tester.getCenter(find.byKey(const Key('pinned'))).dx;
      final filter = tester.getCenter(find.byKey(appTitleBarFilterKey)).dx;
      expect(filter, greaterThan(pinned),
          reason: 'the filter slot is right of the pinned capture slot');
      expect(filter - pinned, lessThan(60),
          reason: 'and immediately next to it — nothing sits between');
      expect(tester.getCenter(find.byKey(const Key('a1'))).dx, lessThan(pinned),
          reason: 'page actions stay left of the pinned slots');
    });

    testWidgets('is outlined and says "Filter" with no active filter',
        (tester) async {
      await tester.pumpWidget(_harness(
        const AppTitleBar(
          title: 'Title',
          leading: AppTitleBarLeading.none,
          filter: AppTitleBarFilter(active: false),
        ),
      ));

      expect(find.byIcon(Icons.filter_alt_outlined), findsOneWidget);
      expect(find.byIcon(Icons.filter_alt), findsNothing);
      expect(find.byTooltip('Filter'), findsOneWidget);
    });

    testWidgets('is filled and says "Filter (active)" with an active filter',
        (tester) async {
      await tester.pumpWidget(_harness(
        const AppTitleBar(
          title: 'Title',
          leading: AppTitleBarLeading.none,
          filter: AppTitleBarFilter(active: true),
        ),
      ));

      expect(find.byIcon(Icons.filter_alt), findsOneWidget);
      expect(find.byIcon(Icons.filter_alt_outlined), findsNothing);
      expect(find.byTooltip('Filter (active)'), findsOneWidget);
    });

    testWidgets('never overflows into ⋮ — the page actions go instead',
        (tester) async {
      await tester.pumpWidget(_harness(
        AppTitleBar(
          title: 'Title',
          leading: AppTitleBarLeading.none,
          pageActions: [_action('a1'), _action('a2')],
          pinnedAction: _action('pinned'),
          filter: const AppTitleBarFilter(active: false),
        ),
      ));

      // Phone budget of 3: capture and filter take two slots, so both page
      // actions overflow — the pinned filter never does.
      expect(find.byKey(const Key('pinned')), findsOneWidget);
      expect(find.byKey(appTitleBarFilterKey), findsOneWidget);
      expect(find.byKey(const Key('a1')), findsNothing);
      expect(find.byKey(const Key('a2')), findsNothing);

      await tester.tap(find.byKey(appTitleBarOverflowKey));
      await tester.pumpAndSettle();
      expect(find.text('a1'), findsOneWidget);
      expect(find.text('a2'), findsOneWidget);
      expect(find.byKey(appTitleBarFilterKey), findsOneWidget,
          reason: 'the filter stays in the bar, never in the ⋮ menu');
    });

    testWidgets('opens the hosting Scaffold\'s end drawer', (tester) async {
      await tester.pumpWidget(_harness(
        const AppTitleBar(
          title: 'Title',
          leading: AppTitleBarLeading.none,
          filter: AppTitleBarFilter(active: false),
        ),
        endDrawer: const Drawer(child: Text('End drawer contents')),
      ));

      expect(find.text('End drawer contents'), findsNothing);
      await tester.tap(find.byKey(appTitleBarFilterKey));
      await tester.pumpAndSettle();
      expect(find.text('End drawer contents'), findsOneWidget);
    });
  });

  group('title and overline', () {
    testWidgets('renders the title, ellipsised on one line', (tester) async {
      await tester.pumpWidget(_harness(
        const AppTitleBar(
          title: 'A very long task title that cannot possibly fit the bar',
          leading: AppTitleBarLeading.none,
        ),
      ));

      final title = tester.widget<Text>(find.text(
          'A very long task title that cannot possibly fit the bar'));
      expect(title.maxLines, 1);
      expect(title.overflow, TextOverflow.ellipsis);
    });

    testWidgets('renders the overline label and icon above the title',
        (tester) async {
      await tester.pumpWidget(_harness(
        const AppTitleBar(
          title: 'Task title',
          overline: AppTitleBarOverline(
            label: 'Kitchen remodel',
            icon: Icons.folder_outlined,
          ),
          leading: AppTitleBarLeading.none,
        ),
      ));

      expect(find.text('Kitchen remodel'), findsOneWidget);
      expect(find.byIcon(Icons.folder_outlined), findsOneWidget);
      expect(
        tester.getCenter(find.text('Kitchen remodel')).dy,
        lessThan(tester.getCenter(find.text('Task title')).dy),
      );
    });

    testWidgets('an overline makes the bar taller', (tester) async {
      const plain = AppTitleBar(title: 'T');
      const withOverline = AppTitleBar(
        title: 'T',
        overline: AppTitleBarOverline(label: 'Project'),
      );
      expect(withOverline.preferredSize.height,
          greaterThan(plain.preferredSize.height));
    });

    testWidgets('no overline renders when none is given', (tester) async {
      await tester.pumpWidget(_harness(
        const AppTitleBar(title: 'Task title'),
      ));
      expect(find.byType(Icon), findsOneWidget,
          reason: 'only the back leading icon');
    });
  });

  group('badge', () {
    testWidgets('renders the count beside the title when given',
        (tester) async {
      await tester.pumpWidget(_harness(
        const AppTitleBar(
          title: 'Inbox',
          leading: AppTitleBarLeading.none,
          badge: AppTitleBarBadge(
            count: 7,
            semanticsLabel: '7 unprocessed captures',
          ),
        ),
      ));

      expect(find.byKey(appTitleBarBadgeKey), findsOneWidget);
      expect(find.text('7'), findsOneWidget);
      final badge = tester.getCenter(find.byKey(appTitleBarBadgeKey));
      final title = tester.getCenter(find.text('Inbox'));
      expect(title.dx, lessThan(badge.dx),
          reason: 'the badge sits after the title');
      expect((title.dy - badge.dy).abs(), lessThan(4),
          reason: 'and on the same line');
    });

    testWidgets('renders nothing when null', (tester) async {
      await tester.pumpWidget(_harness(
        const AppTitleBar(
          title: 'Inbox',
          leading: AppTitleBarLeading.none,
        ),
      ));

      expect(find.byKey(appTitleBarBadgeKey), findsNothing);
    });

    testWidgets('leaves the title ellipsised and the action budget untouched',
        (tester) async {
      await tester.pumpWidget(_harness(
        AppTitleBar(
          title: 'A very long inbox title that cannot possibly fit the bar',
          leading: AppTitleBarLeading.none,
          badge: const AppTitleBarBadge(count: 12),
          pageActions: [_action('a1'), _action('a2'), _action('a3')],
        ),
      ));

      final title = tester.widget<Text>(find.text(
          'A very long inbox title that cannot possibly fit the bar'));
      expect(title.maxLines, 1);
      expect(title.overflow, TextOverflow.ellipsis);

      // Phone budget of 3 is spent on actions alone — a badge is not an
      // action and costs no slot.
      expect(find.byKey(const Key('a3')), findsOneWidget);
      expect(find.byKey(appTitleBarOverflowKey), findsNothing);
      expect(find.byKey(appTitleBarBadgeKey), findsOneWidget);
    });
  });

  group('leading slot', () {
    testWidgets('drawer opens the ambient Scaffold drawer', (tester) async {
      await tester.pumpWidget(_harness(
        const AppTitleBar(
          title: 'Inbox',
          leading: AppTitleBarLeading.drawer,
        ),
        drawer: const Drawer(child: Text('Drawer contents')),
      ));

      expect(find.text('Drawer contents'), findsNothing);
      await tester.tap(find.byKey(appTitleBarLeadingKey));
      await tester.pumpAndSettle();
      expect(find.text('Drawer contents'), findsOneWidget);
    });

    testWidgets('back pops the route', (tester) async {
      final router = GlobalKey<NavigatorState>();
      await tester.pumpWidget(MaterialApp(
        navigatorKey: router,
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => const Scaffold(
                    appBar: AppTitleBar(title: 'Pushed'),
                    body: SizedBox.expand(),
                  ),
                ),
              ),
              child: const Text('go'),
            ),
          ),
        ),
      ));

      await tester.tap(find.text('go'));
      await tester.pumpAndSettle();
      expect(find.text('Pushed'), findsOneWidget);

      await tester.tap(find.byKey(appTitleBarLeadingKey));
      await tester.pumpAndSettle();
      expect(find.text('Pushed'), findsNothing);
    });

    testWidgets('onLeadingPressed overrides the default', (tester) async {
      var pressed = 0;
      await tester.pumpWidget(_harness(
        AppTitleBar(
          title: 'Active focus',
          onLeadingPressed: () => pressed++,
        ),
      ));

      await tester.tap(find.byKey(appTitleBarLeadingKey));
      await tester.pumpAndSettle();
      expect(pressed, 1);
    });

    testWidgets('the leading tooltip says what the way out does',
        (tester) async {
      await tester.pumpWidget(_harness(
        const AppTitleBar(
          title: 'Estimates',
          leadingTooltip: 'Back to Statistics',
        ),
      ));

      final leading = tester.widget<IconButton>(
          find.byKey(appTitleBarLeadingKey));
      expect(leading.tooltip, 'Back to Statistics');
      // The glyph stays the shared one: the tooltip names the way out, it
      // does not replace it.
      expect(find.byIcon(Icons.arrow_back_ios_new), findsOneWidget);
    });

    testWidgets('without a tooltip the leading keeps the platform wording',
        (tester) async {
      await tester.pumpWidget(_harness(const AppTitleBar(title: 'Estimates')));

      final leading = tester.widget<IconButton>(
          find.byKey(appTitleBarLeadingKey));
      final context = tester.element(find.byType(AppTitleBar));
      expect(leading.tooltip,
          MaterialLocalizations.of(context).backButtonTooltip);
    });

    testWidgets('none renders no leading affordance', (tester) async {
      await tester.pumpWidget(_harness(
        const AppTitleBar(
          title: 'Daily Planning',
          leading: AppTitleBarLeading.none,
        ),
      ));

      expect(find.byKey(appTitleBarLeadingKey), findsNothing);
    });

    testWidgets('leadingEnabled false renders the back leading disabled',
        (tester) async {
      await tester.pumpWidget(_harness(
        const AppTitleBar(
          title: 'Clarify',
          leadingEnabled: false,
        ),
      ));

      final button =
          tester.widget<IconButton>(find.byKey(appTitleBarLeadingKey));
      expect(button.onPressed, isNull,
          reason: 'a disabled leading gates the way out while routing');
    });

    testWidgets('leadingEnabled false disables an onLeadingPressed override',
        (tester) async {
      var pressed = 0;
      await tester.pumpWidget(_harness(
        AppTitleBar(
          title: 'Clarify',
          leadingEnabled: false,
          onLeadingPressed: () => pressed++,
        ),
      ));

      final button =
          tester.widget<IconButton>(find.byKey(appTitleBarLeadingKey));
      expect(button.onPressed, isNull);
      expect(pressed, 0);
    });
  });

  group('overflow-aware test helper', () {
    testWidgets('finds and taps an action rendered in the bar', (tester) async {
      var taps = 0;
      await tester.pumpWidget(_harness(
        AppTitleBar(
          title: 'Title',
          leading: AppTitleBarLeading.none,
          pageActions: [_action('a1', onPressed: () => taps++)],
        ),
      ));

      await tapBarAction(tester, const Key('a1'));
      expect(taps, 1);
    });

    testWidgets('finds and taps an action hiding in the ⋮ menu',
        (tester) async {
      var taps = 0;
      await tester.pumpWidget(_harness(
        AppTitleBar(
          title: 'Title',
          leading: AppTitleBarLeading.none,
          pageActions: [
            _action('a1'),
            _action('a2'),
            _action('a3', onPressed: () => taps++),
          ],
          pinnedAction: _action('pinned'),
        ),
      ));

      await tapBarAction(tester, const Key('a3'));
      expect(taps, 1);
      expect(find.byKey(const Key('a3')), findsNothing,
          reason: 'the menu closed itself on tap');
    });
  });
}
