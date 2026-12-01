/// The device a change was made on, as the sync-health screen may name it.
///
/// A row on the sync-health screen is about one author's changes, and the
/// author is a Device. **This type carries a name or nothing to show — never
/// an id to put on screen.** Making that a type rather than a convention is
/// what stops a caller putting a raw id on screen by accident: the only thing
/// a renderer can reach for is a name, and the only thing it can fall back to
/// is the neutral phrase.
///
/// A name is the user's own text and may carry an id, so a named peer also
/// carries **the id the name has to be scrubbed of**. It is carried so the
/// copy can take it out, never so it can be shown.
///
/// Three cases reach the copy: a named peer, an unnamed peer, and `null` —
/// "say nothing about a device", which is what a row with no author, a row
/// authored by this device, and a lookup that has not answered yet each get.
library;

import 'device_names.dart';
import 'hlc.dart';
import 'sync_health_detail.dart';

/// The device behind a change, as the screen may name it.
sealed class ConditionDevice {
  const ConditionDevice();
}

/// A peer Device whose name resolves.
///
/// The name is the one the user gave the device, so it is their word and not
/// the app's. **The peer's id comes with it**, because no text on this surface
/// may carry an id and a name is the user's own text: it may carry one, and
/// the copy needs to know which id to look for.
final class NamedPeerDevice extends ConditionDevice {
  const NamedPeerDevice(this.name, this.memberIdHex);

  /// The name the user gave the device.
  final String name;

  /// The peer's id, in the 32-hex spelling a clock carries.
  ///
  /// This is the id the name was stored under, and the one the copy hides from
  /// the name wherever it sits.
  final String memberIdHex;
}

/// A peer Device with no name to show.
///
/// The one case the copy phrases for itself, and it phrases it in one way.
final class UnnamedPeerDevice extends ConditionDevice {
  const UnnamedPeerDevice();
}

/// The device behind each condition, keyed by the row's stored author id.
///
/// **A row's author id is the key, not the device.** The screen holds the map
/// and looks a row's author up in it, so two rows about one device resolve
/// once and agree.
///
/// **This device's own ids are left out.** [DeviceNames.nameOf] names this
/// device as well as its peers, and a row about changes this device made is
/// about this device — "made on Pixel 8", shown on the Pixel 8, would be a
/// sentence about the device in the user's hand.
///
/// **A peer with no name is an [UnnamedPeerDevice], not an absence.** The
/// screen says "another device" for it, which is a true thing to say; leaving
/// the row's author out of the map would say nothing at all, and the two are
/// not the same claim.
///
/// An id the names do not resolve — because the peer is not a verified Device,
/// or because it has never been named — is an unnamed peer, and **never the
/// id**: the resolver cannot return one.
Future<Map<String, ConditionDevice>> conditionDevicesFor({
  required DeviceNames deviceNames,
  required String userId,
  required Iterable<SyncHealthCondition> conditions,
}) async {
  final ownIds = <String>{
    for (final id in await deviceNames.ownNodeIds()) memberIdToHex(id),
  };
  final authorIds = <String>{
    for (final condition in conditions)
      if (condition.memberId != null) condition.memberId!,
  };
  final devices = <String, ConditionDevice>{};
  for (final authorId in authorIds) {
    if (ownIds.contains(memberIdToHex(authorId))) continue;
    final name = await deviceNames.nameOf(userId, authorId);
    devices[authorId] = name == null
        ? const UnnamedPeerDevice()
        : NamedPeerDevice(name, memberIdToHex(authorId));
  }
  return devices;
}
