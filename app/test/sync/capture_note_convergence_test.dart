/// Convergence for adding a Capture to an existing Outcome's notes (#1191).
///
/// Two devices, the real DAOs and the real projector: device A adds a Capture
/// to an Outcome that already exists, and device B has to end up with the saved
/// notes, the provenance link and the stamped Capture.
///
/// The second half is the data-loss guard seen from the *other* device: once B
/// holds the link, routing the Capture to Someday on B must leave the
/// pre-existing Outcome alone. A link authored on one device and projected on
/// another is where a "was this Outcome created by this Capture?" test made of
/// timestamps would be most likely to break.
@TestOn('!browser')
library;

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/routing_kind.dart';
import 'package:jeeves/services/clarification_service.dart';
import 'package:jeeves/sync/ids.dart' show jeevesWorkspaceNamespace;
import 'package:uuid/uuid.dart';

import '../test_helpers.dart';
import 'harness/sim_workspace.dart';

const _userId = 'sim-user';

/// Entity ids are canonical lowercase UUIDs on the wire, so fixtures derive
/// theirs rather than spelling them.
String _id(String label) =>
    const Uuid().v5(jeevesWorkspaceNamespace, 'note/$label');

void main() {
  setUpAll(configureSqliteForTests);

  test('the appended notes, the link and the stamp converge on device B',
      () async {
    final workspace = await SimWorkspace.create();
    addTearDown(workspace.close);
    final a = workspace.a;
    final b = workspace.b;
    final clock = workspace.clock;

    // --- A captures a thought and already has the Outcome it belongs to ------
    clock.advance(1000);
    await a.domain.captureDao.insertCapture(CapturesCompanion(
      id: Value(_id('capture')),
      title: const Value('Try the cork underlay'),
      notes: const Value('6 mm sheet'),
      captureSource: const Value('manual'),
      userId: const Value(_userId),
      createdAt: Value(clock.asDateTime),
    ));
    await a.domain.todoDao.insertOutcome(
      id: _id('outcome'),
      title: 'Floor the hallway',
      userId: _userId,
      notes: 'Measured: 12 m2',
      now: clock.asDateTime,
    );
    await workspace.syncAll();

    // --- A adds the Capture to that Outcome's notes --------------------------
    clock.advance(1000);
    await DaoClarificationService(a.domain).addCaptureAsNote(
      _id('capture'),
      _id('outcome'),
      outcomeNotes: 'Measured: 12 m2\n\nTry the cork underlay\n6 mm sheet',
      completesClarification: true,
      userId: _userId,
      now: clock.asDateTime,
    );
    await workspace.syncAll();

    // --- B sees all three ---------------------------------------------------
    final outcomeOnB = await b.domain.todoDao.getTodo(_id('outcome'));
    expect(outcomeOnB!.notes,
        'Measured: 12 m2\n\nTry the cork underlay\n6 mm sheet');
    expect(
      await b.domain.captureDao.outcomeIdsForCapture(_id('capture')),
      [_id('outcome')],
    );
    final captureOnB = await b.domain.captureDao.getCapture(_id('capture'));
    expect(captureOnB!.clarifiedAt, isNotNull);
    // The Capture's own text crossed unchanged (ADR-0023).
    expect(captureOnB.title, 'Try the cork underlay');
    expect(captureOnB.notes, '6 mm sheet');

    // --- B re-routes the Capture: the pre-existing Outcome survives ----------
    clock.advance(1000);
    final carved = await DaoClarificationService(b.domain)
        .clarifyCaptureToOutcome(
      _id('capture'),
      to: RoutingKind.maybe,
      userId: _userId,
      title: 'Try the cork underlay',
      now: clock.asDateTime,
    );
    await workspace.syncAll();

    for (final device in [a, b]) {
      final kept = await device.domain.todoDao.getTodo(_id('outcome'));
      expect(kept, isNotNull,
          reason: 'the existing Outcome was deleted on ${device.label}');
      expect(kept!.notes,
          'Measured: 12 m2\n\nTry the cork underlay\n6 mm sheet',
          reason: 'the existing Outcome lost its notes on ${device.label}');
      expect(
        await device.domain.captureDao.outcomeIdsForCapture(_id('capture')),
        [carved],
        reason: 'the Capture still claims the old Outcome on ${device.label}',
      );
    }
  });

  test('a carve stays recognisable on device B after sync', () async {
    final workspace = await SimWorkspace.create();
    addTearDown(workspace.close);
    final a = workspace.a;
    final b = workspace.b;
    final clock = workspace.clock;

    clock.advance(1000);
    await a.domain.captureDao.insertCapture(CapturesCompanion(
      id: Value(_id('carved-capture')),
      title: const Value('Try the cork underlay'),
      captureSource: const Value('manual'),
      userId: const Value(_userId),
      createdAt: Value(clock.asDateTime),
    ));

    // A creates the Outcome by routing the Capture. The carve writes the
    // Outcome and its link at one instant.
    final firstCarve = await DaoClarificationService(a.domain)
        .clarifyCaptureToOutcome(
      _id('carved-capture'),
      to: RoutingKind.maybe,
      userId: _userId,
      title: 'Try the cork underlay',
      now: clock.asDateTime,
    );
    await workspace.syncAll();

    // The provenance test has to survive the op-log round trip: B must still
    // recognise the Outcome as this Capture's own carve.
    expect(
      await b.domain.captureDao.outcomeIdsCreatedFrom(_id('carved-capture')),
      [firstCarve],
    );

    // B re-routes the same Capture. Its retraction deletes the first carve and
    // keeps only the new one on both devices.
    clock.advance(1000);
    final secondCarve = await DaoClarificationService(b.domain)
        .clarifyCaptureToOutcome(
      _id('carved-capture'),
      to: RoutingKind.maybe,
      userId: _userId,
      title: 'Try the cork underlay',
      now: clock.asDateTime,
    );
    await workspace.syncAll();

    expect(secondCarve, isNot(firstCarve));
    for (final device in [a, b]) {
      expect(
        await device.domain.todoDao.getTodo(firstCarve),
        isNull,
        reason: 'the first carve survived on ${device.label}',
      );
      expect(
        await device.domain.captureDao.outcomeIdsForCapture(
          _id('carved-capture'),
        ),
        [secondCarve],
        reason: 'the Capture links to another Outcome on ${device.label}',
      );
    }
  });
}
