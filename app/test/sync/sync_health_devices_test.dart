/// The device behind a sync condition, resolved on a real store.
///
/// The screen shows a device's name, and this is the half that decides which
/// name. The rules it has to hold are the ones that keep an id off the
/// screen: **a peer is named only when it is verified, this device is never
/// named as a peer, and an id is never the answer.**
@TestOn('!browser')
library;

import 'dart:convert';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/sync/chain_verifier.dart';
import 'package:jeeves/sync/device_names.dart';
import 'package:jeeves/sync/hlc.dart';
import 'package:jeeves/sync/host/hosted_capture.dart';
import 'package:jeeves/sync/sync_health_detail.dart';
import 'package:jeeves/sync/sync_health_devices.dart';

import '../test_helpers.dart';

const String _userId = 'user-1';

/// A peer's id, in the 32-hex form a clock carries.
const String _peerHex = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';

/// The same peer, in the dashed UUID form a header carries.
const String _peerDashed = 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb';

/// The member id an enrolled device is given.
const String _memberHex = 'a1b2c3d4e5f60718293a4b5c6d7e8f90';

GtdDatabase _openDb() => GtdDatabase(NativeDatabase.memory());

/// Simulates enrolment: the device is given a member id, and its writes are
/// clocked with that id instead of the device node id.
Future<void> _enrol(GtdDatabase db, String memberHex) => db.customStatement(
      'UPDATE device_clock_identity SET enrolled_member_id_hex = ? WHERE id = 1',
      [memberHex],
    );

/// A row about one author's changes.
SyncHealthCondition _condition({String? memberId}) => SyncHealthCondition(
      workspaceId: 'w1',
      source: SyncConditionSource.standingCondition,
      code: IntegrityAlarmKind.authorChainGap.code,
      firstSeenAt: DateTime.utc(2026, 7, 1),
      lastSeenAt: DateTime.utc(2026, 7, 1),
      occurrenceCount: 1,
      reAdmitted: false,
      rowId: 1,
      memberId: memberId,
    );

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;

  setUp(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    db = _openDb();
  });
  tearDown(() => db.close());

  /// A resolver whose peer check answers for [verified] only.
  DeviceNames names({Set<String> verified = const {_peerHex, _peerDashed}}) =>
      DeviceNames(
        db: db,
        readPlatformName: () async => 'Pixel 8',
        isVerifiedDevice: (nodeIdHex) async => verified.contains(nodeIdHex),
      );

  /// Stores a name for [hex], exactly as another device would have written it.
  Future<void> storeName(String hex, String name) => db.userPreferencesDao.set(
        _userId,
        deviceNameKey(hex),
        jsonEncode(name),
      );

  group('a peer device', () {
    test('is named when it is verified and has a name', () async {
      await storeName(_peerHex, 'Kitchen Tablet');

      final devices = await conditionDevicesFor(
        deviceNames: names(),
        userId: _userId,
        conditions: [_condition(memberId: _peerDashed)],
      );

      expect(devices[_peerDashed], isA<NamedPeerDevice>());
      expect((devices[_peerDashed]! as NamedPeerDevice).name, 'Kitchen Tablet');
      // The peer's id comes with the name: the copy needs it to keep the id
      // off the screen even where the name joins it to other text.
      expect(
        (devices[_peerDashed]! as NamedPeerDevice).memberIdHex,
        _peerHex,
      );
    });

    test('is unnamed when it has no name', () async {
      final devices = await conditionDevicesFor(
        deviceNames: names(),
        userId: _userId,
        conditions: [_condition(memberId: _peerDashed)],
      );

      expect(devices[_peerDashed], isA<UnnamedPeerDevice>());
    });

    test('is unnamed when it is not verified, name or no name', () async {
      // A name stored for an id this device has not verified is a name written
      // by something it has no reason to trust, and showing it would put an
      // unverified claim on the screen.
      await storeName(_peerHex, 'Kitchen Tablet');

      final devices = await conditionDevicesFor(
        deviceNames: names(verified: const {}),
        userId: _userId,
        conditions: [_condition(memberId: _peerDashed)],
      );

      expect(devices[_peerDashed], isA<UnnamedPeerDevice>());
      expect(
        devices[_peerDashed],
        isNot(isA<NamedPeerDevice>()),
        reason: 'an unverified peer is never named',
      );
    });

    test('is unnamed when the stored name is its own id', () async {
      // A user may type an id into the rename dialog. The resolver refuses it,
      // so the row says "another device" rather than showing the id.
      await storeName(_peerHex, _peerDashed);

      final devices = await conditionDevicesFor(
        deviceNames: names(),
        userId: _userId,
        conditions: [_condition(memberId: _peerDashed)],
      );

      expect(devices[_peerDashed], isA<UnnamedPeerDevice>());
    });

    test('resolves the same way in either spelling of its id', () async {
      await storeName(_peerHex, 'Kitchen Tablet');

      final devices = await conditionDevicesFor(
        deviceNames: names(),
        userId: _userId,
        conditions: [
          _condition(memberId: _peerDashed),
          _condition(memberId: _peerHex),
        ],
      );

      expect((devices[_peerDashed]! as NamedPeerDevice).name, 'Kitchen Tablet');
      expect((devices[_peerHex]! as NamedPeerDevice).name, 'Kitchen Tablet');
    });
  });

  group('this device', () {
    test('is never named as a peer', () async {
      // "made on Pixel 8", shown on the Pixel 8, would be a sentence about the
      // device in the user's hand.
      final nodeId = (await readClockIdentity(db)).deviceNodeId;
      await storeName(nodeId, 'My Phone');
      await _enrol(db, _memberHex);
      await storeName(_memberHex, 'My Phone');

      final devices = await conditionDevicesFor(
        deviceNames: names(),
        userId: _userId,
        conditions: [
          _condition(memberId: nodeId),
          _condition(memberId: _memberHex),
        ],
      );

      expect(devices, isEmpty);
    });
  });

  group('the rows themselves', () {
    test('a row with no author has no device', () async {
      final devices = await conditionDevicesFor(
        deviceNames: names(),
        userId: _userId,
        conditions: [_condition()],
      );

      expect(devices, isEmpty);
    });

    test('two rows about one author resolve once', () async {
      await storeName(_peerHex, 'Kitchen Tablet');

      final devices = await conditionDevicesFor(
        deviceNames: names(),
        userId: _userId,
        conditions: [
          _condition(memberId: _peerDashed),
          _condition(memberId: _peerDashed),
        ],
      );

      expect(devices, hasLength(1));
      expect(devices[_peerDashed], isA<NamedPeerDevice>());
    });

    test('no device is ever an id', () async {
      await storeName(_peerHex, 'Kitchen Tablet');

      final devices = await conditionDevicesFor(
        deviceNames: names(),
        userId: _userId,
        conditions: [_condition(memberId: _peerDashed)],
      );

      for (final device in devices.values) {
        if (device is NamedPeerDevice) {
          expect(device.name, isNot(contains(_peerHex)));
          expect(device.name, isNot(contains(_peerDashed)));
        }
      }
    });
  });

  test('an id that is not one is not resolved at all', () async {
    final devices = await conditionDevicesFor(
      deviceNames: names(),
      userId: _userId,
      conditions: [_condition(memberId: 'not-an-id')],
    );

    expect(devices['not-an-id'], isA<UnnamedPeerDevice>(),
        reason: 'a malformed id names nothing, so the row says "another '
            'device" rather than showing the id');
  });

  test('the hex of a dashed id is the same id', () {
    expect(memberIdToHex(_peerDashed), _peerHex);
  });
}
