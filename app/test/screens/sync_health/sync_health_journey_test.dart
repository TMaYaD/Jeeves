/// The journey: a real fault happens, the indicator tells the truth about it,
/// and the screen behind it says what happened in the user's own words.
///
/// **The faults are real and so is everything that reads them.** Each group runs
/// a hostile server against a real `SimWorkspace` — a forged envelope, a withheld
/// op, a key that never arrived — and then feeds the widgets what the production
/// code makes of the resulting store: the real health SQL through the real
/// `syncIndicationFor`, and the real rows through the real
/// `syncHealthConditionsFor`. Nothing about the classification, the counts, the
/// copy or the grouping is staged.
///
/// Two harness rules this file obeys, both of which cost a ten-minute hang to
/// learn (docs/TESTING.md):
///
/// * **The staging happens in `setUp`, never inside a `testWidgets` body.** A
///   widget test body runs under `FakeAsync`, so a real `NativeDatabase` round
///   trip inside one never completes and the test sits until the harness times
///   it out. Where a body genuinely has to touch the store, it does so through
///   `tester.runAsync`.
/// * **The two providers' subscription plumbing is substituted**, and only
///   because a live Drift `watch()` under a widget test never settles. Each
///   override is a `Stream.value` over data read out of a real store a moment
///   earlier, so the widget sees exactly what the provider would have handed it.
@TestOn('!browser')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:jeeves/providers/auth_provider.dart';
import 'package:jeeves/providers/sync_health_detail_provider.dart';
import 'package:jeeves/providers/sync_status_provider.dart';
import 'package:jeeves/screens/app_shell.dart';
import 'package:jeeves/screens/sync_health/sync_health_copy.dart';
import 'package:jeeves/screens/sync_health/sync_health_screen.dart';
import 'package:jeeves/sync/alarm_resolution.dart';
import 'package:jeeves/sync/chain_verifier.dart';
import 'package:jeeves/sync/device_names.dart';
import 'package:jeeves/sync/device_re_enrolment.dart';
import 'package:jeeves/sync/enrolment_state.dart';
import 'package:jeeves/sync/envelope.dart';
import 'package:jeeves/sync/hlc.dart';
import 'package:jeeves/sync/ids.dart';
import 'package:jeeves/sync/recovery_escrow.dart';
import 'package:jeeves/sync/sync_client.dart';
import 'package:jeeves/sync/sync_health.dart';
import 'package:jeeves/sync/sync_health_detail.dart';
import 'package:jeeves/sync/sync_health_devices.dart';
import 'package:uuid/uuid.dart';

import '../../sync/harness/sim_device.dart';
import '../../sync/harness/sim_workspace.dart';

const String _collection = 'harness_docs';
const String _entityId = '5f2a9c3e-8d41-4b7a-9e26-0c1d3f5b7a92';

/// A peer's id, in the 32-hex spelling a clock carries.
const String _peerIdHex = '0123456789abcdef0123456789abcdef';

extension _Author on SimDevice {
  Future<void> authorLocal(String value) => client.capture(
        collection: _collection,
        entityId: _entityId,
        fields: {'step': value},
      );
}

/// Everything the two surfaces read, taken out of one real device.
typedef DeviceReport = ({
  SyncIndication indication,
  List<SyncHealthCondition> conditions,
});

Future<DeviceReport> _reportFor(
  SimDevice device, {
  List<SyncClient> extraClients = const [],
}) async {
  final clients = [device.client, ...extraClients];
  final health = <SyncHealth>[];
  final conditions = <SyncHealthCondition>[];
  for (final client in clients) {
    health.add(await client.health());
    conditions.addAll(syncHealthConditionsFor(
      workspaceId: client.workspaceId,
      alarms: await client.integrityAlarms(),
      refusals: await client.quarantined(),
    ));
  }
  return (
    indication: syncIndicationFor(
      enrolment: EnrolmentState.enrolled,
      hasMemberCredential: true,
      health: health,
    ),
    conditions: conditions,
  );
}

/// A device whose own op came back tampered with: the signature covers
/// `header || body`, so the receive path refuses it outright — the fail-closed
/// rule doing precisely its job, and a condition the app handled perfectly.
Future<void> _plantForgedEnvelope(SimWorkspace workspace) async {
  final a = workspace.a;
  await a.authorLocal('mine');
  await a.sync();
  final authored = await a.client.authoredEnvelopes();
  final tampered = Uint8List.fromList(authored.last);
  tampered[headerLengthBytes + 8] ^= 0x01;
  workspace.server.injectUnchecked(workspace.workspaceId, tampered);
  await a.sync();
}

class _SignedInAs extends CurrentUserIdNotifier {
  _SignedInAs(this.userId);
  final String userId;

  @override
  String build() => userId;
}

/// A resolver that must never be called.
///
/// The screen offers buttons, so a test that does not tap one must not reach
/// the store — and saying so loudly beats a button that quietly does nothing.
Future<void> _noResolver(
  SyncHealthCondition condition,
  AlarmResolution resolution,
) async {
  throw StateError('this test settles nothing');
}

/// A resolver that keeps the Future it returned.
///
/// The button's callback is a `void` one, so the Future the decision returns is
/// discarded by the framework and the test has no handle on it. The resolver is
/// the seam the test owns, so it keeps what it handed back — and the helper
/// that taps waits for it, instead of guessing how many turns the write takes.
class _RecordingResolver {
  _RecordingResolver(this._inner);

  final SyncAlarmResolver _inner;

  /// The decision's own future, while it is still running.
  Future<void>? pending;

  Future<void> call(
    SyncHealthCondition condition,
    AlarmResolution resolution,
  ) {
    final future = _inner(condition, resolution);
    pending = future;
    return future;
  }
}

/// The screen, over one device's real report.
///
/// The resolver is overridden with the **real** client, so a tap settles the
/// row behind the condition in the store the fault was staged in — the screen's
/// own seam is the only thing being replaced.
///
/// **The device lookup is overridden too**, and it has to be: the real one
/// reaches the live database, and a live Drift `watch()` under a widget test
/// never settles (docs/TESTING.md). The map is what the screen would have
/// resolved, so the sentence is the one the real lookup would produce.
///
/// The key keeps this scope apart from the indicator's: Riverpod refuses a
/// scope whose number of overrides changes, and a test that looks at the screen
/// and then at the drawer is two different sets of overrides.
Widget _screenOver(
  DeviceReport report, {
  required String userId,
  SyncAlarmResolver? resolver,
  Map<String, ConditionDevice> devices = const {},
}) =>
    ProviderScope(
      key: const ValueKey('sync-health-screen'),
      overrides: [
        currentUserIdProvider.overrideWith(() => _SignedInAs(userId)),
        syncHealthDetailProvider.overrideWith((_) => Stream.value(report.conditions)),
        syncAlarmResolverProvider.overrideWithValue(resolver ?? _noResolver),
        syncHealthConditionDevicesProvider.overrideWith((_) async => devices),
      ],
      child: const MaterialApp(home: SyncHealthScreen()),
    );

/// The screen, over a hand-built set of conditions.
///
/// For the claims that are about the screen's own behaviour — what a row
/// offers, what a row refuses to offer — rather than about the store.
Widget _screenOverConditions(
  List<SyncHealthCondition> conditions, {
  required String userId,
  _RecordingReEnroller? reEnroller,
  Map<String, ConditionDevice> devices = const {},
}) =>
    ProviderScope(
      key: const ValueKey('sync-health-screen'),
      overrides: [
        currentUserIdProvider.overrideWith(() => _SignedInAs(userId)),
        syncHealthDetailProvider.overrideWith((_) => Stream.value(conditions)),
        syncAlarmResolverProvider.overrideWithValue(_noResolver),
        if (reEnroller != null)
          syncDeviceReEnrolProvider.overrideWithValue(reEnroller.call),
        syncHealthConditionDevicesProvider.overrideWith((_) async => devices),
      ],
      child: const MaterialApp(home: SyncHealthScreen()),
    );

/// A re-enrolment seam that keeps what it was given.
///
/// The screen's button drops the Future the provider returned, so the test
/// needs a handle on it: this records the passphrase it was handed and the
/// decision's own future.
class _RecordingReEnroller {
  _RecordingReEnroller(this._inner);

  final SyncDeviceReEnroller _inner;

  /// The passphrase the screen passed, if it got that far.
  String? passphrase;

  Future<void>? pending;

  Future<void> call(String passphrase) {
    this.passphrase = passphrase;
    final future = _inner(passphrase);
    pending = future;
    return future;
  }
}

/// The withheld change the gap groups are staged on.
///
/// Device B makes two changes and the server simply stops serving the first,
/// so the second lands beyond the verified head. Withholding is detectable,
/// not preventable, and no later sync conjures it back — and the gap it leaves
/// on device A is about **B's** changes, which is what makes it a row the
/// screen can name a device for.
Future<void> _withholdPeerChange(SimWorkspace workspace) async {
  final b = workspace.b;
  await b.authorLocal('one');
  await b.authorLocal('two');
  await b.sync();
  final peerContent = [
    for (final op in workspace.server.storedOps)
      if (op.workspaceId == workspace.workspaceId &&
          op.header?.opClass == opClassContent &&
          op.header?.authorMemberId == b.identity.memberId)
        op.seq,
  ]..sort();
  workspace.server.omitSeqs.add(peerContent.first);
  await workspace.a.sync();
}

/// The names this device can see, resolved the way the app resolves them.
///
/// **The real check**: a name is shown for a peer only when this device has
/// applied that peer's Grant in the preferences Workspace.
DeviceNames _namesFor(SimDevice device) => DeviceNames(
      db: device.domain,
      readPlatformName: () async => null,
      isVerifiedDevice: (nodeIdHex) async =>
          deviceHasAppliedGrant(await device.preferencesClient, nodeIdHex),
    );

/// Record the user's decision on the row behind a condition, on a real device.
///
/// The same two calls the app makes, on the client that holds the row.
Future<void> _resolveOnDevice(
  SimDevice device,
  SyncHealthCondition condition,
  AlarmResolution resolution,
) async {
  switch (condition.source) {
    case SyncConditionSource.standingCondition:
      await device.client.resolveAlarm(condition.rowId, resolution);
    case SyncConditionSource.refusedItem:
      await device.client.resolveRefusedItem(condition.rowId, resolution);
  }
}

/// Tap something that reaches the real store.
///
/// A widget-test body runs under `FakeAsync`, which owns the clock and the
/// microtask queue but cannot advance a real `NativeDatabase` round trip — so
/// the tap and the store work it starts are done in a real zone, and the real
/// event queue is drained before the row is read back.
///
/// **The decision's own future is awaited, not guessed at.** The tap starts
/// the write and drops its Future, and a fixed number of drained turns is not
/// a promise that the write is done — so a read after the tap could read the
/// store before the decision landed in it. [resolver] is the seam that knows
/// what the decision returned, and the helper waits for it.
Future<void> _tapForReal(
  WidgetTester tester,
  Finder finder, {
  _RecordingResolver? resolver,
}) async {
  await tester.runAsync(() async {
    await tester.tap(finder);
    final decision = resolver?.pending;
    if (decision != null) await decision;
    await pumpEventQueue();
  });
  await tester.pump();
}

/// **The shipped `SyncIndicator`**, in the slot the shell puts it in: inside the
/// drawer, over a router that has somewhere for a tap to go.
///
/// It is the production widget and not a copy of its table, which is the whole
/// point — a test that re-declared the status-to-(glyph, tone, tooltip) mapping
/// would agree with itself no matter what the shell rendered, and the calm
/// band's amber outlined glyph is exactly the thing this file exists to hold.
/// The drawer is load-bearing too: the widget's tap closes the drawer before it
/// routes, and a `Drawer` registers a local history entry for that pop.
Widget _indicatorOver(DeviceReport report) {
  final router = GoRouter(
    initialLocation: '/inbox',
    routes: [
      GoRoute(
        path: '/inbox',
        builder: (_, _) => Scaffold(
          drawer: Drawer(
            child: Consumer(
              builder: (context, ref, _) =>
                  SyncIndicator(indication: ref.watch(syncStatusProvider).value),
            ),
          ),
          body: const SizedBox.shrink(),
        ),
      ),
      GoRoute(
        path: SyncHealthScreen.routePath,
        builder: (_, _) => const Scaffold(body: Text('the sync health screen')),
      ),
    ],
  );
  return ProviderScope(
    key: const ValueKey('sync-indicator'),
    overrides: [
      syncStatusProvider.overrideWith((_) => Stream.value(report.indication)),
    ],
    child: MaterialApp.router(routerConfig: router),
  );
}

/// Open the drawer, which is how a user reaches the indicator at all.
Future<void> _openDrawerOver(WidgetTester tester, DeviceReport report) async {
  await tester.pumpWidget(_indicatorOver(report));
  await tester.pumpAndSettle();
  tester.state<ScaffoldState>(find.byType(Scaffold)).openDrawer();
  await tester.pumpAndSettle();
}

/// Scoped to the indicator, so nothing the drawer or the scaffold happens to
/// build can stand in for what the widget under test rendered.
Finder _inIndicator(Finder matching) =>
    find.descendant(of: find.byType(SyncIndicator), matching: matching);

/// Every string the screen actually rendered, off-stage children excluded — the
/// collapsed screen is the thing under test.
List<String> _renderedText(WidgetTester tester) => [
      for (final element in find.byType(Text).evaluate())
        (element.widget as Text).data ??
            (element.widget as Text).textSpan?.toPlainText() ??
            '',
    ];

void main() {
  group('E1 a handled condition is not an error, and is readable', () {
    late SimWorkspace workspace;
    late DeviceReport report;

    setUp(() async {
      workspace = await SimWorkspace.create(deviceCount: 1);
      await _plantForgedEnvelope(workspace);
      report = await _reportFor(workspace.a);
    });

    tearDown(() async => workspace.close());

    testWidgets('the indicator is calm, not red, and is tappable', (tester) async {
      // FAILS ON MAIN: the same store paints the indicator permanently red.
      expect(report.indication.status, SyncStatus.worthKnowing);
      expect(report.indication.hasSomethingToReport, isTrue);

      await _openDrawerOver(tester, report);

      final icon = tester.widget<Icon>(_inIndicator(find.byType(Icon)));
      expect(icon.icon, Icons.cloud_done_outlined,
          reason: 'the shape differs from healthy, so the state survives a '
              'colour-blind reading');
      expect(icon.color, const Color(0xFFF59E0B));
      expect(
        tester.widget<Tooltip>(_inIndicator(find.byType(Tooltip))).message,
        syncHealthWorthKnowingTooltip,
      );

      await tester.tap(_inIndicator(find.byType(InkWell)));
      await tester.pumpAndSettle();
      expect(find.text('the sync health screen'), findsOneWidget);
    });

    testWidgets('the screen says what happened, in plain words', (tester) async {
      await tester.pumpWidget(_screenOver(report, userId: workspace.userId));
      await tester.pumpAndSettle();

      expect(
        find.text(sentenceForAlarmCode(IntegrityAlarmKind.signatureInvalid.code)),
        findsWidgets,
        reason: 'the refused item and the accusation it raised are the same '
            'event, so both rows say the same true thing',
      );
      expect(find.text(syncHealthHandledHeading), findsOneWidget);
      expect(
        find.text(syncHealthNeedsAttentionHeading),
        findsNothing,
        reason: "nothing of the user's is stuck",
      );
      expect(find.text(syncHealthAllHandledExplanation), findsOneWidget);
    });

    testWidgets('no machine vocabulary reaches the collapsed screen', (tester) async {
      await tester.pumpWidget(_screenOver(report, userId: workspace.userId));
      await tester.pumpAndSettle();

      final rendered = _renderedText(tester);
      expect(rendered, isNotEmpty);
      for (final text in rendered) {
        for (final word in syncHealthBannedWords) {
          expect(
            RegExp('\\b${RegExp.escape(word)}\\b', caseSensitive: false).hasMatch(text),
            isFalse,
            reason: 'the screen said "$word": $text',
          );
        }
        for (final phrase in syncHealthBannedDeviceReferences) {
          expect(
            text.toLowerCase().contains(phrase),
            isFalse,
            reason: 'the screen pointed at an unnamed device: $text',
          );
        }
        expect(
          RegExp(r'\b[a-z]+_[a-z_]+\b').hasMatch(text),
          isFalse,
          reason: 'a raw code reached the collapsed screen: $text',
        );
        expect(
          syncHealthIdPattern.hasMatch(text),
          isFalse,
          reason: 'an id reached the collapsed screen: $text',
        );
      }
      // The code, the row id and the engine's own detail live behind the
      // expander and nowhere else (#584 AC-4).
      expect(find.text(IntegrityAlarmKind.signatureInvalid.code), findsNothing);
    });

    testWidgets('only the offered resolutions are pressable, and nothing is dismissed',
        (tester) async {
      await tester.pumpWidget(_screenOver(report, userId: workspace.userId));
      await tester.pumpAndSettle();

      expect(find.byType(ElevatedButton), findsNothing);
      expect(find.byType(OutlinedButton), findsNothing);
      expect(find.byType(FilledButton), findsNothing);
      expect(
        find.byType(TextButton),
        findsOneWidget,
        reason: 'the refused change is settled by refusing it for good, and by '
            'nothing else',
      );
      expect(find.text('Never apply these changes'), findsOneWidget);
      expect(find.textContaining('Dismiss'), findsNothing);
      expect(find.textContaining('Retry'), findsNothing);
    });

    testWidgets('the refused change can be refused for good, and the device goes quiet',
        (tester) async {
      final resolver = _RecordingResolver(
        (condition, resolution) =>
            _resolveOnDevice(workspace.a, condition, resolution),
      );
      await tester.pumpWidget(_screenOver(
        report,
        userId: workspace.userId,
        resolver: resolver.call,
      ));
      await tester.pumpAndSettle();

      expect(find.text('Never apply these changes'), findsOneWidget);

      await _tapForReal(
        tester,
        find.text('Never apply these changes'),
        resolver: resolver,
      );

      final after = (await tester.runAsync(() => _reportFor(workspace.a)))!;
      expect(after.indication.status, SyncStatus.synced);
      expect(
        after.conditions,
        isEmpty,
        reason: 'a settled condition is not a condition any more',
      );

      await _openDrawerOver(tester, after);
      expect(
        _inIndicator(find.byType(InkWell)),
        findsNothing,
        reason: 'a device with nothing to report offers no way in',
      );
    });

    testWidgets('visiting the screen changes nothing in the store', (tester) async {
      final before = await tester.runAsync(() async => (
            refusals: (await workspace.a.client.quarantined()).length,
            alarms: (await workspace.a.client.integrityAlarms()).length,
            envelopes: await workspace.a.client.authoredEnvelopes(),
          ));

      await tester.pumpWidget(_screenOver(report, userId: workspace.userId));
      await tester.pumpAndSettle();

      final after = await tester.runAsync(() async => (
            refusals: (await workspace.a.client.quarantined()).length,
            alarms: (await workspace.a.client.integrityAlarms()).length,
            envelopes: await workspace.a.client.authoredEnvelopes(),
          ));
      expect(after!.refusals, before!.refusals);
      expect(after.alarms, before.alarms);
      expect(after.envelopes, before.envelopes);
    });
  });

  group('a server slightly ahead of this device is an error, and is named as one',
      () {
    late SimWorkspace workspace;
    late DeviceReport report;

    setUp(() async {
      workspace = await SimWorkspace.create(deviceCount: 1);
      final a = workspace.a;
      await a.sync();
      final authored = await a.client.authoredEnvelopes();
      // A write under this device's key at its next position that this device
      // never sent, then one local write covering that position.
      final unsent = await a.identity.signer.buildEnvelope(
        OpHeader(
          workspaceId: workspace.workspaceId,
          opClass: opClassContent,
          opId: const Uuid().v4(),
          authorMemberId: a.identity.memberId,
          authorKeyId: a.identity.keyId,
          authorSeq: authored.length + 1,
          prevAuthorHash: envelopeHash(authored.last),
        ),
        frameBody(Uint8List.fromList(utf8.encode(jsonEncode({
          'collection': _collection,
          'id': _entityId,
          'fields': {
            'step': {'v': 'written elsewhere'},
          },
          'hlc': [workspace.clock.nowMs, 0, a.identity.memberIdHex],
        })))),
      );
      workspace.server.injectUnchecked(workspace.workspaceId, unsent);
      await a.authorLocal('mine');
      await a.sync();
      report = await _reportFor(a);
    });

    tearDown(() async => workspace.close());

    testWidgets('the rollback sits under Needs attention', (tester) async {
      expect(report.indication.status, SyncStatus.error);

      await tester.pumpWidget(_screenOver(report, userId: workspace.userId));
      await tester.pumpAndSettle();

      expect(find.text(syncHealthNeedsAttentionHeading), findsOneWidget);
      expect(
        find.text(sentenceForAlarmCode(IntegrityAlarmKind.ownWritesRollback.code)),
        findsWidgets,
      );
      expect(find.text(syncHealthAllHandledExplanation), findsNothing);
    });
  });

  group('E1b a withheld op is an error, and is named as one', () {
    late SimWorkspace workspace;
    late DeviceReport report;

    setUp(() async {
      workspace = await SimWorkspace.create();
      await workspace.syncAll();
      await _withholdPeerChange(workspace);
      report = await _reportFor(workspace.a);
    });

    tearDown(() async => workspace.close());

    testWidgets('the gap sits under Needs attention, and the calm sentence is gone',
        (tester) async {
      expect(report.indication.status, SyncStatus.error);

      await tester.pumpWidget(_screenOver(report, userId: workspace.userId));
      await tester.pumpAndSettle();

      expect(find.text(syncHealthNeedsAttentionHeading), findsOneWidget);
      expect(
        find.text(sentenceForAlarmCode(IntegrityAlarmKind.authorChainGap.code)),
        findsWidgets,
      );
      expect(
        find.text(syncHealthAllHandledExplanation),
        findsNothing,
        reason: 'something does need the user, so the all-clear must not show',
      );
    });

    testWidgets('the gap offers the changes that arrived, and taking them clears it',
        (tester) async {
      final resolver = _RecordingResolver(
        (condition, resolution) =>
            _resolveOnDevice(workspace.a, condition, resolution),
      );
      await tester.pumpWidget(_screenOver(
        report,
        userId: workspace.userId,
        resolver: resolver.call,
      ));
      await tester.pumpAndSettle();

      expect(find.text(syncHealthNeedsAttentionHeading), findsOneWidget);
      expect(find.text('Use the changes that arrived'), findsOneWidget);

      await _tapForReal(
        tester,
        find.text('Use the changes that arrived'),
        resolver: resolver,
      );

      final after = (await tester.runAsync(() => _reportFor(workspace.a)))!;
      expect(
        after.conditions
            .where((c) => c.code == IntegrityAlarmKind.authorChainGap.code),
        isEmpty,
        reason: 'the gap is settled by the decision, not by hiding the row',
      );
      expect(
        after.indication.status,
        isNot(SyncStatus.error),
        reason: "the user's changes are no longer stuck behind the hole",
      );
    });

    testWidgets('a decision that cannot be finished says so, and the button comes back',
        (tester) async {
      await tester.pumpWidget(_screenOver(
        report,
        userId: workspace.userId,
        resolver: (condition, resolution) async {
          throw StateError('the write failed');
        },
      ));
      await tester.pumpAndSettle();

      await _tapForReal(tester, find.text('Use the changes that arrived'));

      expect(
        find.text(syncHealthResolutionFailedSentence),
        findsOneWidget,
        reason: 'a user who tapped a button and saw nothing happen cannot tell '
            'whether their answer was recorded',
      );
      expect(
        tester.widget<TextButton>(find.byType(TextButton)).onPressed,
        isNotNull,
        reason: 'the condition is still standing, so the user is owed the '
            'chance to try again',
      );
    });
  });

  group('a row offers only what its kind can be settled by', () {
    // Hand-built rows, because the claim is about the screen and not about the
    // store: what a row offers is a property of its kind, and the kinds that
    // offer nothing are the ones the store would refuse a decision for.
    SyncHealthCondition conditionFor(
      IntegrityAlarmKind kind, {
      List<AlarmResolution> resolutions = const [],
      bool resolutionInFlight = false,
    }) =>
        SyncHealthCondition(
          workspaceId: 'w1',
          source: SyncConditionSource.standingCondition,
          code: kind.code,
          firstSeenAt: DateTime.utc(2026, 7, 1),
          lastSeenAt: DateTime.utc(2026, 7, 1),
          occurrenceCount: 1,
          reAdmitted: false,
          rowId: 1,
          resolutions: resolutions,
          resolutionInFlight: resolutionInFlight,
        );

    testWidgets('a kind with no decision offers no button', (tester) async {
      await tester.pumpWidget(_screenOverConditions(
        [conditionFor(IntegrityAlarmKind.authorStreamReordered)],
        userId: 'sim-user',
      ));
      await tester.pumpAndSettle();

      expect(
        find.byType(TextButton),
        findsNothing,
        reason: 'a control the store would refuse is worse than no control',
      );
    });

    testWidgets('a decision on its way shows the progress bar and no button',
        (tester) async {
      await tester.pumpWidget(_screenOverConditions(
        [
          conditionFor(
            IntegrityAlarmKind.ownWritesRollback,
            resolutionInFlight: true,
          ),
        ],
        userId: 'sim-user',
      ));
      // The bar is an indeterminate animation, so the frame is pumped rather
      // than settled: it never stops moving.
      await tester.pump();

      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      expect(find.byType(TextButton), findsNothing);
      expect(find.text(syncHealthResolutionInFlightSentence), findsOneWidget);
    });
  });

  group('a server ahead of this device is offered re-enrolment, and nothing else',
      () {
    SyncHealthCondition serverAheadCondition({
      List<AlarmResolution> resolutions = const [AlarmResolution.reEnrolled],
      bool resolutionInFlight = false,
    }) =>
        SyncHealthCondition(
          workspaceId: 'w1',
          source: SyncConditionSource.standingCondition,
          code: IntegrityAlarmKind.ownWritesRollback.code,
          firstSeenAt: DateTime.utc(2026, 7, 1),
          lastSeenAt: DateTime.utc(2026, 7, 1),
          occurrenceCount: 1,
          reAdmitted: false,
          rowId: 1,
          resolutions: resolutions,
          resolutionInFlight: resolutionInFlight,
        );

    testWidgets('it shows exactly one button, and it says what it does',
        (tester) async {
      await tester.pumpWidget(_screenOverConditions(
        [serverAheadCondition()],
        userId: 'sim-user',
      ));
      await tester.pumpAndSettle();

      expect(find.byType(TextButton), findsOneWidget);
      expect(find.text(syncHealthReEnrolLabel), findsOneWidget);
    });

    testWidgets('tapping it asks for the passphrase, and cancelling does '
        'nothing at all', (tester) async {
      final reEnroller = _RecordingReEnroller((_) async {});
      await tester.pumpWidget(_screenOverConditions(
        [serverAheadCondition()],
        userId: 'sim-user',
        reEnroller: reEnroller,
      ));
      await tester.pumpAndSettle();

      await tester.tap(find.text(syncHealthReEnrolLabel));
      await tester.pumpAndSettle();

      expect(find.text(syncHealthReEnrolExplanation), findsOneWidget);
      expect(find.text(syncHealthReEnrolPassphraseLabel), findsOneWidget);

      await tester.tap(find.text(syncHealthReEnrolCancelLabel));
      await tester.pumpAndSettle();

      expect(reEnroller.passphrase, isNull,
          reason: 'cancelling asks for nothing and does nothing');
      expect(find.text(syncHealthReEnrolExplanation), findsNothing);
    });

    testWidgets('confirming passes the typed passphrase to the provider',
        (tester) async {
      final reEnroller = _RecordingReEnroller((_) async {});
      await tester.pumpWidget(_screenOverConditions(
        [serverAheadCondition()],
        userId: 'sim-user',
        reEnroller: reEnroller,
      ));
      await tester.pumpAndSettle();

      await tester.tap(find.text(syncHealthReEnrolLabel));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'the passphrase');
      await tester.tap(find.text(syncHealthReEnrolConfirmLabel));
      await tester.pumpAndSettle();

      expect(reEnroller.passphrase, 'the passphrase');
    });

    testWidgets('a wrong passphrase says so, and leaves the choice on the row',
        (tester) async {
      final reEnroller = _RecordingReEnroller((_) async {
        throw const RecoveryEscrowException(
          RecoveryEscrowFailure.wrongPassphrase,
          'not the passphrase',
        );
      });
      await tester.pumpWidget(_screenOverConditions(
        [serverAheadCondition()],
        userId: 'sim-user',
        reEnroller: reEnroller,
      ));
      await tester.pumpAndSettle();

      await tester.tap(find.text(syncHealthReEnrolLabel));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'wrong');
      await tester.tap(find.text(syncHealthReEnrolConfirmLabel));
      await tester.pumpAndSettle();

      expect(find.text(syncHealthReEnrolWrongPassphrase), findsOneWidget);
      expect(find.text(syncHealthReEnrolLabel), findsOneWidget,
          reason: 'the condition still stands, so the choice is still there');
    });

    testWidgets('a failure that is not a wrong passphrase says so too',
        (tester) async {
      final reEnroller = _RecordingReEnroller((_) async {
        throw StateError('the server said no');
      });
      await tester.pumpWidget(_screenOverConditions(
        [serverAheadCondition()],
        userId: 'sim-user',
        reEnroller: reEnroller,
      ));
      await tester.pumpAndSettle();

      await tester.tap(find.text(syncHealthReEnrolLabel));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'the passphrase');
      await tester.tap(find.text(syncHealthReEnrolConfirmLabel));
      await tester.pumpAndSettle();

      expect(find.text(syncHealthReEnrolFailed), findsOneWidget);
      expect(find.text(syncHealthReEnrolLabel), findsOneWidget);
    });

    testWidgets('a device already being set up again is told so, and nothing '
        'else', (tester) async {
      // The attempt belongs to the device, not to the row: a second
      // Workspace's row offers the same choice, and the provider refuses the
      // second attempt. The row that asked for it says what is true.
      final reEnroller = _RecordingReEnroller((_) async {
        throw const ReEnrolmentAlreadyRunning();
      });
      await tester.pumpWidget(_screenOverConditions(
        [serverAheadCondition()],
        userId: 'sim-user',
        reEnroller: reEnroller,
      ));
      await tester.pumpAndSettle();

      await tester.tap(find.text(syncHealthReEnrolLabel));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'the passphrase');
      await tester.tap(find.text(syncHealthReEnrolConfirmLabel));
      await tester.pumpAndSettle();

      expect(find.text(syncHealthReEnrolAlreadyRunning), findsOneWidget);
      expect(
        find.text(syncHealthReEnrolFailed),
        findsNothing,
        reason: 'nothing failed: the other attempt is doing the work',
      );
    });

    testWidgets('the row is gone when the dialog closes, and nothing is said '
        'to it', (tester) async {
      // The health stream moves on while the dialog is open, and the row this
      // dialog belongs to is gone. Confirming must not then tell a row that
      // is not there anything at all.
      final conditions = StreamController<List<SyncHealthCondition>>();
      addTearDown(conditions.close);
      await tester.pumpWidget(
        ProviderScope(
          key: const ValueKey('sync-health-screen'),
          overrides: [
            currentUserIdProvider.overrideWith(() => _SignedInAs('sim-user')),
            syncHealthDetailProvider.overrideWith((_) => conditions.stream),
            syncAlarmResolverProvider.overrideWithValue(_noResolver),
            syncDeviceReEnrolProvider.overrideWithValue((_) async {}),
          ],
          child: const MaterialApp(home: SyncHealthScreen()),
        ),
      );
      conditions.add([serverAheadCondition()]);
      await tester.pumpAndSettle();

      await tester.tap(find.text(syncHealthReEnrolLabel));
      await tester.pumpAndSettle();
      expect(find.text(syncHealthReEnrolExplanation), findsOneWidget);

      // The condition goes away while the dialog is open.
      conditions.add([]);
      await tester.pumpAndSettle();

      await tester.tap(find.text(syncHealthReEnrolConfirmLabel));
      await tester.pumpAndSettle();

      expect(
        tester.takeException(),
        isNull,
        reason: 'a row that is gone must not be told about anything',
      );
    });

    testWidgets('a decided row shows the progress bar and no button',
        (tester) async {
      // The decision is the User's answer; the resolution is the server
      // acknowledging the upload that answer set in motion. Between the two
      // the row is decided and unresolved, and it offers nothing: the answer
      // has been given.
      await tester.pumpWidget(_screenOverConditions(
        [
          serverAheadCondition(
            resolutions: const [],
            resolutionInFlight: true,
          ),
        ],
        userId: 'sim-user',
      ));
      // The bar is an indeterminate animation, so the frame is pumped rather
      // than settled: it never stops moving.
      await tester.pump();

      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      expect(find.byType(TextButton), findsNothing);
      expect(find.text(syncHealthResolutionInFlightSentence), findsOneWidget);
    });
  });

  group('E1c a device whose missing change was accepted is not asked about again',
      () {
    late SimWorkspace workspace;
    late DeviceReport report;

    setUp(() async {
      workspace = await SimWorkspace.create();
      await workspace.syncAll();
      await _withholdPeerChange(workspace);
      // The user takes what arrived, through the real client.
      final gap = (await workspace.a.client.integrityAlarms()).singleWhere(
        (alarm) => alarm.kind == IntegrityAlarmKind.authorChainGap.code,
      );
      await workspace.a.client
          .resolveAlarm(gap.id, AlarmResolution.tookUpstream);
      // The device keeps writing; the missing change never arrives.
      await workspace.b.authorLocal('three');
      await workspace.b.sync();
      await workspace.a.sync();
      report = await _reportFor(workspace.a);
    });

    tearDown(() async => workspace.close());

    testWidgets('the status is not error and the tile is not tappable',
        (tester) async {
      expect(report.indication.status, isNot(SyncStatus.error));
      expect(report.indication.hasSomethingToReport, isFalse);
      expect(report.conditions, isEmpty);

      await _openDrawerOver(tester, report);
      expect(
        _inIndicator(find.byType(InkWell)),
        findsNothing,
        reason: 'a device with nothing to report offers no way in',
      );
    });
  });

  group('E2 a clean device has no entry point', () {
    late SimWorkspace workspace;
    late DeviceReport report;

    setUp(() async {
      workspace = await SimWorkspace.create(deviceCount: 1);
      await workspace.a.authorLocal('nothing wrong here');
      await workspace.a.sync();
      report = await _reportFor(workspace.a);
    });

    tearDown(() async => workspace.close());

    testWidgets('the tile is not tappable, and the glyph is healthy', (tester) async {
      expect(report.indication.status, SyncStatus.synced);
      expect(report.indication.hasSomethingToReport, isFalse);
      expect(report.conditions, isEmpty);

      await _openDrawerOver(tester, report);
      expect(
        _inIndicator(find.byType(InkWell)),
        findsNothing,
        reason: 'a device with nothing to report offers no way in',
      );
      expect(
        tester.widget<Icon>(_inIndicator(find.byType(Icon))).icon,
        Icons.cloud_done,
      );
    });

    testWidgets('deep-linking it anyway shows an empty account, not a blank page',
        (tester) async {
      // A route is reachable by more than a tap, so the screen must survive
      // being opened with nothing to say.
      await tester.pumpWidget(_screenOver(report, userId: workspace.userId));
      await tester.pumpAndSettle();

      expect(find.text(syncHealthAllHandledExplanation), findsOneWidget);
      expect(find.text(syncHealthNeedsAttentionHeading), findsNothing);
      expect(find.text(syncHealthHandledHeading), findsNothing);
    });
  });

  group('E2b a device waiting on a key has no entry point either', () {
    late SimWorkspace workspace;
    late DeviceReport report;

    setUp(() async {
      workspace = await SimWorkspace.create(deviceCount: 2);
      final a = workspace.a;
      final b = workspace.b;
      await a.enrolment.turnOnEncryption(passphrase: workspace.passphrase);
      await workspace.syncAll();
      // A rotation B holds no wrap for: revoked, and served anyway by a hostile
      // server. A live member re-fetches its wrap on the pull tail and heals
      // itself, which is the whole reason this condition is self-healing.
      await a.enrolment.revokeAndRotate(
        passphrase: workspace.passphrase,
        memberId: b.identity.memberId,
      );
      await a.authorLocal('after the rotation');
      await a.sync();
      workspace.server.poisonGrantLiveness(
        workspace.workspaceId,
        workspace.ownerGrantIdOf(b.identity.memberId),
      );
      await b.client.sync();
      report = await _reportFor(b);
    });

    tearDown(() async => workspace.close());

    testWidgets('not an error, and nothing to read', (tester) async {
      // FAILS ON MAIN on both counts: today this is a permanent red icon for a
      // condition that heals itself and that the user cannot act on.
      expect(report.indication.status, SyncStatus.synced);
      expect(report.indication.hasSomethingToReport, isFalse);
      expect(report.conditions, isEmpty);

      await _openDrawerOver(tester, report);
      expect(_inIndicator(find.byType(InkWell)), findsNothing);
    });
  });

  group('E5 both Workspaces are present and attributed', () {
    late SimWorkspace workspace;
    late DeviceReport report;

    setUp(() async {
      workspace = await SimWorkspace.create(deviceCount: 1);
      await _plantForgedEnvelope(workspace);
      report = await _reportFor(
        workspace.a,
        extraClients: [await workspace.a.preferencesClient],
      );
    });

    tearDown(() async => workspace.close());

    testWidgets('the section is labelled in the user\'s terms, never by id',
        (tester) async {
      await tester.pumpWidget(_screenOver(report, userId: workspace.userId));
      await tester.pumpAndSettle();

      expect(
        find.text(syncWorkspaceLabelFor(workspace.workspaceId, workspace.userId)!),
        findsOneWidget,
      );
      expect(find.textContaining(workspace.workspaceId), findsNothing);
    });

    test('every id this build knows has an honest label, and no other does', () {
      expect(
        syncWorkspaceLabelFor(defaultWorkspaceId('sim-user'), 'sim-user'),
        'TASKS AND LISTS',
      );
      expect(
        syncWorkspaceLabelFor(userPreferencesWorkspaceId('sim-user'), 'sim-user'),
        'SETTINGS',
      );
      expect(syncWorkspaceLabelFor('not-a-workspace-of-ours', 'sim-user'), isNull);
    });
  });

  group('an expander stays on the row it was opened on', () {
    // The one group here whose rows are hand-built rather than staged from a
    // real fault, because the claim is not about the store: it is about element
    // identity across two emissions. `ExpansionTile` owns its expanded state and
    // Flutter matches children by position without a key, so a re-ordered
    // emission would slide one row's open detail under another row's sentence —
    // and `rowId` alone cannot be that key, since the screen folds two tables
    // across two Workspaces and their row ids collide.
    SyncHealthCondition conditionFor(IntegrityAlarmKind kind, int rowId) =>
        SyncHealthCondition(
          workspaceId: 'w1',
          source: SyncConditionSource.standingCondition,
          code: kind.code,
          firstSeenAt: DateTime.utc(2026, 7, 1),
          lastSeenAt: DateTime.utc(2026, 7, 1),
          occurrenceCount: 1,
          reAdmitted: false,
          rowId: rowId,
        );

    test('two rows sharing a table id are still told apart', () {
      final alarm = conditionFor(IntegrityAlarmKind.signatureInvalid, 1);
      final refusal = SyncHealthCondition(
        workspaceId: 'w1',
        source: SyncConditionSource.refusedItem,
        code: SyncRejectionReason.badSignature.code,
        firstSeenAt: DateTime.utc(2026, 7, 1),
        lastSeenAt: DateTime.utc(2026, 7, 1),
        occurrenceCount: 1,
        reAdmitted: false,
        rowId: 1,
      );
      expect(
        conditionRowKey(alarm),
        isNot(conditionRowKey(refusal)),
        reason: 'duplicate sibling keys are a crash, not a mis-match',
      );
    });

    testWidgets('a re-ordered emission does not move the open detail',
        (tester) async {
      final first = conditionFor(IntegrityAlarmKind.signatureInvalid, 1);
      final second = conditionFor(IntegrityAlarmKind.aeadFailure, 2);
      final conditions = StreamController<List<SyncHealthCondition>>();
      addTearDown(conditions.close);

      await tester.pumpWidget(ProviderScope(
        overrides: [
          currentUserIdProvider.overrideWith(() => _SignedInAs('sim-user')),
          syncHealthDetailProvider.overrideWith((_) => conditions.stream),
          syncHealthConditionDevicesProvider
              .overrideWith((_) async => const <String, ConditionDevice>{}),
        ],
        child: const MaterialApp(home: SyncHealthScreen()),
      ));
      conditions.add([first, second]);
      await tester.pumpAndSettle();

      await tester.tap(find.text(sentenceForCondition(first)));
      await tester.pumpAndSettle();
      expect(find.textContaining(first.code), findsOneWidget);

      conditions.add([second, first]);
      await tester.pumpAndSettle();

      expect(
        find.textContaining(first.code),
        findsOneWidget,
        reason: 'the row the user opened closed itself when the list re-ordered',
      );
      expect(
        find.textContaining(second.code),
        findsNothing,
        reason: "a row nobody opened is showing another row's detail",
      );
    });
  });

  group('the device a change was made on', () {
    late SimWorkspace workspace;
    late DeviceReport report;
    late Map<String, ConditionDevice> devices;

    setUp(() async {
      workspace = await SimWorkspace.create();
      await workspace.syncAll();
      await _withholdPeerChange(workspace);
      report = await _reportFor(workspace.a);
      // **Resolved here and not in the test body**: a widget test body runs
      // under `FakeAsync`, and the real store read the resolution needs never
      // completes inside one.
      devices = await conditionDevicesFor(
        deviceNames: _namesFor(workspace.a),
        userId: workspace.userId,
        conditions: report.conditions,
      );
    });

    tearDown(() async => workspace.close());

    /// The gap the withheld change leaves on this device.
    SyncHealthCondition gap() => report.conditions.firstWhere(
          (condition) =>
              condition.code == IntegrityAlarmKind.authorChainGap.code,
        );

    testWidgets('a peer with no name is one neutral phrase, and no id',
        (tester) async {
      // The gap is about the *other* device's changes, so the row has an
      // author and the screen can say something about it.
      expect(gap().memberId, workspace.b.identity.memberId);
      expect(devices[gap().memberId!], isA<UnnamedPeerDevice>());

      await tester.pumpWidget(_screenOver(
        report,
        userId: workspace.userId,
        devices: devices,
      ));
      await tester.pumpAndSettle();

      expect(find.text(syncHealthNeedsAttentionHeading), findsOneWidget);
      expect(
        find.text(sentenceForAlarmCode(
          IntegrityAlarmKind.authorChainGap.code,
          device: const UnnamedPeerDevice(),
        )),
        findsWidgets,
      );
      expect(
        find.textContaining(syncHealthUnnamedDevicePhrase),
        findsWidgets,
      );
      expect(
        _renderedText(tester).join(' '),
        isNot(contains(workspace.b.identity.memberId)),
        reason: 'the id of the device the change was made on is not shown',
      );
    });
  });

  group('a named peer', () {
    late SimWorkspace workspace;
    late DeviceReport report;
    late Map<String, ConditionDevice> devices;

    setUp(() async {
      workspace = await SimWorkspace.create();
      await workspace.syncAll();
      await _withholdPeerChange(workspace);
      // The user named the other device, and the name reached this one.
      await workspace.a.domain.userPreferencesDao.set(
        workspace.userId,
        deviceNameKey(workspace.b.identity.memberId),
        jsonEncode('Kitchen Tablet'),
      );
      report = await _reportFor(workspace.a);
      // Resolved here and not in the test body: see the group above.
      devices = await conditionDevicesFor(
        deviceNames: _namesFor(workspace.a),
        userId: workspace.userId,
        conditions: report.conditions,
      );
    });

    tearDown(() async => workspace.close());

    testWidgets('the name is in the sentence, and no id is on the screen',
        (tester) async {
      final gap = report.conditions.firstWhere(
        (condition) =>
            condition.code == IntegrityAlarmKind.authorChainGap.code,
      );
      expect(devices[gap.memberId!], isA<NamedPeerDevice>());
      expect(
        (devices[gap.memberId!]! as NamedPeerDevice).name,
        'Kitchen Tablet',
      );

      await tester.pumpWidget(_screenOver(
        report,
        userId: workspace.userId,
        devices: devices,
      ));
      await tester.pumpAndSettle();

      expect(find.text(syncHealthNeedsAttentionHeading), findsOneWidget);
      expect(
        find.text(sentenceForAlarmCode(
          IntegrityAlarmKind.authorChainGap.code,
          device: const NamedPeerDevice('Kitchen Tablet', _peerIdHex),
        )),
        findsWidgets,
      );

      final shown = _renderedText(tester).join(' ');
      expect(shown, isNot(contains(workspace.b.identity.memberId)));
      expect(shown, isNot(contains(memberIdToHex(workspace.b.identity.memberId))));
    });
  });

  group('a name that carries the peer\'s own id', () {
    late SimWorkspace workspace;
    late DeviceReport report;
    late Map<String, ConditionDevice> devices;
    late String peerIdHex;

    setUp(() async {
      workspace = await SimWorkspace.create();
      await workspace.syncAll();
      await _withholdPeerChange(workspace);
      peerIdHex = memberIdToHex(workspace.b.identity.memberId);
      // The user named the other device with its own id joined to other
      // text — one long hex run, which the general rule leaves alone.
      await workspace.a.domain.userPreferencesDao.set(
        workspace.userId,
        deviceNameKey(workspace.b.identity.memberId),
        jsonEncode('cafe$peerIdHex'),
      );
      report = await _reportFor(workspace.a);
      devices = await conditionDevicesFor(
        deviceNames: _namesFor(workspace.a),
        userId: workspace.userId,
        conditions: report.conditions,
      );
    });

    tearDown(() async => workspace.close());

    testWidgets('the id is hidden though it is joined to other text',
        (tester) async {
      final gap = report.conditions.firstWhere(
        (condition) =>
            condition.code == IntegrityAlarmKind.authorChainGap.code,
      );
      expect(devices[gap.memberId!], isA<NamedPeerDevice>());

      await tester.pumpWidget(_screenOver(
        report,
        userId: workspace.userId,
        devices: devices,
      ));
      await tester.pumpAndSettle();

      final shown = _renderedText(tester).join(' ');
      expect(shown, isNot(contains(peerIdHex)));
      expect(shown, contains(syncHealthHiddenIdMarker));
    });
  });

  group('the expanded row', () {
    testWidgets('shows the code and hides every id', (tester) async {
      const memberId = '01234567-89ab-cdef-0123-456789abcdef';
      final condition = SyncHealthCondition(
        workspaceId: 'w1',
        source: SyncConditionSource.standingCondition,
        code: IntegrityAlarmKind.authorChainGap.code,
        firstSeenAt: DateTime.utc(2026, 7, 1),
        lastSeenAt: DateTime.utc(2026, 7, 1),
        occurrenceCount: 1,
        reAdmitted: false,
        rowId: 7,
        memberId: memberId,
        detail: 'member $memberId held no live Grant at seq 12; '
            'hlc ${memberIdToHex(memberId)}; '
            'op hlc member cafe${memberIdToHex(memberId)} is not the author',
      );

      await tester.pumpWidget(
        _screenOverConditions([condition], userId: 'sim-user'),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text(sentenceForCondition(condition)));
      await tester.pumpAndSettle();

      final shown = tester.widget<SelectableText>(find.byType(SelectableText)).data!;
      expect(shown, contains(condition.code));
      expect(shown, contains('row 7'));
      expect(shown, contains(syncHealthHiddenIdMarker));
      expect(shown, isNot(contains(memberId)));
      expect(shown, isNot(contains(memberIdToHex(memberId))));
      expect(
        shown,
        isNot(contains('cafe${memberIdToHex(memberId)}')),
        reason: 'the author id is not shown where it is joined to other text',
      );
      expect(
        shown,
        isNot(contains('member $memberId')),
        reason: 'the author id is not shown, in any spelling',
      );
    });
  });
}
