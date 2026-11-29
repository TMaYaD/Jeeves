/// The port through which Jeeves reads where the user is (issue #55).
///
/// The location lives in memory only: it is never written to the store, to
/// shared preferences or to a file. Everything that reads it goes through this
/// port, so a journey can stand a recording fake in for the platform — the
/// real implementation asks the OS, the fake answers what the test says and
/// remembers every call.
///
/// **A read never asks for permission.** Only [requestWhileUsing] and
/// [LocationSource.requestAllTheTime] ask, and only an explicit tap by the
/// user may call them.
library;

/// A point on the globe, in degrees.
typedef GeoPoint = ({double latitudeDegrees, double longitudeDegrees});

/// What the OS says about location permission.
///
/// **The OS reports its standing, not its history.** Android's location
/// plugin answers "denied" for a phone that was never asked as well as for
/// one that refused once, and it never answers "denied for good" at all —
/// only the result of a request can say that. So nothing may read
/// [notAsked] as "Jeeves has not asked yet", and nothing may read
/// [permission] as "the OS will not ask again".
enum LocationPermission {
  /// The OS has not been asked yet, and says so.
  ///
  /// Android's location plugin never says this; [denied] covers it there.
  notAsked,

  /// Not granted. The OS may still show its prompt.
  ///
  /// This covers a phone that was never asked and a phone that refused once:
  /// the plugin cannot tell the two apart.
  denied,

  /// Refused for good: the OS will not show its prompt again.
  ///
  /// Only the result of a request can say this.
  deniedForever,

  /// Allowed while the app is on screen.
  whileInUse,

  /// Allowed always.
  always,

  /// Allowed always, but only to the approximate location.
  ///
  /// The phone gives the background permission and withholds the precision:
  /// Android's geofences need the precise location, so this is short of
  /// [always] for an arrival, though the location may still be read.
  alwaysApproximate;

  /// Whether the OS has granted the location.
  bool get isGranted =>
      this == whileInUse || this == always || this == alwaysApproximate;

  /// Whether the OS has granted the location for good, and to the precision
  /// an arrival needs.
  bool get isAlwaysAndPrecise => this == always;
}

/// Where Jeeves reads the user's location from.
abstract class LocationSource {
  /// Whether this platform has a location prompt at all. False on the web,
  /// where Jeeves never reads a location.
  bool get supportsPermissionPrompt;

  /// What the OS currently says. Never asks.
  ///
  /// This is the OS's standing, not its history: it says whether the location
  /// is allowed, and — on a platform that can say it — whether asking again
  /// might still work. It does not say whether Jeeves has asked before; that
  /// record is Jeeves's own.
  Future<LocationPermission> permission();

  /// Asks the OS for "while using" permission and answers what it granted.
  /// Only an explicit tap by the user may call this.
  ///
  /// The result is the only place a refusal "for good" can be seen: a
  /// standing check never says it.
  ///
  /// **A phone that has already allowed the location is not asked again.**
  /// The plugin asks for background as well as foreground once the manifest
  /// declares background location, so a call here on a phone that already
  /// allows the location would put up the "all the time" prompt — and only
  /// the arrival switch may do that.
  Future<LocationPermission> requestWhileUsing();

  /// Asks the OS for "location all the time" and answers what it granted.
  ///
  /// **Only the arrival switch may call this.** It is the one moment Jeeves
  /// asks for the location beyond the screen it is on, so it is behind an
  /// explanation the user has to accept first.
  ///
  /// A phone that allows the location only while the app is open must be
  /// asked again for this: that second ask is the "all the time" one.
  Future<LocationPermission> requestAllTheTime();

  /// The OS's last known position, however old. Null when there is none.
  /// Never asks for permission.
  Future<GeoPoint?> lastKnown();

  /// A fresh position, or null when it does not arrive within [timeout].
  /// Never asks for permission.
  Future<GeoPoint?> freshFix({required Duration timeout});

  /// Positions while Jeeves is on screen. The stream is ended when the app is
  /// paused.
  Stream<GeoPoint> whileOpen();
}

/// The port through which Jeeves turns a typed address into a point.
///
/// The platform geocoder sends the address the user typed to Google, which is
/// why the address is a personal-data touch (issue #55).
abstract class AddressGeocoder {
  /// Whether this platform can look an address up at all. False on the web,
  /// where there is no geocoder.
  bool get supportsAddressLookup;

  /// The point for [address], or null when the geocoder does not know it or
  /// does not answer.
  Future<GeoPoint?> pointForAddress(String address);
}
