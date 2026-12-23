/// Where Jeeves reads the location from, and how it turns an address into a
/// point (issue #55).
///
/// Where [locationSupported] is false there is neither: no location is ever
/// read and there is no geocoder. Everywhere else the platform does both.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/geolocator_location_source.dart';
import '../services/location_source.dart';
import '../services/platform_features.dart';

/// The location port. A journey overrides this with a recording fake.
final locationSourceProvider = Provider<LocationSource>((ref) {
  if (!locationSupported) return const WebLocationSource();
  return GeolocatorLocationSource();
});

/// The geocoder port. A journey overrides this with a fake that answers a
/// canned address.
final addressGeocoderProvider = Provider<AddressGeocoder>((ref) {
  if (!locationSupported) return const WebAddressGeocoder();
  return const GeocodingAddressGeocoder();
});

/// What the OS says about the location permission, as it stands now.
///
/// The answer is the OS's standing, not its history — see
/// [LocationSource.permission]. It says whether the location is allowed; it
/// does not say whether the OS will prompt again, and it does not say whether
/// Jeeves has asked before.
final locationPermissionProvider = FutureProvider<LocationPermission>((ref) {
  return ref.watch(locationSourceProvider).permission();
});
