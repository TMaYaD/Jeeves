/// "Add Outcomes" from a Project's page (issue #1775): the open Outcomes the
/// user already has, to tick and bring in as one change with one Undo.
library;

import 'dart:async';

import 'package:flutter/material.dart' hide Intent;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../models/intent.dart';
import '../../providers/bulk_add_provider.dart' show bulkAddMatches;
import '../../providers/projects_provider.dart';
import '../../widgets/app_title_bar/app_title_bar.dart';
import '../../widgets/outcome_multi_select.dart';
import '../../widgets/project_batch_change.dart';
import '../../widgets/project_picker_sheet.dart';

const _quiet = Color(0xFF6B7280);

class AddOutcomesScreen extends ConsumerStatefulWidget {
  const AddOutcomesScreen({super.key, required this.projectId});

  final String projectId;

  @override
  ConsumerState<AddOutcomesScreen> createState() => _AddOutcomesScreenState();
}

class _AddOutcomesScreenState extends ConsumerState<AddOutcomesScreen> {
  final _search = TextEditingController();

  /// The ticked Outcomes, in the order they were ticked. Kept apart from the
  /// rows on show, so searching never drops a tick.
  final Set<String> _selectedIds = {};

  /// Set while a write is in flight, so a second tap cannot start another.
  bool _saving = false;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  void _leave() => context.canPop()
      ? context.pop()
      : context.go('/projects/${widget.projectId}');

  void _toggle(String id) => setState(() {
        if (!_selectedIds.remove(id)) _selectedIds.add(id);
      });

  Future<void> _add(String projectName, List<String> outcomeIds) async {
    if (_saving) return;
    _saving = true;
    final messenger = ScaffoldMessenger.maybeOf(context);
    final choice = ChosenProject(widget.projectId, projectName);
    late final ProjectBatchChange change;
    change = ProjectBatchChange(
      actions: ref.read(projectActionsProvider),
      messenger: messenger,
      outcomeIds: outcomeIds,
      // "Try again" can be tapped after the page has been left.
      onChanged: () {
        if (mounted && (ModalRoute.of(context)?.isCurrent ?? false)) _leave();
      },
      // There is no choice to make here: the Project is the page's own.
      onChooseAgain: () => unawaited(change.apply(choice)),
      onNothing: () => messenger?.showSnackBar(
          const SnackBar(content: Text('Nothing was added'))),
    );
    try {
      await change.apply(choice);
    } finally {
      _saving = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final project = ref.watch(projectProvider(widget.projectId));
    if (project.hasValue && project.value == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) context.go('/next');
      });
    }
    final name = project.value?.name;
    final all =
        ref.watch(outcomesToAddProvider(widget.projectId)).value;
    // One that has closed or gone while the page is open drops out.
    final listedIds = {for (final entry in all ?? const []) entry.outcome.id};
    final chosenIds = _selectedIds.where(listedIds.contains).toList();

    return Scaffold(
      backgroundColor: Colors.white,
      // The bar is in the body, not in `Scaffold.appBar`: large text wraps.
      body: Column(
        children: [
          AppTitleBar(
            title: 'Add Outcomes',
            wrapTitle: true,
            overline: AppTitleBarOverline(label: name ?? ''),
            leading: AppTitleBarLeading.close,
            onLeadingPressed: _leave,
          ),
          Expanded(
            // The sides only: the foot keeps clear of the bottom inset.
            child: SafeArea(
              top: false,
              bottom: false,
              child: Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
                    child: TextField(
                      key: const Key('add_outcomes_search'),
                      controller: _search,
                      onChanged: (_) => setState(() {}),
                      decoration: const InputDecoration(
                        hintText: 'Search your open Outcomes',
                        prefixIcon: Icon(Icons.search),
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                    ),
                  ),
                  Expanded(
                    child: all == null ? const SizedBox.shrink() : _list(all),
                  ),
                ],
              ),
            ),
          ),
          _foot(name, chosenIds),
        ],
      ),
    );
  }

  Widget _list(List<OutcomeToAdd> all) {
    final shown = [
      for (final entry in all)
        if (bulkAddMatches(entry.outcome, _search.text)) entry,
    ];
    if (shown.isEmpty) {
      return Center(
        child: Text(
          all.isEmpty ? 'No open Outcomes' : 'No Outcomes match the search',
          style: const TextStyle(color: _quiet),
        ),
      );
    }

    final alone = [
      for (final entry in shown)
        if (entry.projectName == null) entry,
    ];
    final elsewhere = [
      for (final entry in shown)
        if (entry.projectName != null) entry,
    ];
    // A heading is a String; every other item is a row.
    final items = <Object>[
      if (alone.isNotEmpty) ...['With no Project', ...alone],
      if (elsewhere.isNotEmpty) ...['In another Project', ...elsewhere],
    ];

    return ListView.builder(
      padding: const EdgeInsets.only(bottom: 16),
      itemCount: items.length,
      itemBuilder: (context, i) => switch (items[i]) {
        final String heading => Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
            child: Semantics(
              header: true,
              child: Text(
                heading,
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 1.2,
                  color: _quiet,
                ),
              ),
            ),
          ),
        final item => _row(item as OutcomeToAdd),
      },
    );
  }

  Widget _row(OutcomeToAdd entry) {
    final outcome = entry.outcome;
    return selectableOutcomeRow(
      key: Key('add_outcomes_row_${outcome.id}'),
      todo: outcome,
      selectionActive: true,
      selected: _selectedIds.contains(outcome.id),
      secondary: Text(
        entry.projectName ?? _whereNow(entry),
        style: const TextStyle(fontSize: 12, color: _quiet),
      ),
      onOpen: () {},
      onToggle: () => _toggle(outcome.id),
      onEnterSelection: null,
    );
  }

  /// Where an Outcome with no Project stands.
  static String _whereNow(OutcomeToAdd entry) {
    if (entry.outcome.intent == Intent.maybe.value) return 'Someday/Maybe';
    if (entry.personNames.isEmpty) return 'On Next';
    return 'Waiting for ${entry.personNames.join(', ')}';
  }

  Widget _foot(String? name, List<String> chosenIds) {
    final count = chosenIds.length;
    return Material(
      color: const Color(0xFFEFF6FF),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  '$count chosen',
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: Color(0xFF1A1A2E),
                  ),
                ),
              ),
              FilledButton(
                key: const Key('add_outcomes_confirm'),
                onPressed: name == null || count == 0
                    ? null
                    : () => unawaited(_add(name, chosenIds)),
                child: Text(count == 0 ? 'Add' : 'Add $count'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
