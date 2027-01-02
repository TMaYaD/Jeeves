/// "What needs what" (issue #1334): each open Outcome of a Project with what it
/// starts after, a cross to take a link away and a button to add one.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../database/gtd_database.dart' show Todo;
import '../../providers/projects_provider.dart';
import '../../widgets/app_title_bar/app_title_bar.dart';
import '../../widgets/capture/capture_action.dart';
import '../../widgets/outcome_ring.dart';
import '../../widgets/starts_after_picker.dart';

const _ink = Color(0xFF1A1A2E);
const _quiet = Color(0xFF6B7280);
const _blue = Color(0xFF2667B7);

class ProjectOrderScreen extends ConsumerWidget {
  const ProjectOrderScreen({super.key, required this.projectId});

  final String projectId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final project = ref.watch(projectProvider(projectId));
    if (project.hasValue && project.value == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (context.mounted) context.go('/next');
      });
    }
    final order = ref.watch(projectOrderProvider(projectId)).value;

    return Scaffold(
      backgroundColor: Colors.white,
      body: Column(
        children: [
          AppTitleBar(
            title: 'What needs what',
            wrapTitle: true,
            overline: AppTitleBarOverline(
              label: (project.value?.name ?? '').toUpperCase(),
              icon: Icons.account_tree_outlined,
            ),
            onLeadingPressed: () => context.canPop()
                ? context.pop()
                : context.go('/projects/$projectId'),
            pinnedAction: captureAction(context),
          ),
          Expanded(
            child: order == null
                ? const SizedBox.shrink()
                : SafeArea(top: false, child: _body(context, ref, order)),
          ),
        ],
      ),
    );
  }

  Widget _body(BuildContext context, WidgetRef ref, ProjectOrder order) {
    // Those that start after nothing first.
    final rows = [
      for (final outcome in order.open)
        if (order.openEarlier(outcome.id).isEmpty) outcome,
      for (final outcome in order.open)
        if (order.openEarlier(outcome.id).isNotEmpty) outcome,
    ];
    return ListView(
      padding: const EdgeInsets.only(bottom: 24),
      children: [
        const Padding(
          padding: EdgeInsets.fromLTRB(16, 8, 16, 8),
          child: Text(
            'What has to finish before each one can start.',
            style: TextStyle(fontSize: 13, color: _quiet),
          ),
        ),
        for (final outcome in rows)
          _OrderRow(
            key: Key('order_row_${outcome.id}'),
            projectId: projectId,
            outcome: outcome,
            earlier: order.openEarlier(outcome.id),
            canAdd: order.offeredFor(outcome.id).length >
                order.openEarlier(outcome.id).length,
          ),
      ],
    );
  }
}

class _OrderRow extends ConsumerStatefulWidget {
  const _OrderRow({
    super.key,
    required this.projectId,
    required this.outcome,
    required this.earlier,
    required this.canAdd,
  });

  final String projectId;
  final Todo outcome;
  final List<Todo> earlier;
  final bool canAdd;

  @override
  ConsumerState<_OrderRow> createState() => _OrderRowState();
}

class _OrderRowState extends ConsumerState<_OrderRow> {
  final _focus = FocusNode();

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  void _remove(Todo earlier) {
    unawaited(applyStartsAfter(
      actions: ref.read(startsAfterActionsProvider),
      messenger: ScaffoldMessenger.maybeOf(context),
      outcomeId: widget.outcome.id,
      message: '${widget.outcome.title} no longer starts after '
          '${earlier.title}',
      remove: [earlier.id],
    ));
  }

  void _choose() {
    final row = context.findRenderObject()! as RenderBox;
    unawaited(chooseStartsAfter(
      context,
      ref,
      projectId: widget.projectId,
      outcomeId: widget.outcome.id,
      lineRect: row.localToGlobal(Offset.zero) & row.size,
      lineFocus: _focus,
    ));
  }

  @override
  Widget build(BuildContext context) {
    final title = widget.outcome.title;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 8, 0),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: widget.earlier.isEmpty
                ? const Icon(Icons.radio_button_checked,
                    size: 20, color: _blue)
                : const DashedRing(),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title,
                    style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w500,
                        color: _ink)),
                for (final earlier in widget.earlier)
                  Row(
                    children: [
                      const Icon(Icons.start, size: 18, color: _quiet),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text('Starts after ${earlier.title}',
                            style: const TextStyle(
                                fontSize: 14, color: _quiet)),
                      ),
                      IconButton(
                        key: Key(
                            'order_remove_${widget.outcome.id}_${earlier.id}'),
                        tooltip: '$title: remove “Starts after '
                            '${earlier.title}”',
                        icon: const Icon(Icons.close,
                            size: 20, color: _quiet),
                        onPressed: () => _remove(earlier),
                      ),
                    ],
                  ),
                if (widget.canAdd)
                  Semantics(
                    container: true,
                    button: true,
                    label: '$title: choose what it starts after',
                    excludeSemantics: true,
                    onTap: _choose,
                    child: TextButton.icon(
                      key: Key('order_add_${widget.outcome.id}'),
                      focusNode: _focus,
                      style: TextButton.styleFrom(
                        padding: const EdgeInsets.only(right: 12),
                        minimumSize: const Size(44, 44),
                        foregroundColor: _blue,
                      ),
                      icon: const Icon(Icons.add, size: 18),
                      label: Text(widget.earlier.isEmpty
                          ? 'Starts after…'
                          : 'And after…'),
                      onPressed: _choose,
                    ),
                  )
                else if (widget.earlier.isEmpty)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 12),
                    child: Text('Starts after nothing',
                        style: TextStyle(fontSize: 14, color: _quiet)),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
