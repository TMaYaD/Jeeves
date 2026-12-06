/// The recording stand-in for the OS's geofences (issue #1092).
///
/// It holds what the OS would be watching and records every call, so a
/// journey can see which Places Jeeves asked the OS to watch, and with which
/// area.
library;

import 'dart:async';

import 'package:jeeves/services/arrival_snapshot.dart';
import 'package:jeeves/services/geofence_registrar.dart';

/// The OS's geofences, stood in for.
class FakeGeofenceRegistrar implements GeofenceRegistrar {
  /// The Places the "OS" is watching, by Place id.
  final Map<String, ArrivalPlace> watched = {};

  /// Every `register` call, in order.
  final registrations = <ArrivalPlace>[];

  /// Every `remove` call, in order, by Place id.
  final removals = <String>[];

  /// Every call the fake received, in order: `list`, `register`, `remove`.
  ///
  /// A call is written down when it reaches the OS, before any gate below
  /// holds it up, so a journey can wait for a call that is still on its way.
  final calls = <String>[];

  /// A gate `registeredIds()` waits on, when the test says when the OS
  /// answers.
  ///
  /// Null means the list answers at once. A gate lets a journey close the app
  /// while the OS is still saying what it watches, which is where a write can
  /// go on to ask the OS for more than the app that is gone meant to.
  Completer<void>? listGate;

  /// A gate `remove` waits on, when the test says when the OS answers.
  ///
  /// Null means the geofence is dropped at once. A gate lets a journey close
  /// the app while a removal is still on its way, which is where a write can
  /// carry on to say something the app that is gone never meant.
  Completer<void>? removeGate;

  /// When set, `registeredIds()` throws it once the OS answers: a phone that
  /// cannot say what it watches.
  Object? listError;

  /// A gate `register` waits on, when the test says when the OS answers.
  ///
  /// Null means the geofence is made at once. A gate lets a journey close the
  /// app while a geofence is still being made, which is where what the OS
  /// holds and what Jeeves wrote down can part ways.
  Completer<void>? registerGate;

  /// When set, `register` throws it: a phone that refuses the geofence.
  Object? registerError;

  /// How many more times `register` refuses before it takes the geofence.
  ///
  /// A phone that refuses once and agrees on the next ask.
  int registerRefusals = 0;

  @override
  Future<Set<String>> registeredIds() async {
    calls.add('list');
    final gate = listGate;
    if (gate != null) await gate.future;
    final error = listError;
    if (error != null) throw error;
    return watched.keys.toSet();
  }

  @override
  Future<void> register(ArrivalPlace place) async {
    calls.add('register');
    final gate = registerGate;
    if (gate != null) await gate.future;
    if (registerRefusals > 0) {
      registerRefusals -= 1;
      throw StateError('the phone refused the geofence');
    }
    final error = registerError;
    if (error != null) throw error;
    registrations.add(place);
    watched[place.id] = place;
  }

  @override
  Future<void> remove(String id) async {
    calls.add('remove');
    final gate = removeGate;
    if (gate != null) await gate.future;
    removals.add(id);
    watched.remove(id);
  }
}
