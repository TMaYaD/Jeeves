/// The suggested Outcome title for one Capture (issue #1433).
///
/// One notifier per Capture text, held in memory only: nothing here is
/// written, and the suggestion never reaches the Capture or the Outcome until
/// the user routes the Capture as they do today. It is not auto-disposed, so
/// Back and forward neither ask the model again nor bring a dismissed
/// suggestion back; closing the app clears it.
library;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/on_device_model.dart';
import '../services/outcome_phrasing.dart';

/// The model this device can ask.
final onDeviceModelProvider = Provider<OnDeviceModel>((ref) {
  if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
    return const AndroidBuiltInModel();
  }
  return const NoOnDeviceModel();
});

/// Which Capture the suggestion is for, and the text it was asked from.
typedef OutcomeSuggestionKey = ({
  String captureId,
  String title,
  String? notes,
});

enum OutcomeSuggestionPhase { none, thinking, offered, accepted, dismissed }

/// Where the suggestion is, and the text once there is one.
@immutable
class OutcomeSuggestionState {
  const OutcomeSuggestionState({required this.phase, this.text});

  static const OutcomeSuggestionState none = OutcomeSuggestionState(
    phase: OutcomeSuggestionPhase.none,
  );

  final OutcomeSuggestionPhase phase;
  final String? text;
}

final outcomeSuggestionProvider = NotifierProvider.family<
  OutcomeSuggestionNotifier,
  OutcomeSuggestionState,
  OutcomeSuggestionKey
>(OutcomeSuggestionNotifier.new);

class OutcomeSuggestionNotifier extends Notifier<OutcomeSuggestionState> {
  OutcomeSuggestionNotifier(this.key);

  final OutcomeSuggestionKey key;

  /// A request is waiting for the model. A second `start` must not ask again.
  bool _asking = false;

  @override
  OutcomeSuggestionState build() => OutcomeSuggestionState.none;

  /// Asks the model for a suggestion, unless there is nothing to ask for.
  ///
  /// [draftUntouched] says the Outcome field still holds what it held when the
  /// suggestion was accepted; an accepted suggestion whose draft was lost is
  /// offered again, without asking the model a second time.
  Future<void> start({required bool draftUntouched}) async {
    if (state.phase == OutcomeSuggestionPhase.accepted) {
      if (draftUntouched) {
        state = OutcomeSuggestionState(
          phase: OutcomeSuggestionPhase.offered,
          text: state.text,
        );
      }
      return;
    }
    if (state.phase != OutcomeSuggestionPhase.none || _asking) return;

    _asking = true;
    try {
      final model = ref.read(onDeviceModelProvider);
      if (!await model.isReady()) return;
      if (!ref.mounted) return;

      state = const OutcomeSuggestionState(
        phase: OutcomeSuggestionPhase.thinking,
      );
      final answer = await model.generate(
        outcomePhrasingPrompt(title: key.title, notes: key.notes),
      );
      if (!ref.mounted) return;

      final text = cleanOutcomeSuggestion(answer, captureTitle: key.title);
      state = text == null
          ? OutcomeSuggestionState.none
          : OutcomeSuggestionState(
              phase: OutcomeSuggestionPhase.offered,
              text: text,
            );
    } finally {
      _asking = false;
    }
  }

  void accept() {
    state = OutcomeSuggestionState(
      phase: OutcomeSuggestionPhase.accepted,
      text: state.text,
    );
  }

  void dismiss() {
    state = const OutcomeSuggestionState(
      phase: OutcomeSuggestionPhase.dismissed,
    );
  }
}
