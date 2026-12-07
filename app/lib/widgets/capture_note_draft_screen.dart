/// The editable draft a Capture's text joins an existing Outcome's notes
/// through (#1191).
///
/// Picking an Outcome opens that Outcome's notes with the Capture's text added
/// at the end, and the whole draft is editable — existing notes included, so
/// the new text can be reworded or worked into what is already there. Nothing
/// is written until the user saves; backing out leaves the Outcome and the
/// Capture exactly as they were.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../database/gtd_database.dart';
import '../providers/auth_provider.dart';
import '../providers/database_provider.dart';
import '../services/clarification_service.dart';
import '../utils/capture_note_text.dart';
import 'app_title_bar/app_title_bar.dart';
import 'capture/capture_action.dart';

const _textGray = Color(0xFF6B7280);
const _errorRed = Color(0xFFDC2626);

/// Shown when the save fails. The page stays open with the user's text, and
/// nothing was written — so the whole draft is still theirs to try again.
const _kSaveFailedMessage = "Couldn't save. Nothing was changed.";

/// Shown when the Capture or the Outcome the page is editing is gone. The
/// state is terminal: every further save would fail the same way, so the page
/// offers no recovery prompt (REQUIREMENTS.md, "Edits to a removed item are
/// dropped").
const _kMissingItemMessage = 'This item is no longer here';

/// Shown when the Outcome's notes changed on another Device while the draft
/// was open. Nothing was written; the draft stays open, and Save becomes
/// "Save anyway" so the user can overwrite the other change on purpose.
const _kNotesConflictMessage =
    'These notes changed on another device. Your text was not saved.';

/// Opens the draft page and answers whether something was saved.
///
/// [completesClarification] is the caller's mode: true in 1-1 (saving marks
/// the Capture clarified), false in n-m (saving writes the notes and the link,
/// and **Link only** — today's bare merge — is on offer).
Future<bool> openCaptureNoteDraft(
  BuildContext context, {
  required String captureId,
  required String outcomeId,
  required String captureTitle,
  String? captureNotes,
  required bool completesClarification,
}) async {
  final saved = await Navigator.of(context).push<bool>(
    MaterialPageRoute<bool>(
      builder: (_) => CaptureNoteDraftScreen(
        captureId: captureId,
        outcomeId: outcomeId,
        captureTitle: captureTitle,
        captureNotes: captureNotes,
        completesClarification: completesClarification,
      ),
    ),
  );
  return saved ?? false;
}

class CaptureNoteDraftScreen extends ConsumerStatefulWidget {
  const CaptureNoteDraftScreen({
    super.key,
    required this.captureId,
    required this.outcomeId,
    required this.captureTitle,
    this.captureNotes,
    required this.completesClarification,
  });

  final String captureId;
  final String outcomeId;
  final String captureTitle;
  final String? captureNotes;
  final bool completesClarification;

  @override
  ConsumerState<CaptureNoteDraftScreen> createState() =>
      _CaptureNoteDraftScreenState();
}

class _CaptureNoteDraftScreenState
    extends ConsumerState<CaptureNoteDraftScreen> {
  final TextEditingController _notes = TextEditingController();

  /// The Outcome as read when the page opened, or null while it is being read
  /// / when it is gone. The notes are read here rather than carried from the
  /// search result, so the window in which another Device could change them
  /// stays as short as possible.
  Todo? _outcome;

  bool _loading = true;
  bool _gone = false;
  bool _readFailed = false;

  /// True when the Capture or the Outcome was removed after the page opened.
  /// The state is terminal: the page shows the missing-item state and offers
  /// no way to write the draft, because the item it belongs to no longer
  /// exists and every further save would fail the same way.
  bool _missing = false;

  /// The Outcome's notes as they were read when the page opened. They are
  /// the baseline a save is held against, so another Device's edit is never
  /// overwritten without the user knowing.
  String? _baselineNotes;

  /// True once a save was held back because the Outcome's notes changed
  /// elsewhere. The next save overwrites them on purpose.
  bool _conflict = false;

  /// True while a save or a link-only write is in flight.
  bool _saving = false;

  /// True once that write has landed and the page is waiting one frame to
  /// leave. The controls stay shut; only the route's pop guard reopens.
  bool _leaving = false;

  /// Set when one of those writes fails, cleared when the next one starts.
  String? _failure;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    _notes.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final Todo? outcome;
    try {
      outcome = await ref.read(databaseProvider).todoDao.getTodo(
            widget.outcomeId,
          );
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _readFailed = true;
      });
      return;
    }
    if (!mounted) return;
    if (outcome == null) {
      setState(() {
        _loading = false;
        _gone = true;
      });
      return;
    }
    final found = outcome;
    final draft = notesWithCaptureAdded(
      existingNotes: found.notes,
      captureTitle: widget.captureTitle,
      captureNotes: widget.captureNotes,
    );
    _notes.text = draft;
    // The cursor belongs at the end: the Capture's text is what the user came
    // to edit.
    _notes.selection = TextSelection.collapsed(offset: draft.length);
    setState(() {
      _outcome = found;
      _baselineNotes = found.notes;
      _loading = false;
    });
  }

  /// Runs [write] with the page shut, and pops `true` when it lands.
  Future<void> _run(Future<void> Function() write) async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _failure = null;
    });
    try {
      await write();
    } on CaptureNotFoundError {
      // The Capture is gone: nothing this page holds can be written any more.
      if (!mounted) return;
      setState(() {
        _saving = false;
        _missing = true;
      });
      return;
    } on OutcomeNotFoundError {
      // The Outcome is gone: the same.
      if (!mounted) return;
      setState(() {
        _saving = false;
        _missing = true;
      });
      return;
    } on OutcomeNotesConflictError {
      // Another Device changed the notes while the draft was open. Nothing
      // was written; the draft stays open and the user decides.
      if (!mounted) return;
      setState(() {
        _saving = false;
        _conflict = true;
      });
      return;
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _failure = _kSaveFailedMessage;
      });
      return;
    }
    if (!mounted) return;
    // The page blocks every pop while a write is in flight. A write that
    // takes longer than one frame has already built that guard, so reopen the
    // route before asking it to leave. Keep every control shut until the pop:
    // the write has landed and must not be started a second time.
    setState(() => _leaving = true);
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted) return;
    Navigator.of(context).pop(true);
  }

  Future<void> _save() => _run(
        () => ref.read(clarificationServiceProvider).addCaptureAsNote(
              widget.captureId,
              widget.outcomeId,
              outcomeNotes: _notes.text,
              completesClarification: widget.completesClarification,
              userId: ref.read(currentUserIdProvider),
              // Held against the notes as they were read: another Device's
              // edit is never overwritten by accident. After a conflict the
              // user has seen it and says so.
              expectedOutcomeNotes: _baselineNotes,
              checkOutcomeNotes: !_conflict,
            ),
      );

  Future<void> _linkOnly() => _run(
        () => ref.read(clarificationServiceProvider).mergeIntoOutcome(
              widget.captureId,
              widget.outcomeId,
              userId: ref.read(currentUserIdProvider),
            ),
      );

  @override
  Widget build(BuildContext context) {
    return PopScope(
      // Platform back must not interrupt a write that is landing.
      canPop: !_saving || _leaving,
      child: Scaffold(
        appBar: AppTitleBar(
          title: 'Add to Outcome',
          leadingEnabled: !_saving,
          // A Capture started beside this save would land on a screen the
          // user is in the middle of leaving.
          pinnedAction: _saving ? null : captureAction(context),
        ),
        backgroundColor: const Color(0xFFF9FAFB),
        body: _buildBody(context),
      ),
    );
  }

  Widget _buildBody(BuildContext context) {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_gone) {
      return const Center(
        child: Text(
          'This Outcome is no longer here',
          style: TextStyle(fontSize: 15, color: _textGray),
        ),
      );
    }
    if (_readFailed) {
      return const Center(
        child: Text(
          "Couldn't open this Outcome",
          style: TextStyle(fontSize: 15, color: _textGray),
        ),
      );
    }
    if (_missing) {
      return const Center(
        child: Text(
          _kMissingItemMessage,
          style: TextStyle(fontSize: 15, color: _textGray),
        ),
      );
    }
    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(
        24,
        24,
        24,
        MediaQuery.of(context).viewInsets.bottom + 24,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            _outcome!.title,
            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 16),
          TextField(
            key: const Key('capture_note_draft'),
            controller: _notes,
            enabled: !_saving,
            maxLines: null,
            minLines: 8,
            textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(
              labelText: 'Notes',
              border: OutlineInputBorder(),
              alignLabelWithHint: true,
            ),
          ),
          if (_failure != null) ...[
            const SizedBox(height: 12),
            Text(
              _failure!,
              key: const Key('capture_note_draft_failure'),
              style: const TextStyle(fontSize: 13, color: _errorRed),
            ),
          ],
          if (_conflict) ...[
            const SizedBox(height: 12),
            Text(
              _kNotesConflictMessage,
              key: const Key('capture_note_draft_conflict'),
              style: const TextStyle(fontSize: 13, color: _errorRed),
            ),
          ],
          const SizedBox(height: 20),
          SizedBox(
            width: double.infinity,
            child: FilledButton(
              onPressed: _saving ? null : () => unawaited(_save()),
              child: Text(_conflict ? 'Save anyway' : 'Save'),
            ),
          ),
          if (!widget.completesClarification) ...[
            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton(
                onPressed: _saving ? null : () => unawaited(_linkOnly()),
                child: const Text('Link only'),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
