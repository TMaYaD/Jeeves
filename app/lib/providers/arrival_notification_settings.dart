/// The Places the user asked to hear about on arrival (issue #1092).
///
/// The record is device-local: the ids live in shared preferences and are
/// never synced. A Place the user named on one phone is not a Place to
/// arrive at on another, and the permission that makes an arrival possible
/// belongs to the phone anyway.
///
/// The record says which Places the user has switched on. It does not say
/// whether the phone still allows the location — the OS does, and the switch
/// shows on only when both agree.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The device-local key holding the ids of the switched-on Places.
const String arrivalNotificationPlaceIdsKey = 'arrival_notification_place_ids';

/// Thrown when the phone would not keep the record of the switched-on Places.
///
/// The phone's preferences say so when the write fails for good, and a
/// switch that shows what the phone does not hold is a switch that lies.
class ArrivalPreferenceWriteFailed implements Exception {
  const ArrivalPreferenceWriteFailed();

  @override
  String toString() => 'The phone would not keep the arrival switch record.';
}

/// The ids of the Places whose arrival switch is on, on this device.
final arrivalPlaceIdsProvider =
    AsyncNotifierProvider<ArrivalPlaceIdsNotifier, Set<String>>(
  ArrivalPlaceIdsNotifier.new,
);

/// The device-local record of the switched-on Places.
class ArrivalPlaceIdsNotifier extends AsyncNotifier<Set<String>> {
  @override
  Future<Set<String>> build() async {
    final prefs = await SharedPreferences.getInstance();
    final stored = prefs.getStringList(arrivalNotificationPlaceIdsKey);
    if (stored == null || stored.isEmpty) return const <String>{};
    return Set<String>.unmodifiable(stored);
  }

  /// Turns the arrival switch on for [placeId].
  Future<void> turnOn(String placeId) =>
      _write((ids) => <String>{...ids, placeId});

  /// Turns the arrival switch off for [placeId]. The Place stays; only the
  /// switch goes.
  Future<void> turnOff(String placeId) => _remove(placeId);

  /// Forgets [placeId] for good: the Place is gone, so its id must not come
  /// back with the next write.
  Future<void> forget(String placeId) => _remove(placeId);

  /// Writes the record, keeping the stored ids and the ones Jeeves is
  /// changing in step.
  ///
  /// The record is published before it is written, so the switch answers at
  /// once. When the phone refuses the write, the published record is put
  /// back and the failure is raised: a switch that shows what the phone does
  /// not hold would be a switch that lies, and the change would come back on
  /// the next start.
  Future<void> _write(Set<String> Function(Set<String> ids) change) async {
    // Read the state after the load, not before: a change that started
    // earlier may have resumed first, and this one must build on its result.
    await future;
    final previous = state.value ?? const <String>{};
    final next = change(previous);
    final published = Set<String>.unmodifiable(next);
    state = AsyncData(published);
    final prefs = await SharedPreferences.getInstance();
    final kept = await prefs.setStringList(
      arrivalNotificationPlaceIdsKey,
      next.toList(growable: false),
    );
    if (kept) return;
    // Another change may have published its own record while this one was
    // being written; that one is newer, and it stays.
    if (identical(state.asData?.value, published)) state = AsyncData(previous);
    throw const ArrivalPreferenceWriteFailed();
  }

  /// Takes [placeId] out of the record.
  Future<void> _remove(String placeId) =>
      _write((ids) => <String>{...ids}..remove(placeId));
}
