import '../sync/ids.dart';
import 'share_inbox.dart' show captureTitleMaxLength;

/// A Capture another Android app pushed in through `PushedCaptureProvider`,
/// queued by the native side as `filesDir/share_inbox/push-<package>-<id>.json`.
///
/// The format is version 2 and is pinned by the fixtures in
/// `test/fixtures/share_inbox/pushed_*.json`; the Kotlin writer
/// (`PushedCaptureRequest.toJson`) is held to the same file. Every key is
/// always present in a file this build writes: `itemId`, `notes`, `link`,
/// `appName` and `senderLabel` may be null, the rest may not. `senderLabel` is
/// the one key a file written by an older build may leave out, and it then
/// reads as null.
///
/// A file of a version this build does not know is left in the queue by
/// [drainShareInbox], so an older build never destroys a push a newer one
/// understands.
class PushedCapture {
  const PushedCapture({
    required this.pushId,
    required this.receivedAtUtc,
    required this.senderPackage,
    required this.text,
    this.itemId,
    this.notes,
    this.link,
    this.appName,
    this.senderLabel,
  });

  /// Identifies this one send. With no [itemId] it is also the Capture id, so
  /// a drain repeated after a crash creates nothing new.
  final String pushId;

  /// When Jeeves received the push — the Capture's `created_at`.
  final DateTime receivedAtUtc;

  /// The package Android verified as the caller. Not the sender's word.
  final String senderPackage;

  final String text;
  final String? notes;
  final String? link;
  final String? appName;

  /// What Android called [senderPackage] at the moment the push arrived. Null
  /// when Android gave no label, and in a file written before this key existed.
  final String? senderLabel;

  /// The id the sending app gave the item, when it gave one.
  final String? itemId;

  /// The Capture this push makes.
  ///
  /// With an [itemId], the id is derived from the sending package and that id,
  /// so a phone and a tablet that both run the sending app make one Capture
  /// rather than two. Without one, every send is its own Capture.
  String get captureId => itemId == null
      ? pushId
      : pushedCaptureIdFor(senderPackage, itemId!);

  /// Throws [FormatException] for anything that is not a version-2 push.
  factory PushedCapture.fromJson(Object? json) {
    if (json is! Map<String, Object?>) {
      throw const FormatException('pending push is not a JSON object');
    }
    if (json['version'] != 2) {
      throw FormatException('unknown pending push version ${json['version']}');
    }
    String requiredText(String key) {
      final value = json[key];
      if (value is! String || value.isEmpty) {
        throw FormatException('pending push lacks $key');
      }
      return value;
    }

    String? optionalText(String key) {
      if (!json.containsKey(key)) {
        throw FormatException('pending push lacks $key');
      }
      final value = json[key];
      if (value == null) return null;
      if (value is! String) {
        throw FormatException('pending push $key is not a string');
      }
      return value;
    }

    // The one key an older build does not write: absent reads as no label.
    String? textOrAbsent(String key) {
      final value = json[key];
      if (value == null) return null;
      if (value is! String) {
        throw FormatException('pending push $key is not a string');
      }
      return value;
    }

    return PushedCapture(
      pushId: requiredText('pushId'),
      // A malformed instant is a FormatException from `DateTime.parse` itself.
      receivedAtUtc: DateTime.parse(requiredText('receivedAt')).toUtc(),
      senderPackage: requiredText('senderPackage'),
      text: requiredText('text'),
      itemId: optionalText('itemId'),
      notes: optionalText('notes'),
      link: optionalText('link'),
      appName: optionalText('appName'),
      senderLabel: textOrAbsent('senderLabel'),
    );
  }
}

/// Maps a push onto the raw Capture's `(title, notes)`.
///
/// `text` is the title. Over [captureTitleMaxLength] characters the title is
/// the first 500 and the whole text goes at the top of the notes, followed by
/// a blank line and the sender's own notes. The share sheet's URL-in-text
/// rules deliberately do not apply: the sending app has already said what the
/// text is, and it has a `link` field of its own.
({String title, String? notes}) captureFieldsForPush(PushedCapture push) {
  final text = push.text;
  if (text.length <= captureTitleMaxLength) {
    return (title: text, notes: push.notes);
  }
  return (
    title: text.substring(0, _titleCutLength(text)),
    notes: push.notes == null ? text : '$text\n\n${push.notes}',
  );
}

/// Where the title may be cut without splitting a surrogate pair.
///
/// `String.length` counts UTF-16 code units, so a cut at 500 can land between
/// the two halves of an emoji and leave a lone surrogate in the title, which
/// is not a character. When the last unit kept would be a high surrogate the
/// cut moves back one unit; the whole text is in the notes either way.
int _titleCutLength(String text) {
  final lastUnitKept = text.codeUnitAt(captureTitleMaxLength - 1);
  final isHighSurrogate = lastUnitKept >= 0xD800 && lastUnitKept <= 0xDBFF;
  return isHighSurrogate ? captureTitleMaxLength - 1 : captureTitleMaxLength;
}
