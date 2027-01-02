import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../database/gtd_database.dart' show Todo;
import '../../providers/place_gate_provider.dart';
import '../../providers/projects_provider.dart';
import '../../widgets/app_title_bar/app_title_bar.dart';
import '../../widgets/capture/capture_action.dart';
import '../../widgets/ignored_link_card.dart';
import '../../widgets/outcome_ring.dart';
import '../../widgets/outcome_row.dart';
import '../../widgets/starts_after_picker.dart' show joinTitles;
import 'rename_project_sheet.dart';

/// What the page of a Project with no Outcomes says.
const projectEmptyPool = [
  'Nothing in it yet, sir.',
  'A name, sir, and as yet nothing more.',
];

/// How many rows an opened fold shows before "Show all".
const _foldPreviewCount = 4;

const _monthNames = [
  'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
  'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec', //
];

const _quiet = Color(0xFF6B7280);

/// A Project's own page (issue #1761): its open Outcomes, and at the foot the
/// done and the trashed ones, folded.
///
/// When the Project goes — here or on another device — the page leaves for
/// Next.
class ProjectScreen extends ConsumerStatefulWidget {
  const ProjectScreen({super.key, required this.projectId});

  final String projectId;

  @override
  ConsumerState<ProjectScreen> createState() => _ProjectScreenState();
}

class _ProjectScreenState extends ConsumerState<ProjectScreen> {
  final String _emptyLine =
      projectEmptyPool[Random().nextInt(projectEmptyPool.length)];

  void _back() =>
      context.canPop() ? context.pop() : context.go('/next');

  @override
  Widget build(BuildContext context) {
    final project = ref.watch(projectProvider(widget.projectId));
    if (project.hasValue && project.value == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) context.go('/next');
      });
    }
    final outcomes =
        ref.watch(projectOutcomesProvider(widget.projectId)).value;
    final name = project.value?.name;
    // The order of one Outcome says nothing.
    final canOrder = outcomes != null && _openCount(outcomes) >= 2;

    return Scaffold(
      backgroundColor: Colors.white,
      // The bar is in the body, not in `Scaffold.appBar`: a long name wraps.
      body: Column(
        children: [
          AppTitleBar(
            title: name ?? '',
            wrapTitle: true,
            overline: const AppTitleBarOverline(
              label: 'PROJECT',
              icon: Icons.account_tree_outlined,
            ),
            onLeadingPressed: _back,
            pinnedAction: captureAction(context),
            menuActions: [
              if (name != null)
                AppTitleBarAction(
                  key: const Key('project_rename'),
                  icon: Icons.edit_outlined,
                  label: 'Rename',
                  onPressed: () => unawaited(showRenameProjectSheet(
                    context,
                    projectId: widget.projectId,
                    name: name,
                  )),
                ),
              if (canOrder)
                AppTitleBarAction(
                  key: const Key('project_order'),
                  icon: Icons.start,
                  label: 'What needs what',
                  onPressed: _openOrder,
                ),
            ],
          ),
          Expanded(
            child: outcomes == null
                ? const SizedBox.shrink()
                : SafeArea(top: false, child: _body(outcomes)),
          ),
        ],
      ),
    );
  }

  void _openOrder() =>
      unawaited(context.push('/projects/${widget.projectId}/order'));

  static int _openCount(ProjectOutcomes outcomes) =>
      outcomes.canStart.length +
      outcomes.waiting.length +
      outcomes.later.length;

  Widget _body(ProjectOutcomes outcomes) {
    final canStart = outcomes.canStart;
    final waiting = outcomes.waiting;
    final done = outcomes.done;
    final trashed = outcomes.trashed;
    final later = outcomes.later;
    // One at a time, the oldest first.
    final ignored = outcomes.ignored.firstOrNull;
    final placeNames = ref.watch(currentPlaceNamesProvider);

    Widget openRow(Todo todo,
            {IconData? icon, Widget? ring, Widget? secondary}) =>
        OutcomeRow(
          key: ValueKey(todo.id),
          title: todo.title,
          priority: todo.priority,
          leading: ring ??
              Icon(icon,
                  size: 20,
                  color:
                      secondary == null ? const Color(0xFF2667B7) : _quiet),
          secondary: secondary,
          energyLevel: todo.energyLevel,
          timeEstimateMinutes: todo.timeEstimate,
          dueDate: todo.dueDate,
          placeName: placeNames[todo.id],
          framed: false,
          onTap: () => context.push('/task/${todo.id}'),
        );

    return ListView(
      padding: const EdgeInsets.only(bottom: 24),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
          // The link drops under the count where there is no room beside it.
          child: SizedBox(
            width: double.infinity,
            child: Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  '${_openCount(outcomes)} open',
                  style: const TextStyle(fontSize: 13, color: _quiet),
                ),
                if (_openCount(outcomes) >= 2)
                  TextButton(
                    key: const Key('project_order_link'),
                    onPressed: _openOrder,
                    child: const Text('What needs what'),
                  ),
              ],
            ),
          ),
        ),
        if (ignored != null)
          IgnoredLinkCard(
              key: ValueKey(ignored.link.id), ignored: ignored),
        if (canStart.isNotEmpty) ...[
          const _Heading('Can start now'),
          for (final todo in canStart)
            openRow(todo, icon: Icons.radio_button_checked),
        ],
        if (waiting.isNotEmpty) ...[
          const _Heading('Waiting For'),
          for (final item in waiting)
            openRow(
              item.outcome,
              icon: Icons.hourglass_empty,
              secondary: _waitingFor(item.personNames),
            ),
        ],
        if (later.isNotEmpty) ...[
          const _Heading('Later'),
          for (final item in later)
            openRow(
              item.outcome,
              ring: DashedRing(
                semanticLabel:
                    'Starts after ${joinTitles(item.startsAfterTitles)}',
              ),
              secondary: item.personNames.isEmpty
                  ? null
                  : _waitingFor(item.personNames),
            ),
        ],
        if (canStart.isEmpty &&
            waiting.isEmpty &&
            later.isEmpty &&
            done.isEmpty &&
            trashed.isEmpty)
          Padding(
            padding: const EdgeInsets.all(32),
            child: Text(
              _emptyLine,
              key: const Key('project_empty'),
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 14, color: _quiet),
            ),
          ),
        if (done.isNotEmpty)
          _Fold(
            label: '${done.length} done',
            icon: Icons.check_circle_outline,
            outcomes: done,
            said: (todo) => _doneSaid(todo.doneAt!),
          ),
        if (trashed.isNotEmpty)
          _Fold(
            label: '${trashed.length} trashed',
            icon: Icons.delete_outline,
            outcomes: trashed,
            said: (_) => 'In Trash',
          ),
      ],
    );
  }

  static Widget _waitingFor(List<String> personNames) => Text(
        'Waiting for ${personNames.join(', ')}',
        style: const TextStyle(fontSize: 13, color: _quiet),
      );

  static String _doneSaid(String doneAt) {
    final day = DateTime.parse(doneAt).toLocal();
    return 'Done ${day.day} ${_monthNames[day.month - 1]}';
  }
}

class _Heading extends StatelessWidget {
  const _Heading(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
        child: Semantics(
          header: true,
          child: Text(
            text,
            style: const TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              letterSpacing: 1.2,
              color: _quiet,
            ),
          ),
        ),
      );
}

/// A count that opens to the first few of its Outcomes, then to all of them.
class _Fold extends StatefulWidget {
  const _Fold({
    required this.label,
    required this.icon,
    required this.outcomes,
    required this.said,
  });

  final String label;
  final IconData icon;
  final List<Todo> outcomes;

  /// The line under a row's title.
  final String Function(Todo) said;

  @override
  State<_Fold> createState() => _FoldState();
}

class _FoldState extends State<_Fold> {
  bool _open = false;
  bool _all = false;

  @override
  Widget build(BuildContext context) {
    final count = widget.outcomes.length;
    final shown = _all
        ? widget.outcomes
        : widget.outcomes.take(_foldPreviewCount).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Divider(height: 1),
        Semantics(
          button: true,
          expanded: _open,
          child: InkWell(
            onTap: () => setState(() => _open = !_open),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
              child: Row(
                children: [
                  Icon(widget.icon, size: 20, color: _quiet),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      widget.label,
                      style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        color: _quiet,
                      ),
                    ),
                  ),
                  Icon(_open ? Icons.expand_less : Icons.expand_more,
                      color: _quiet),
                ],
              ),
            ),
          ),
        ),
        if (_open) ...[
          for (final todo in shown)
            OutcomeRow(
              key: ValueKey(todo.id),
              title: todo.title,
              priority: null,
              leading: Icon(widget.icon, size: 20, color: _quiet),
              secondary: Text(
                widget.said(todo),
                style: const TextStyle(fontSize: 13, color: _quiet),
              ),
              titleStyle: const TextStyle(color: _quiet),
              framed: false,
              onTap: () => context.push('/task/${todo.id}'),
            ),
          if (!_all && count > _foldPreviewCount)
            TextButton(
              onPressed: () => setState(() => _all = true),
              child: Text('Show all $count'),
            ),
        ],
      ],
    );
  }
}
