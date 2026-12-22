/// An Outcome's **Labels** and the people it waits on, as one block.
///
/// Task detail and the Daily Planning peek draw this block, so the two
/// surfaces cannot drift apart (issue #1505). The people are listed
/// alphabetically on both, ignoring case.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../database/gtd_database.dart';
import '../providers/task_detail_provider.dart';
import 'dotted_add_button.dart';
import 'outcome_attribute_editors.dart';
import 'person_tag_picker.dart';
import 'tag_list.dart';

/// Sorts [people] by name, ignoring case, and by id when two names match.
///
/// Alphabetical means what a reader expects: `Adam` before `adam` before
/// `Zoe`. A case-sensitive sort would put every capitalised name first.
/// Ties keep a stable order by id, so the list does not shuffle between
/// rebuilds.
List<Tag> sortPeopleByName(List<Tag> people) {
  final sorted = [...people]
    ..sort((a, b) {
      final byName = a.name.toLowerCase().compareTo(b.name.toLowerCase());
      return byName != 0 ? byName : a.id.compareTo(b.id);
    });
  return sorted;
}

/// The Labels of an Outcome and the people it waits on.
///
/// The block reads the Outcome's own tag rows, so both surfaces show the
/// same Labels in the same order and the same people in the same
/// alphabetical order. Tapping a Label opens the Labels editor; tapping the
/// people opens the person picker.
class OutcomeLabelsAndPeople extends ConsumerWidget {
  const OutcomeLabelsAndPeople({
    super.key,
    required this.outcomeId,
    required this.keyPrefix,
  });

  /// The Outcome whose Labels and people this block shows.
  final String outcomeId;

  /// Names the surface the block is drawn on — `task_detail` or
  /// `outcome_peek`. It keys the block's own controls, so each surface's
  /// tests find their own.
  final String keyPrefix;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tags = ref.watch(taskTagsProvider(outcomeId)).asData?.value ??
        const <Tag>[];
    final labels = tags.where((t) => t.type == 'context').toList();
    final people =
        sortPeopleByName(tags.where((t) => t.type == 'person').toList());

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const _SectionHeading('LABELS'),
        const SizedBox(height: 6),
        TagList(
          tags: labels,
          spacing: 12,
          runSpacing: 8,
          onTap: (_) => showOutcomeContextTagEditor(context, outcomeId),
          trailing: DottedAddButton(
            key: Key('${keyPrefix}_add_context'),
            onTap: () => showOutcomeContextTagEditor(context, outcomeId),
          ),
        ),
        const SizedBox(height: 16),
        const _SectionHeading('WAITING FOR'),
        const SizedBox(height: 6),
        InkWell(
          key: Key('${keyPrefix}_delegates'),
          onTap: () => showPersonTagPicker(
            context,
            todoId: outcomeId,
            assignedPersonTagIds: people.map((t) => t.id).toSet(),
            assignedPersonTags: people,
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Text(
              people.isEmpty ? 'Nobody' : people.map((t) => t.name).join(', '),
              style: TextStyle(
                fontSize: 14,
                color: people.isEmpty
                    ? const Color(0xFF9CA3AF)
                    : const Color(0xFF374151),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// The block's heading: small, spaced, grey, upper-cased.
class _SectionHeading extends StatelessWidget {
  const _SectionHeading(this.label);

  final String label;

  @override
  Widget build(BuildContext context) {
    return Text(
      label,
      style: const TextStyle(
        fontSize: 11,
        fontWeight: FontWeight.bold,
        letterSpacing: 1.2,
        color: Color(0xFF9CA3AF),
      ),
    );
  }
}
