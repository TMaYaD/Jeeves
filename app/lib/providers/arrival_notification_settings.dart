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

import 'package:flutter/foundation.dart';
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

  /// The ids the phone would not let go of.
  ///
  /// A Place that is gone and whose id the phone refuses to forget is left
  /// out of the next write, so the record does not keep a Place that no
  /// longer exists.
  final Set<String> _pendingForgets = <String>{};

  /// The write in line.
  ///
  /// Each write starts after the one before it ends, so the writes do not
  /// interleave: a write the phone refuses leaves the record as the phone
  /// last accepted it, and the next write builds on that record.
  Future<void> _queue = Future<void>.value();

  /// Turns the arrival switch on for [placeId].
  Future<void> turnOn(String placeId) =>
      _write((ids) => <String>{...ids, placeId});

  /// Turns the arrival switch off for [placeId]. The Place stays; only the
  /// switch goes.
  Future<void> turnOff(String placeId) => _remove(placeId);

  /// Forgets [placeId] for good: the Place is gone, so its id must not come
  /// back with the next write.
  ///
  /// A phone that refuses the write keeps the id for now. The refusal is
  /// remembered, and the next write that succeeds leaves the id out, so the
  /// record stops naming a Place that is gone.
  Future<void> forget(String placeId) async {
    try {
      await _remove(placeId);
      _pendingForgets.remove(placeId);
    } on ArrivalPreferenceWriteFailed {
      _pendingForgets.add(placeId);
      rethrow;
    }
  }

  /// Writes the record, keeping the stored ids and the ones Jeeves is
  /// changing in step.
  ///
  /// The record is published once the phone has kept it, so that what Jeeves
  /// watches is always what the phone holds. When the phone refuses the
  /// write, the record is left as it was and the failure is raised: a switch
  /// that shows what the phone does not hold would be a switch that lies,
  /// and the change would come back on the next start.
  Future<void> _write(Set<String> Function(Set<String> ids) change) {
    final write = _queue.then((_) => _persist(change));
    // The queue moves on even when this write failed, so the next write
    // starts from the record the phone last accepted. The failure still
    // reaches the one that asked for this write.
    _queue = write.catchError((Object error, StackTrace stack) {
      // The failure belongs to the caller of this write.
    });
    return write;
  }

  /// The write itself, once its turn has come.
  Future<void> _persist(Set<String> Function(Set<String> ids) change) async {
    // Read the state after the load, not before: a change that started
    // earlier may have resumed first, and this one must build on its result.
    await future;
    final previous = state.value ?? const <String>{};
    final next = change(previous);
    // The ids the phone would not let go of last time are left out, so a
    // write that succeeds also finishes the cleanup that failed.
    final ids = next.where((id) => !_pendingForgets.contains(id)).toSet();
    final prefs = await SharedPreferences.getInstance();
    if (!await _keptByPhone(prefs, ids)) {
      // The record is not published. The switch keeps showing what the phone
      // holds, and so does everything that watches the record: a switch-off
      // the phone refused must not take the Place out of the arrival
      // snapshot, or the visit at it would be lost and the user could be
      // told about the same visit twice.
      throw const ArrivalPreferenceWriteFailed();
    }
    // The phone has kept the record: it is published, and the cleanup that
    // failed is finished.
    state = AsyncData(Set<String>.unmodifiable(ids));
    _pendingForgets.clear();
  }

  /// Puts the record to the phone, and says whether the phone kept it.
  ///
  /// A phone whose storage has failed does not always say no: the write can
  /// come back as an error instead of a refusal. Both mean the same thing
  /// here — the record was not kept.
  Future<bool> _keptByPhone(SharedPreferences prefs, Set<String> ids) async {
    try {
      return await prefs.setStringList(
        arrivalNotificationPlaceIdsKey,
        ids.toList(growable: false),
      );
    } catch (error) {
      debugPrint('The phone would not keep the arrival switch record: $error');
      return false;
    }
  }

  /// Takes [placeId] out of the record.
  Future<void> _remove(String placeId) =>
      _write((ids) => <String>{...ids}..remove(placeId));
}
