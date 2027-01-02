/// The unit the sync host and its plugins exchange: one field-grain change.
///
/// Transport-neutral on purpose — nothing here names an op, an envelope, a
/// Workspace or a medium. A plugin turns its own wire format into these and back.
library;

import '../hlc.dart';

/// A clock in merge state that no op ever carried, and the entity it belongs
/// to.
///
/// The op-log bridge hands these back to the sync host when it will never
/// author them, so the host can re-stamp them under the device node id.
///
/// [clock] names the author: the stamp the change was made with, or the
/// highest clock the change carries. [tombstoneClock] is the clock a removal
/// was re-asserted at, which is not the author's clock — such a removal is
/// about the link that clock names. Null for a change that removes nothing.
typedef UnauthoredClock = ({
  String collection,
  String entityId,
  Hlc clock,
  Hlc? tombstoneClock,
});

/// A field's value together with the clock that orders it.
class ClockedValue {
  const ClockedValue(this.value, this.hlc);

  factory ClockedValue.fromJson(Map<String, Object?> json) =>
      ClockedValue(json['value'], Hlc.fromJson(json['hlc']));

  final Object? value;
  final Hlc hlc;

  Map<String, Object?> toJson() => {'value': value, 'hlc': hlc.toJson()};

  @override
  bool operator ==(Object other) =>
      other is ClockedValue && other.value == value && other.hlc == hlc;

  @override
  int get hashCode => Object.hash(value, hlc);
}

/// One field-grain change to one entity: a coalesced write with clocks, and/or a
/// deletion. A deletion is a clocked value ([tombstone]), never absence.
class Change {
  const Change({
    required this.collection,
    required this.entityId,
    this.fields = const {},
    this.tombstone,
    this.stampedAt,
  });

  factory Change.fromJson(Map<String, Object?> json) {
    final rawFields = (json['fields'] as Map<String, Object?>?) ?? const {};
    final rawTombstone = json['tombstone'];
    final rawStampedAt = json['stamped_at'];
    return Change(
      collection: json['collection']! as String,
      entityId: json['entity_id']! as String,
      fields: {
        for (final entry in rawFields.entries)
          entry.key:
              ClockedValue.fromJson((entry.value! as Map).cast<String, Object?>()),
      },
      tombstone: rawTombstone == null ? null : Hlc.fromJson(rawTombstone),
      stampedAt: rawStampedAt == null ? null : Hlc.fromJson(rawStampedAt),
    );
  }

  final String collection;
  final String entityId;

  /// field → (value, clock).
  final Map<String, ClockedValue> fields;

  /// The clock the entity was deleted at, or null.
  final Hlc? tombstone;

  /// The clock this Device stamped the change with, when the change carries an
  /// older clock.
  ///
  /// A removal re-asserted at the clock of the link it removes, or a link's
  /// fields carried over to another link at the clock they were asserted at, is
  /// two things at once: that older clock (what the change says) and the stamp
  /// of the Device that made the change (when it happened). Only the second
  /// names the author, so it is kept apart from the tombstone and the fields.
  ///
  /// Null for every other change: one that carries its own clocks needs no
  /// separate stamp, and one written by a build that predates this key reads
  /// as null too.
  final Hlc? stampedAt;

  Map<String, Object?> toJson() => {
        'collection': collection,
        'entity_id': entityId,
        'fields': {
          for (final entry in fields.entries) entry.key: entry.value.toJson(),
        },
        'tombstone': tombstone?.toJson(),
        'stamped_at': stampedAt?.toJson(),
      };

  /// The highest clock this change carries, or null for an empty change.
  Hlc? get highestClock {
    Hlc? highest = tombstone;
    for (final field in fields.values) {
      if (highest == null || field.hlc > highest) highest = field.hlc;
    }
    return highest;
  }

  /// The clock that names this change's author.
  ///
  /// The stamp, when the change carries one: the older clock beside it names
  /// the Device that made the *link*, not the one making this change. Otherwise the highest clock the change carries, which is the
  /// clock every change of its kind is identified by.
  Hlc? get authorClock => stampedAt ?? highestClock;

  @override
  String toString() => tombstone != null
      ? 'Change($collection/$entityId, tombstone, $fields)'
      : 'Change($collection/$entityId, $fields)';
}

/// A [Change] with its place in the host's durable change sequence.
class SequencedChange {
  const SequencedChange(this.sequence, this.change);

  final int sequence;
  final Change change;
}

/// What a plugin reports about itself. The two transport-neutral fields the
/// existing sync-health surface already has; a plugin that needs more extends it.
class PluginHealth {
  const PluginHealth({this.pendingChangeCount = 0, this.lastSyncedAt});

  final int pendingChangeCount;
  final DateTime? lastSyncedAt;
}
