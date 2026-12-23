/// Widget tests for the shared filtered scaffold.
///
/// Every screen with the filter sidebar is hosted by one wrapper that owns the
/// funnel, the sidebar and the active-filter strip, so a screen cannot carry
/// the sidebar and forget the strip. The Label providers are overridden with
/// empty streams: this test is about the wrapper's wiring, and the screens'
/// own tests cover the strip over a real store.
library;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/gtd_database.dart' show Tag;
import 'package:jeeves/providers/outcome_filter_provider.dart';
import 'package:jeeves/providers/tags_provider.dart';
import 'package:jeeves/screens/common/filter_sidebar.dart';
import 'package:jeeves/screens/common/filtered_scaffold.dart';
import 'package:jeeves/screens/common/tag_cloud.dart';
import 'package:jeeves/widgets/active_filter_bar.dart';
import 'package:jeeves/widgets/app_title_bar/app_title_bar.dart';

import '../../helpers/settle.dart';

/// The funnel's filled and outlined glyphs, as the title bar renders them.
final _filterFilled = find.byIcon(Icons.filter_alt);
final _filterOutlined = find.byIcon(Icons.filter_alt_outlined);

void main() {
  late ProviderContainer container;

  setUp(() {
    container = ProviderContainer(
      overrides: [
        contextTagsProvider
            .overrideWith((ref) => Stream.value(const <Tag>[])),
        contextTagsWithCountProvider
            .overrideWith((ref) => Stream.value(const <TagWithCount>[])),
      ],
    );
  });

  tearDown(() => container.dispose());

  /// Mounts a page whose body is a default `Column` of a search field, the
  /// strip the wrapper hands over, and the rows the filters narrow.
  ///
  /// [builds], when given, counts how often the page's body is built, which
  /// is how a test tells whether a filter provider reached the page at all.
  Future<void> pumpPage(
    WidgetTester tester, {
    bool filtered = true,
    VoidCallback? onFilterSidebarClosed,
    GlobalKey<ScaffoldState>? scaffoldKey,
    ValueNotifier<int>? builds,
  }) async {
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: FilteredScaffold(
            scaffoldKey: scaffoldKey,
            filtered: filtered,
            onFilterSidebarClosed: onFilterSidebarClosed,
            appBarBuilder: (filter) => AppTitleBar(
              title: 'Page',
              leading: AppTitleBarLeading.none,
              filter: filter,
            ),
            bodyBuilder: (context, activeFilterBar) {
              if (builds != null) builds.value++;
              return Column(
                children: [
                  const Text('search'),
                  activeFilterBar,
                  const Expanded(child: Text('rows')),
                ],
              );
            },
          ),
        ),
      ),
    );
    await settleWithRealAsync(tester);
  }

  testWidgets('a filtered page shows the filled funnel and the strip, whose '
      'chips start at the left edge', (tester) async {
    await pumpPage(tester);

    // No filter is set, so the funnel is outlined and the strip says nothing.
    expect(find.byKey(appTitleBarFilterKey), findsOneWidget);
    expect(_filterOutlined, findsOneWidget);
    expect(_filterFilled, findsNothing);
    expect(find.byKey(const Key('active_filter_energy')), findsNothing);

    container.read(energyFilterProvider.notifier).toggle('low');
    await settleWithRealAsync(tester);

    expect(_filterFilled, findsOneWidget);
    expect(_filterOutlined, findsNothing);

    // The strip the page was handed names the filter, and can clear it.
    expect(
      find.descendant(
        of: find.byType(ActiveFilterBar),
        matching: find.text('Low'),
      ),
      findsOneWidget,
    );
    expect(find.byKey(const Key('active_filter_clear_all')), findsOneWidget);

    // The strip fills the page's width, so its chips start at the left edge
    // rather than at the centre a default Column would put them at.
    final strip = tester.getRect(find.byType(ActiveFilterBar));
    expect(strip.width, tester.getSize(find.byType(Scaffold)).width);
    expect(
      tester.getRect(find.byKey(const Key('active_filter_energy'))).left,
      strip.left + 16,
      reason: 'the chips start at the left edge, under the title',
    );
  });

  testWidgets('an unfiltered page shows neither funnel, sidebar nor strip, '
      'and never rebuilds for a filter it does not have', (tester) async {
    container.read(energyFilterProvider.notifier).toggle('low');
    final builds = ValueNotifier<int>(0);
    await pumpPage(tester, filtered: false, builds: builds);

    expect(find.byKey(appTitleBarFilterKey), findsNothing);
    expect(find.byType(ActiveFilterBar), findsNothing);
    expect(tester.widget<Scaffold>(find.byType(Scaffold)).endDrawer, isNull);
    expect(find.text('rows'), findsOneWidget);
    final built = builds.value;

    container.read(timeEstimateCeilingMinutesProvider.notifier).toggle(30);
    await settleWithRealAsync(tester);

    expect(builds.value, built, reason: 'the page watches no filter provider');
    expect(find.byKey(appTitleBarFilterKey), findsNothing);
  });

  testWidgets('the sidebar is the page’s end drawer, and closing it calls '
      'onFilterSidebarClosed once', (tester) async {
    final scaffoldKey = GlobalKey<ScaffoldState>();
    var closes = 0;
    await pumpPage(
      tester,
      scaffoldKey: scaffoldKey,
      onFilterSidebarClosed: () => closes++,
    );

    expect(
      tester.widget<Scaffold>(find.byType(Scaffold)).endDrawer,
      isA<FilterSidebar>(),
    );

    // The funnel opens the sidebar the wrapper put on the page.
    await tester.tap(find.byKey(appTitleBarFilterKey));
    await settleWithRealAsync(tester);
    expect(find.byKey(const Key('filter_sidebar')), findsOneWidget);
    expect(closes, 0);
    expect(container.read(tagCloudDrawerClosedCountProvider), 0);

    scaffoldKey.currentState!.closeEndDrawer();
    await settleWithRealAsync(tester);

    expect(closes, 1);
    expect(container.read(tagCloudDrawerClosedCountProvider), 1,
        reason: 'the Label cloud drops its find query on every close');
  });

  test('no screen builds the funnel, the sidebar or the strip itself', () {
    // The wrapper exists so a screen cannot carry the sidebar and forget the
    // strip. This keeps it that way: the funnel, the sidebar and the strip
    // are constructed in the wrapper, and in the file that declares each of
    // them, and nowhere else.
    const owners = {
      'lib/screens/common/filtered_scaffold.dart',
      'lib/screens/common/filter_sidebar.dart',
      'lib/widgets/active_filter_bar.dart',
      'lib/widgets/app_title_bar/app_title_bar_action.dart',
    };
    const constructors = [
      'FilterSidebar(',
      'ActiveFilterBar(',
      'AppTitleBarFilter(',
    ];

    final offenders = <String>[];
    for (final entity in Directory('lib').listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      final path = entity.path.replaceAll(r'\', '/');
      if (owners.contains(path)) continue;
      final lines = entity.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        for (final constructor in constructors) {
          if (lines[i].contains(constructor)) {
            offenders.add('$path:${i + 1}: ${lines[i].trim()}');
          }
        }
      }
    }

    expect(offenders, isEmpty,
        reason: 'use FilteredScaffold, which owns the funnel, the sidebar and '
            'the active-filter strip');
  });
}
