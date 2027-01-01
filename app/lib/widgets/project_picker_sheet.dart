/// The one sheet that finds a Project or names a new one (issue #1761).
///
/// It writes nothing: it closes with the user's [ProjectChoice], or with null
/// when the user chose nothing, and the caller makes the change.
library;

import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../database/gtd_database.dart' show Project, Projects;
import '../providers/projects_provider.dart';
import 'anchored_picker.dart';

/// What the user chose in the picker.
sealed class ProjectChoice {
  const ProjectChoice();
}

/// A Project that exists. It may be the one the Outcome is already in.
class ChosenProject extends ProjectChoice {
  const ChosenProject(this.projectId, this.name);

  final String projectId;
  final String name;
}

/// A new Project, to be made with this name.
class NewProjectName extends ProjectChoice {
  const NewProjectName(this.name);

  final String name;
}

/// Take the Outcome out of the Project it is in.
class TakeOutOfProject extends ProjectChoice {
  const TakeOutOfProject();
}

/// Jeeves's lines for a picker with no Project to list.
const noProjectsPool = <String>[
  'No Projects as yet, sir.',
  'You have none so far, sir.',
];

/// With more Projects than this, the three last used come first.
const _listWithoutLastUsed = 7;
const _lastUsedCount = 3;

const _ink = Color(0xFF1A1A2E);
const _muted = Color(0xFF6B7280);
const _blue = Color(0xFF2563EB);

/// Opens the picker: a bottom sheet, or on a wide screen a card beside the
/// line at [lineRect]. [currentProjectId] is the Project the Outcome is in,
/// and [outcomeId] the Outcome, so that the sheet can say what moving it cuts.
Future<ProjectChoice?> showProjectPickerSheet(
  BuildContext context, {
  String? currentProjectId,
  String? outcomeId,
  Rect? lineRect,
  FocusNode? lineFocus,
}) {
  return showPickerBesideLine<ProjectChoice>(
    context,
    lineRect: lineRect,
    lineFocus: lineFocus,
    builder: (_) => ProjectPicker(
        currentProjectId: currentProjectId, outcomeId: outcomeId),
  );
}

/// The picker's content. A choice pops the route it is shown in.
class ProjectPicker extends ConsumerStatefulWidget {
  const ProjectPicker({super.key, this.currentProjectId, this.outcomeId});

  final String? currentProjectId;
  final String? outcomeId;

  @override
  ConsumerState<ProjectPicker> createState() => _ProjectPickerState();
}

class _ProjectPickerState extends ConsumerState<ProjectPicker> {
  final _field = TextEditingController();

  /// Picked once, so the line does not change under the user's eyes.
  late final String _noneLine =
      noProjectsPool[Random().nextInt(noProjectsPool.length)];

  @override
  void dispose() {
    _field.dispose();
    super.dispose();
  }

  void _choose(ProjectChoice choice) => Navigator.of(context).pop(choice);

  @override
  Widget build(BuildContext context) {
    final listed = ref.watch(projectsProvider).value;
    // An id that names no Project reads as "No Project".
    final current = listed
        ?.map((p) => p.project)
        .where((p) => p.id == widget.currentProjectId)
        .firstOrNull;
    final outcomeId = widget.outcomeId;
    final tied = current != null &&
        outcomeId != null &&
        (ref.watch(projectOrderProvider(current.id)).value?.hasTie(outcomeId) ??
            false);

    return LayoutBuilder(
      builder: (context, constraints) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Flexible(
            child: CustomScrollView(
              shrinkWrap: true,
              slivers: [
                SliverToBoxAdapter(child: _title(current)),
                if (tied) SliverToBoxAdapter(child: _cost(current)),
                // Pinned, so the field stays in view while the list scrolls.
                PinnedHeaderSliver(child: _searchField()),
                if (listed != null)
                  SliverList.list(children: _rows(listed, current)),
                const SliverToBoxAdapter(child: SizedBox(height: 8)),
              ],
            ),
          ),
          if (current != null) ...[
            const Divider(height: 1),
            // A long name over the keyboard scrolls; it is never cut.
            ConstrainedBox(
              constraints:
                  BoxConstraints(maxHeight: constraints.maxHeight * 0.4),
              child: SingleChildScrollView(child: _takeOut(current)),
            ),
          ],
        ],
      ),
    );
  }

  Widget _takeOut(Project current) {
    return ListTile(
      key: const Key('project_picker_take_out'),
      leading: const Icon(Icons.close, color: _ink),
      title: Text(
        'Take it out of ${current.name}',
        style: const TextStyle(fontWeight: FontWeight.w700, color: _ink),
      ),
      onTap: () => _choose(const TakeOutOfProject()),
    );
  }

  Widget _title(Project? current) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 0),
      child: Text(
        current == null ? 'What would you call the whole thing?' : 'Project',
        style: const TextStyle(
          fontSize: 20,
          fontWeight: FontWeight.w700,
          color: _ink,
        ),
      ),
    );
  }

  /// Said before the choice: no dialog follows it.
  Widget _cost(Project current) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 4, 20, 0),
        child: Text(
          'Moving it cuts its ties to the rest of ${current.name}.',
          style: const TextStyle(color: _muted),
        ),
      );

  Widget _searchField() {
    return ColoredBox(
      color: Colors.white,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 8),
        child: TextField(
          key: const Key('project_picker_field'),
          controller: _field,
          onChanged: (_) => setState(() {}),
          textCapitalization: TextCapitalization.sentences,
          inputFormatters: const [ProjectNameLengthFormatter()],
          decoration: const InputDecoration(
            prefixIcon: Icon(Icons.search),
            hintText: 'Find one, or type a new name',
            hintMaxLines: 3,
            border: OutlineInputBorder(),
          ),
        ),
      ),
    );
  }

  List<Widget> _rows(List<ProjectWithCounts> listed, Project? current) {
    final query = _field.text.trim();
    Widget row(ProjectWithCounts entry, {String group = 'all'}) =>
        _ProjectRow(
          key: Key('project_row_${group}_${entry.project.id}'),
          entry: entry,
          query: query,
          ticked: entry.project.id == current?.id,
          onTap: () => _choose(
              ChosenProject(entry.project.id, entry.project.name)),
        );

    if (query.isNotEmpty) {
      final sought = query.toLowerCase();
      final matches = [
        for (final entry in listed)
          if (entry.project.name.toLowerCase().contains(sought)) entry,
      ];
      final exists = listed
          .any((e) => e.project.name.trim().toLowerCase() == sought);
      return [
        if (!exists) ...[
          ListTile(
            key: const Key('project_picker_new'),
            leading: const Icon(Icons.add, color: _blue),
            title: Text(
              'New Project “$query”',
              style: const TextStyle(
                  fontWeight: FontWeight.w700, color: _blue),
            ),
            onTap: () => _choose(NewProjectName(query)),
          ),
          const Divider(height: 1, indent: 20, endIndent: 20),
        ],
        if (matches.isEmpty)
          const Padding(
            padding: EdgeInsets.fromLTRB(20, 12, 20, 0),
            child: Text('You have none by that name.',
                style: TextStyle(color: _muted)),
          ),
        for (final entry in matches) row(entry),
      ];
    }

    if (listed.isEmpty) {
      return [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(_noneLine,
                  style: const TextStyle(
                      fontWeight: FontWeight.w700, color: _ink)),
              const SizedBox(height: 4),
              const Text('This Outcome could be the first of one.',
                  style: TextStyle(color: _muted)),
            ],
          ),
        ),
      ];
    }

    if (listed.length <= _listWithoutLastUsed) {
      return [for (final entry in listed) row(entry)];
    }

    final lastUsed = [...listed]..sort((a, b) {
        final byUse = (b.project.lastUsedAt ?? '')
            .compareTo(a.project.lastUsedAt ?? '');
        if (byUse != 0) return byUse;
        return a.project.name
            .toLowerCase()
            .compareTo(b.project.name.toLowerCase());
      });
    return [
      const _Heading('Last used'),
      for (final entry in lastUsed.take(_lastUsedCount))
        row(entry, group: 'last'),
      _Heading('All ${listed.length}'),
      for (final entry in listed) row(entry),
    ];
  }
}

class _Heading extends StatelessWidget {
  const _Heading(this.label);

  final String label;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 4),
        child: Text(
          label.toUpperCase(),
          style: const TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w700,
            letterSpacing: 1,
            color: _muted,
          ),
        ),
      );
}

class _ProjectRow extends StatelessWidget {
  const _ProjectRow({
    super.key,
    required this.entry,
    required this.query,
    required this.ticked,
    required this.onTap,
  });

  final ProjectWithCounts entry;
  final String query;
  final bool ticked;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      selected: ticked,
      leading: Icon(
        ticked ? Icons.radio_button_checked : Icons.radio_button_unchecked,
        color: ticked ? _blue : _muted,
      ),
      title: Text.rich(_name(), style: const TextStyle(color: _ink)),
      subtitle: Text(
        entry.openCount == 0 ? 'No Outcomes' : '${entry.openCount} open',
        style: const TextStyle(color: _muted),
      ),
      onTap: onTap,
    );
  }

  /// The name, with the part that matches [query] in bold.
  TextSpan _name() {
    final name = entry.project.name;
    final lower = name.toLowerCase();
    final at = query.isEmpty ? -1 : lower.indexOf(query.toLowerCase());
    // A few letters change length in lower case; their positions would lie.
    if (at < 0 || lower.length != name.length) return TextSpan(text: name);
    final end = at + query.length;
    return TextSpan(children: [
      TextSpan(text: name.substring(0, at)),
      TextSpan(
        text: name.substring(at, end),
        style: const TextStyle(fontWeight: FontWeight.w800),
      ),
      TextSpan(text: name.substring(end)),
    ]);
  }
}

/// Holds a typed name to the length a Project can store.
///
/// Counted as the store counts it, so what can be typed can be saved. A
/// character that would pass the limit is left out whole.
class ProjectNameLengthFormatter extends TextInputFormatter {
  const ProjectNameLengthFormatter();

  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    if (newValue.text.length <= Projects.maxNameLength) return newValue;
    final kept = StringBuffer();
    for (final character in newValue.text.characters) {
      if (kept.length + character.length > Projects.maxNameLength) break;
      kept.write(character);
    }
    final text = kept.toString();
    return TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
  }
}
