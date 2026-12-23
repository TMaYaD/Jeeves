/// Applies the Place a user chose in the place picker (issue #1507).
///
/// The picker writes nothing: it answers with the choice, and the surface
/// that opened it — an Outcome's Place chip, a Habit's detail pane — applies
/// it through this one helper, so the two cannot drift apart on what a
/// choice does.
library;

import 'package:flutter/material.dart';

import '../models/place_area.dart';
import '../models/place_choice.dart';
import '../providers/location_permission_flow.dart';
import '../services/location_source.dart';
import '../utils/failed_save_message.dart';

/// Applies the Place a user chose in the place picker through the writes of
/// the surface that opened it (an Outcome's current Action, a Habit).
///
/// Each write answers whether it landed. A write that answers false was
/// dropped on purpose (its target is gone or no longer current) and nothing
/// is said. A write that throws did not land: the user is told with
/// failedSaveMessage('Place'), because the picker has closed and nothing else
/// would say so. A pin that landed may ask for the location
/// (askForLocationAfterFirstSave).
///
/// [messenger] is taken before the picker opens: after the awaits the
/// surface that opened it may be gone, and the messenger is the part that
/// has to outlive it.
Future<void> applyPlaceChoice({
  required BuildContext context,
  required ScaffoldMessengerState messenger,
  required LocationSource locationSource,
  required PlaceChoice choice,
  required Future<bool> Function(String placeId) setNamedPlace,
  required Future<bool> Function(PlaceArea area, String? name) setPin,
  required Future<bool> Function() clearPlace,
}) async {
  switch (choice) {
    case NamedPlaceDraft(:final placeId):
      await _writePlace(messenger, () => setNamedPlace(placeId));
    case PinDraft(:final area, :final name):
      await _dropPin(
        context,
        messenger,
        locationSource: locationSource,
        area: area,
        name: name,
        setPin: setPin,
      );
    case ClearPlaceChoice():
      await _writePlace(messenger, clearPlace);
  }
}

/// Runs one write of the Place and reports a write that did not land.
///
/// Returns whether the write landed. A choice for a target that is no longer
/// the current one is dropped by the guard in the writer without an error,
/// so it stays silent: there is nothing left to save. A write that throws is
/// a save that did not land, and the user is told — the picker has already
/// closed by then, so nothing else would say so.
Future<bool> _writePlace(
  ScaffoldMessengerState messenger,
  Future<bool> Function() write,
) async {
  try {
    return await write();
  } catch (e) {
    debugPrint('Saving the Place failed: $e');
    if (!messenger.mounted) return false;
    messenger.showSnackBar(
      SnackBar(content: Text(failedSaveMessage('Place'))),
    );
    return false;
  }
}

Future<void> _dropPin(
  BuildContext context,
  ScaffoldMessengerState messenger, {
  required LocationSource locationSource,
  required PlaceArea area,
  required String? name,
  required Future<bool> Function(PlaceArea area, String? name) setPin,
}) async {
  final dropped = await _writePlace(messenger, () => setPin(area, name));
  if (!dropped || !context.mounted) return;
  // A pin is a Place too: the first one saved may ask for the location. A
  // pin that was not written — the target is no longer the current one — is
  // no Place saved, so it asks nothing.
  await askForLocationAfterFirstSave(context, locationSource);
}
