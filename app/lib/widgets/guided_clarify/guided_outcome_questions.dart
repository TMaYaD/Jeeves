/// S2–S4 of the guided clarify flow: the Outcome and its next action, adding
/// to an Outcome that already exists, and who does it.
library;

import 'package:flutter/material.dart';

import '../../database/gtd_database.dart';
import '../outcome_picker_sheet.dart';
import '../outcome_suggestion_row.dart';
import 'guided_clarify.dart' show GuidedChoiceRow;
import 'guided_clarify_flow.dart';

/// S2: "What's the expected outcome?" and the optional next action.
class GuidedOutcomeQuestion extends StatefulWidget {
  const GuidedOutcomeQuestion({
    super.key,
    required this.capture,
    required this.answers,
    required this.onContinue,
    required this.onAlreadyHaveThisOne,
    this.onDraftChanged,
  });

  final Capture capture;
  final GuidedClarifyAnswers answers;

  /// Called with the answers updated by this screen.
  final ValueChanged<GuidedClarifyAnswers> onContinue;

  /// Called with what was typed so far, so Back from S3 finds it again.
  final ValueChanged<GuidedClarifyAnswers> onAlreadyHaveThisOne;

  /// Called with every edit, so Back and Skip keep what was typed.
  final ValueChanged<GuidedClarifyAnswers>? onDraftChanged;

  @override
  State<GuidedOutcomeQuestion> createState() => _GuidedOutcomeQuestionState();
}

class _GuidedOutcomeQuestionState extends State<GuidedOutcomeQuestion> {
  late final TextEditingController _outcome;
  late final TextEditingController _nextAction;
  late final TextEditingController _notes;
  late bool _showNotes;

  // SCAFFOLD(#1385): no "Add another outcome" link on S2. Remove when #1385
  // lands.

  @override
  void initState() {
    super.initState();
    final a = widget.answers;
    _outcome = TextEditingController(text: a.outcome)..addListener(_changed);
    _nextAction = TextEditingController(text: a.nextAction)
      ..addListener(_changed);
    _showNotes = a.notes != null;
    _notes = TextEditingController(text: a.notes ?? widget.capture.notes ?? '')
      ..addListener(_changed);
  }

  @override
  void dispose() {
    _outcome.dispose();
    _nextAction.dispose();
    _notes.dispose();
    super.dispose();
  }

  void _changed() {
    setState(() {});
    widget.onDraftChanged?.call(_typed());
  }

  bool get _canContinue => _outcome.text.trim().isNotEmpty;

  GuidedClarifyAnswers _typed() => widget.answers.copyWith(
    outcome: _outcome.text.trim(),
    nextAction: _nextAction.text.trim(),
    notes: _showNotes ? _notes.text : null,
  );

  void _continue() => widget.onContinue(_typed());

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text("What's the expected outcome?", style: theme.textTheme.titleLarge),
        const SizedBox(height: 12),
        TextField(
          key: const Key('guided_outcome_field'),
          controller: _outcome,
          autofocus: true,
          minLines: 2,
          maxLines: 4,
          textCapitalization: TextCapitalization.sentences,
          decoration: const InputDecoration(
            hintText: 'Car insurance renewed',
            border: OutlineInputBorder(),
          ),
        ),
        OutcomeSuggestionRow(
          capture: widget.capture,
          draftUntouched: _outcome.text.isEmpty,
          onUse: (text) {
            _outcome.text = text;
            _outcome.selection = TextSelection.collapsed(
              offset: _outcome.text.length,
            );
            return true;
          },
        ),
        Align(
          alignment: Alignment.centerLeft,
          child: Wrap(
            children: [
              TextButton.icon(
                key: const Key('guided_already_have'),
                onPressed: () => widget.onAlreadyHaveThisOne(_typed()),
                icon: const Icon(Icons.search),
                label: const Text('I already have this one'),
              ),
              if (!_showNotes)
                TextButton.icon(
                  key: const Key('guided_add_notes'),
                  onPressed: () {
                    setState(() => _showNotes = true);
                    widget.onDraftChanged?.call(_typed());
                  },
                  icon: const Icon(Icons.notes),
                  label: const Text('Add notes'),
                ),
              TextButton.icon(
                key: const Key('guided_copy_capture_text'),
                onPressed: () {
                  _outcome.text = widget.capture.title;
                  _outcome.selection = TextSelection.collapsed(
                    offset: _outcome.text.length,
                  );
                },
                icon: const Icon(Icons.content_copy),
                label: const Text('Use the Capture text'),
              ),
            ],
          ),
        ),
        if (_showNotes) ...[
          TextField(
            key: const Key('guided_notes_field'),
            controller: _notes,
            minLines: 2,
            maxLines: 6,
            textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(
              labelText: 'Notes',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 12),
        ],
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              "What's the next physical action?",
              style: theme.textTheme.titleSmall,
            ),
            Text('Optional', style: theme.textTheme.labelSmall),
          ],
        ),
        const SizedBox(height: 8),
        TextField(
          key: const Key('guided_next_action_field'),
          controller: _nextAction,
          textCapitalization: TextCapitalization.sentences,
          decoration: const InputDecoration(
            hintText: 'Call the broker for a quote',
            border: OutlineInputBorder(),
          ),
        ),
        const SizedBox(height: 16),
        FilledButton.icon(
          key: const Key('guided_continue'),
          icon: const Icon(Icons.arrow_forward),
          onPressed: _canContinue ? _continue : null,
          label: const Text('Continue'),
        ),
      ],
    );
  }
}

/// S3: "Which Outcome is it about?"
class GuidedExistingOutcomeQuestion extends StatelessWidget {
  const GuidedExistingOutcomeQuestion({
    super.key,
    required this.excludedOutcomeIds,
    required this.onPicked,
  });

  /// Outcomes this Capture already claims; offering one would append the same
  /// text a second time.
  final Set<String> excludedOutcomeIds;
  final ValueChanged<Todo> onPicked;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('Which Outcome is it about?', style: theme.textTheme.titleLarge),
        const SizedBox(height: 12),
        OutcomeSearchBody(
          excludedOutcomeIds: excludedOutcomeIds,
          showNextAction: true,
          onPicked: onPicked,
        ),
        const SizedBox(height: 12),
        Text(
          'You review its notes, with this Capture added, before anything '
          'is saved.',
          style: theme.textTheme.bodySmall,
        ),
      ],
    );
  }
}

/// S4: "Who does it?", quoting the next action, else the outcome.
class GuidedWhoQuestion extends StatelessWidget {
  const GuidedWhoQuestion({
    super.key,
    required this.quote,
    required this.onAnswer,
  });

  final String quote;
  final ValueChanged<GuidedWho> onAnswer;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('Who does it?', style: theme.textTheme.titleLarge),
        const SizedBox(height: 8),
        Text('“$quote”', key: const Key('guided_quote')),
        const SizedBox(height: 16),
        GuidedChoiceRow(
          key: const Key('guided_who_me'),
          icon: Icons.person_outline,
          label: 'Me',
          highlighted: true,
          onTap: () => onAnswer(GuidedWho.me),
        ),
        GuidedChoiceRow(
          key: const Key('guided_who_someone_else'),
          icon: Icons.group_outlined,
          label: 'Someone else',
          onTap: () => onAnswer(GuidedWho.someoneElse),
        ),
      ],
    );
  }
}
