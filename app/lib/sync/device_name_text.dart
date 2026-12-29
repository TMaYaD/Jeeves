/// How any device name is written: one line of plain text.
///
/// This file imports nothing, so that every part of the sync code can use the
/// rule.
library;

/// The longest a device name may be, in Unicode code points.
const int maxDeviceNameLength = 40;

/// The Unicode characters that only steer the direction of text: they are
/// removed.
final RegExp _textDirectionCharacters =
    RegExp(r'[\u061C\u200E\u200F\u202A-\u202E\u2066-\u206F]');

/// Control characters and whitespace, in runs: they become one space.
final RegExp _deviceNameWhitespace = RegExp(r'[\x00-\x1F\x7F-\x9F\s]+');

/// Normalises [raw] into a device name, or `null` when there is no name.
///
/// A stored value is untrusted input — it may have been written by another
/// device — so this runs on read as well as on write: text-direction characters
/// are removed, control characters and runs of whitespace collapse to one space,
/// the result is trimmed, and it is cut to [maxDeviceNameLength] code points.
///
/// The cut is by **code point**, not by UTF-16 code unit: cutting in the
/// middle of a surrogate pair would leave half a character in the name, which
/// no peer could render.
///
/// Anything that is not a string, and any string that is empty once
/// normalised, is `null`. "No name" is the whole answer, and every caller
/// phrases it in its own words.
String? normaliseDeviceName(Object? raw) {
  if (raw is! String) return null;
  final collapsed = raw
      .replaceAll(_textDirectionCharacters, '')
      .replaceAll(_deviceNameWhitespace, ' ')
      .trim();
  if (collapsed.isEmpty) return null;
  final runes = collapsed.runes;
  if (runes.length <= maxDeviceNameLength) return collapsed;
  return String.fromCharCodes(runes.take(maxDeviceNameLength));
}
