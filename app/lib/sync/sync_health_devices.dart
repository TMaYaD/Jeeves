/// The device a change was made on, as the sync-health screen may name it.
///
/// A row on the sync-health screen is about one author's changes, and the
/// author is a Device. **This type carries a name or nothing — never an id.**
/// Making that a type rather than a convention is what stops a caller putting
/// a raw id on screen by accident: the only thing a renderer can reach for is
/// a name, and the only thing it can fall back to is the neutral phrase.
///
/// Three cases reach the copy: a named peer, an unnamed peer, and `null` —
/// "say nothing about a device", which is what a row with no author, a row
/// authored by this device, and a lookup that has not answered yet each get.
library;

/// The device behind a change, as the screen may name it.
sealed class ConditionDevice {
  const ConditionDevice();
}

/// A peer Device whose name resolves.
///
/// The name is the one the user gave the device, so it is their word and not
/// the app's.
final class NamedPeerDevice extends ConditionDevice {
  const NamedPeerDevice(this.name);

  /// The name the user gave the device.
  final String name;
}

/// A peer Device with no name to show.
///
/// The one case the copy phrases for itself, and it phrases it in one way.
final class UnnamedPeerDevice extends ConditionDevice {
  const UnnamedPeerDevice();
}
