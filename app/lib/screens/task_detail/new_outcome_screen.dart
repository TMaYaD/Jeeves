/// The create state of the Outcome detail page (issue #1358).
///
/// The page the user reaches from "Add to Today's Plan" when the search finds
/// nothing: the Outcome detail page with the title filled in and nothing
/// stored yet. It holds a [NewOutcomeDraft] in memory and reaches no database
/// at all, so backing out of it writes nothing — the write happens once, in
/// the DAO, when the user confirms.
///
/// The fields are the ones that do not need a stored Outcome: title, notes,
/// Priority, Energy, Estimate and Due. Folder, Labels, Time, Place and
/// Waiting For are set from Now once the Outcome exists.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../models/new_outcome_draft.dart';
import '../../models/outcome_priority.dart';
import '../../providers/clock_provider.dart';
import '../../widgets/app_title_bar/app_title_bar.dart';
import '../../widgets/outcome_attribute_editors.dart';
import '../../widgets/outcome_attribute_strip.dart';

/// The Outcome detail page in its create state.
class NewOutcomeScreen extends ConsumerStatefulWidget {
  const NewOutcomeScreen({
    super.key,
    this.initialTitle = '',
    this.initialDraft,
  });

  /// The route the create state lives at.
  static const String routePath = '/add-to-plan/new';

  /// The location of the create state, with [title] filled in.
  ///
  /// The title travels as a query parameter, so the location stays a plain
  /// URI a router can hand out.
  static String location(String title) => Uri(
        path: routePath,
        queryParameters: {'title': title},
      ).toString();

  /// The one definition of the route. The app router and the test routers all
  /// use this, so the three cannot drift apart.
  static final GoRoute route = GoRoute(
    path: routePath,
    builder: (context, state) {
      final extra = state.extra;
      return NewOutcomeScreen(
        initialTitle: state.uri.queryParameters['title'] ?? '',
        // A draft handed back with the route is a draft the user already
        // typed and a failed create lost; it fills the form in again.
        initialDraft: extra is NewOutcomeDraft ? extra : null,
      );
    },
  );

  /// The title the search term gave the page.
  final String initialTitle;

  /// The draft the form opens with, when there is one. It is a draft the
  /// user already typed: a create that failed writes nothing, and the
  /// details must not be lost with it.
  final NewOutcomeDraft? initialDraft;

  @override
  ConsumerState<NewOutcomeScreen> createState() => _NewOutcomeScreenState();
}

class _NewOutcomeScreenState extends ConsumerState<NewOutcomeScreen> {
  late final TextEditingController _titleController;
  late final TextEditingController _notesController;
  OutcomePriority? _priority;
  String? _energyLevel;
  int? _timeEstimateMinutes;
  DateTime? _dueDate;

  @override
  void initState() {
    super.initState();
    final draft = widget.initialDraft;
    // A handed-back draft fills every field in; without one, only the title
    // the search term gave is filled in.
    _titleController =
        TextEditingController(text: draft?.title ?? widget.initialTitle);
    _notesController = TextEditingController(text: draft?.notes ?? '');
    _priority = draft?.priority;
    _energyLevel = draft?.energyLevel;
    _timeEstimateMinutes = draft?.timeEstimateMinutes;
    _dueDate = draft?.dueDate;
  }

  @override
  void dispose() {
    _titleController.dispose();
    _notesController.dispose();
    super.dispose();
  }

  /// The title as it will be stored: trimmed, and with its case kept.
  String get _title => _titleController.text.trim();

  Future<void> _pickPriority() async {
    await showOutcomePrioritySheet(
      context,
      current: _priority,
      onSelect: (level) {
        if (mounted) setState(() => _priority = level);
      },
    );
  }

  Future<void> _pickEnergy() async {
    await showOutcomeEnergyLevelSheet(
      context,
      current: _energyLevel,
      onSet: (level) {
        if (mounted) setState(() => _energyLevel = level);
      },
      onClear: () {
        if (mounted) setState(() => _energyLevel = null);
      },
    );
  }

  Future<void> _pickEstimate() async {
    await showOutcomeTimeEstimateSheet(
      context,
      null,
      current: _timeEstimateMinutes,
      showTimeboxedSwitch: false,
      onSaveEstimate: (minutes) async {
        if (mounted) setState(() => _timeEstimateMinutes = minutes);
      },
    );
  }

  Future<void> _pickDue() async {
    final picked = await pickOutcomeDueDate(
      context,
      _dueDate,
      now: ref.read(clockProvider)(),
    );
    // A dismissed picker means "no change", not "clear the date".
    if (picked != null && mounted) setState(() => _dueDate = picked);
  }

  /// Hands the draft back to the caller and leaves.
  void _confirm() {
    final title = _title;
    if (title.isEmpty) return;
    final notes = _notesController.text.trim();
    context.pop<NewOutcomeDraft>(NewOutcomeDraft(
      title: title,
      notes: notes.isEmpty ? null : notes,
      priority: _priority,
      energyLevel: _energyLevel,
      timeEstimateMinutes: _timeEstimateMinutes,
      dueDate: _dueDate,
    ));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.white,
      appBar: AppTitleBar(
        title: 'New Outcome',
        // The way out says what it does: it leaves the page, creating nothing.
        leadingTooltip: 'Cancel',
        onLeadingPressed: () => context.pop(),
      ),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: ListView(
              padding:
                  const EdgeInsets.symmetric(horizontal: 24, vertical: 8),
              children: [
                // The title, in the detail page's own styling.
                TextField(
                  key: const Key('new_outcome_title'),
                  controller: _titleController,
                  onChanged: (_) => setState(() {}),
                  style: const TextStyle(
                    fontSize: 24,
                    fontWeight: FontWeight.bold,
                    color: Colors.black,
                  ),
                  decoration: const InputDecoration(
                    isDense: true,
                    contentPadding: EdgeInsets.zero,
                    border: InputBorder.none,
                    hintText: 'Title',
                    hintStyle: TextStyle(color: Color(0xFFD1D5DB)),
                  ),
                  maxLines: null,
                ),
                const SizedBox(height: 16),
                // The attribute strip without the Time and Place chips: those
                // need a stored Outcome.
                OutcomeAttributeStrip(
                  keyPrefix: 'new_outcome_attribute',
                  energyLevel: _energyLevel,
                  timeEstimateMinutes: _timeEstimateMinutes,
                  dueDate: _dueDate,
                  priority: _priority?.storedRank,
                  onPriorityTap: () => _pickPriority(),
                  onEnergyTap: () => _pickEnergy(),
                  onEstimateTap: () => _pickEstimate(),
                  onDueTap: () => _pickDue(),
                  onClearDue: () => setState(() => _dueDate = null),
                ),
                const SizedBox(height: 24),
                Row(
                  children: [
                    Icon(Icons.notes, size: 16, color: Colors.grey[400]),
                    const SizedBox(width: 8),
                    const Text(
                      'NOTES',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 1.2,
                        color: Color(0xFF9CA3AF),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                TextField(
                  key: const Key('new_outcome_notes'),
                  controller: _notesController,
                  minLines: 4,
                  maxLines: null,
                  style: const TextStyle(
                      fontSize: 16, height: 1.5, color: Color(0xFF1F2937)),
                  decoration: const InputDecoration(
                    border: InputBorder.none,
                    isDense: true,
                    contentPadding: EdgeInsets.zero,
                    hintText:
                        'Start typing thoughts, checklists, or details for this task...',
                    hintStyle: TextStyle(color: Color(0xFFD1D5DB)),
                  ),
                ),
              ],
            ),
          ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
              child: FilledButton(
                key: const Key('new_outcome_confirm'),
                // Nothing to create without a title.
                onPressed: _title.isEmpty ? null : _confirm,
                child: const Text("Add to Today's Plan"),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
