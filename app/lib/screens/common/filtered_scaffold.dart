/// The page frame of every screen that has the filter sidebar.
///
/// The funnel in the title bar, the sidebar that funnel opens and the
/// active-filter strip belong together: a screen that narrows its list must
/// say which filters narrow it. This wrapper is the one place the three are
/// wired, so a screen cannot carry the sidebar and forget the strip.
///
/// The strip is handed to the page rather than placed here, because its place
/// differs by screen. The rule is: directly above what the filters narrow, and
/// under any search field.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers/outcome_filter_provider.dart';
import '../../widgets/active_filter_bar.dart';
import '../../widgets/app_title_bar/app_title_bar.dart';
import 'filter_sidebar.dart';
import 'tag_cloud.dart';

class FilteredScaffold extends ConsumerWidget {
  const FilteredScaffold({
    super.key,
    this.scaffoldKey,
    this.filtered = true,
    required this.appBarBuilder,
    required this.bodyBuilder,
    this.onFilterSidebarClosed,
    this.drawer,
    this.backgroundColor,
  });

  /// The Scaffold's key, for a page that needs the Scaffold's own state (the
  /// bulk add page closes the open sidebar before it leaves).
  final GlobalKey<ScaffoldState>? scaffoldKey;

  /// Whether the page's list is narrowed by the sidebar's filters.
  ///
  /// False gives the page no funnel, no sidebar and no strip, and watches no
  /// filter provider: an unfiltered page never rebuilds for a filter it does
  /// not have.
  final bool filtered;

  /// Builds the title bar, with the pinned filter slot the wrapper owns —
  /// null when [filtered] is false, so the slot is freed.
  final PreferredSizeWidget Function(AppTitleBarFilter? filter) appBarBuilder;

  /// Builds the body, with the active-filter strip to place directly above
  /// what the filters narrow. It renders nothing while no filter is set, and
  /// it is empty when [filtered] is false.
  final Widget Function(BuildContext context, Widget activeFilterBar)
      bodyBuilder;

  /// Called when the filter sidebar closes, after the sidebar's own close has
  /// been recorded. A page that must act on the close (the bulk add page
  /// leaves once the sidebar is out of the way of its pop) acts here.
  final VoidCallback? onFilterSidebarClosed;

  /// The Scaffold's left drawer, for the shell.
  final Widget? drawer;

  /// The Scaffold's background colour.
  final Color? backgroundColor;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!filtered) {
      return Scaffold(
        key: scaffoldKey,
        drawer: drawer,
        backgroundColor: backgroundColor,
        appBar: appBarBuilder(null),
        body: bodyBuilder(context, const SizedBox.shrink()),
      );
    }

    return Scaffold(
      key: scaffoldKey,
      drawer: drawer,
      backgroundColor: backgroundColor,
      // The sidebar's filters narrow the page's list, so the sidebar belongs
      // on this page.
      endDrawer: const FilterSidebar(),
      onEndDrawerChanged: (isOpen) {
        if (isOpen) return;
        // The sidebar keeps its Label cloud mounted while closed, so the
        // close is recorded for it; then the page hears about the close.
        ref.read(tagCloudDrawerClosedCountProvider.notifier).recordClose();
        onFilterSidebarClosed?.call();
      },
      appBar: appBarBuilder(
        AppTitleBarFilter(active: ref.watch(outcomeFilterActiveProvider)),
      ),
      body: bodyBuilder(
        context,
        const SafeArea(top: false, bottom: false, child: ActiveFilterBar()),
      ),
    );
  }
}
