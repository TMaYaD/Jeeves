/// Tells the OS which Places to watch (issue #1092).
///
/// The OS holds the geofences, not Jeeves, so the app can only ask what is
/// registered, register one and remove one. Everything else in the arrival
/// path goes through this small port, so a journey can see what the OS would
/// be watching without a phone.
library;

import 'package:flutter/foundation.dart' show debugPrint;

import 'arrival_snapshot.dart';
import 'location_source.dart';

// The platform's registrar and whether arrivals exist there, by conditional
// export: the web build never reaches the native geofence plugin.
export 'geofence_registrar_stub.dart'
    if (dart.library.io) 'geofence_registrar_io.dart'
    show arrivalNotificationsSupported, createGeofenceRegistrar;

/// The OS's list of Places to watch.
abstract class GeofenceRegistrar {
  /// The ids of the Places the OS is watching now.
  Future<Set<String>> registeredIds();

  /// Asks the OS to watch [place]: to tell Jeeves when the user comes into
  /// its area and when they leave it.
  Future<void> register(ArrivalPlace place);

  /// Asks the OS to stop watching the Place with [id].
  Future<void> remove(String id);
}

/// The prefix of a Place's geofence id, so Jeeves never mistakes another
/// geofence for one of its Places.
const String arrivalGeofenceIdPrefix = 'place:';

/// What the area of a Place is, in one string: when it changes, the OS's
/// geofence is the wrong shape and must be made again.
String arrivalAreaSignature(ArrivalPlace place) =>
    '${place.latitudeMicrodegrees},${place.longitudeMicrodegrees},'
    '${place.radiusMeters}';

/// How many times Jeeves asks the OS for a geofence before it leaves the
/// Place alone.
const int arrivalGeofenceRegistrationAttempts = 3;

/// How long Jeeves waits before asking again.
const Duration arrivalGeofenceRegistrationRetryDelay =
    Duration(milliseconds: 250);

/// Makes the OS watch exactly the Places of [snapshot].
///
/// [areas] is what Jeeves registered last, by Place id: the OS reports ids
/// only, so a Place whose area was edited is told apart by its signature.
/// Returns the areas now registered.
///
/// [renew] makes every wanted Place again, even one whose area has not
/// changed. The OS can drop a geofence of its own accord — Android says so
/// with `GEOFENCE_NOT_AVAILABLE`, and the plugin logs it and stops, without
/// telling the app — so a Place whose registration was lost is only noticed
/// when it is made again.
///
/// Without "all the time" the OS refuses to register anything, so nothing is
/// added then; a Place that is no longer wanted is still removed. A refusal
/// is tried again a few times in the same run — a Place that is left
/// unwatched sends no arrival until the user does something else in the app
/// — and a Place that is still refused is logged and tried again on the next
/// run. It must not stop the others.
///
/// [isCancelled] says whether the app that asked for this has gone. Nothing
/// new is then asked of the OS and nothing is said, and what the OS was
/// already asked for is still reported back: the caller writes down what the
/// OS holds, and a request that was on its way when the app closed is a
/// request the OS answered. While the app is there nothing changes.
Future<Map<String, String>> reconcileGeofences({
  required GeofenceRegistrar registrar,
  required ArrivalSnapshot snapshot,
  required Map<String, String> areas,
  required LocationPermission permission,
  bool renew = false,
  bool Function()? isCancelled,
}) async {
  bool cancelled() => isCancelled?.call() ?? false;
  final kept = <String, String>{};
  final Set<String> registered;
  try {
    registered = await registrar.registeredIds();
  } on Object catch (error) {
    if (!cancelled()) {
      debugPrint('Arrival geofences could not be listed: $error');
    }
    return areas;
  }
  // Nothing has been asked of the OS yet, so what was registered before is
  // still what is registered.
  if (cancelled()) return areas;

  final wanted = {for (final place in snapshot.places) place.id: place};

  for (final id in registered.where((id) => !wanted.containsKey(id))) {
    if (cancelled()) return kept;
    try {
      await registrar.remove(id);
    } on Object catch (error) {
      if (cancelled()) return kept;
      debugPrint('Arrival geofence $id could not be removed: $error');
      kept[id] = areas[id] ?? '';
    }
  }

  if (!permission.isAlwaysAndPrecise) {
    if (wanted.isNotEmpty && !cancelled()) {
      debugPrint('Arrival geofences skipped: location is not "all the time".');
    }
    // What stays registered is still what was registered before.
    return {
      for (final id in registered)
        if (wanted.containsKey(id) || kept.containsKey(id))
          id: areas[id] ?? '',
    };
  }

  for (final place in wanted.values) {
    if (cancelled()) return kept;
    final signature = arrivalAreaSignature(place);
    final isWatched = registered.contains(place.id);
    if (!renew && isWatched && areas[place.id] == signature) {
      kept[place.id] = signature;
      continue;
    }
    try {
      if (isWatched) {
        // The old geofence goes first, so the new one is certain. A geofence
        // the OS has already forgotten cannot be removed, and that is no
        // reason not to make it again.
        try {
          await registrar.remove(place.id);
        } on Object catch (error) {
          if (cancelled()) return kept;
          debugPrint(
              'Arrival geofence ${place.id} could not be removed: $error');
        }
      }
      if (!await _register(registrar, place, isCancelled: isCancelled)) {
        return kept;
      }
      kept[place.id] = signature;
    } on Object catch (error) {
      if (cancelled()) return kept;
      // Includes the plugin's missing-permission error: the user may have
      // withdrawn "all the time" since the check above.
      debugPrint('Arrival geofence ${place.id} could not be registered: $error');
    }
  }
  return kept;
}

/// Asks the OS to watch [place], and asks again when it refuses.
///
/// The OS can refuse for a moment — the platform channel is busy, the
/// geofencing service is still starting — and a Place left unwatched sends
/// no arrival until the user does something else in the app. So a refusal is
/// tried again a few times before the Place is left alone.
///
/// Returns whether the OS now watches [place]. It does not once the app that
/// asked has gone: no further ask is made then, and nothing is said. An ask
/// that was already on its way is left to finish, and counts.
Future<bool> _register(
  GeofenceRegistrar registrar,
  ArrivalPlace place, {
  bool Function()? isCancelled,
}) async {
  bool cancelled() => isCancelled?.call() ?? false;
  for (var attempt = 1; attempt <= arrivalGeofenceRegistrationAttempts; attempt++) {
    if (cancelled()) return false;
    try {
      await registrar.register(place);
      return true;
    } on Object catch (error) {
      if (cancelled()) return false;
      if (attempt == arrivalGeofenceRegistrationAttempts) rethrow;
      debugPrint(
          'Arrival geofence ${place.id} was refused (try $attempt): $error');
      await Future<void>.delayed(arrivalGeofenceRegistrationRetryDelay);
    }
  }
  return false;
}
