/// A Capture typed on one device reaches the account's other devices.
///
/// Driven through two hosted phones over one fake server: the second device is
/// the witness that the ops really left the first.
@TestOn('!browser')
library;

import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/sync/sync_lifecycle.dart';

import '../../test_helpers.dart';
import '../harness/fake_sync_server.dart';
import '../harness/sim_device.dart' show FakeClock;
import '../harness/sim_workspace.dart' show simulationStartWallMs;
import '../harness/stack_phone.dart';

const String _userId = 'typed-capture-user';
const String _passphrase = 'correct horse battery staple';

void main() {
  setUpAll(configureSqliteForTests);

  late FakeSyncServer server;
  late FakeClock clock;

  setUp(() {
    server = FakeSyncServer();
    clock = FakeClock(simulationStartWallMs);
  });

  Future<StackPhone> phoneNamed(String label) async {
    final phone = await StackPhone.create(
      label: label,
      userId: _userId,
      server: server,
      clock: clock,
      hosted: true,
    );
    addTearDown(phone.close);
    return phone;
  }

  Future<void> flush(StackPhone phone) => phone.stack.defaultClient.flushOutbox();

  /// Phone A, enrolled and past its first upload.
  Future<StackPhone> setUpPhone() async {
    final phone = await phoneNamed('A');
    await phone.enrolAsFirstDevice(passphrase: _passphrase);
    expect(await phone.activate(), SyncActivation.active);
    await flush(phone);
    return phone;
  }

  /// The account's second device, set up after [setUpPhone].
  Future<StackPhone> secondPhone() async {
    final phone = await phoneNamed('B');
    await phone.enrolWithPassphrase(_passphrase);
    expect(await phone.activate(), SyncActivation.active);
    return phone;
  }

  Future<List<Capture>> inboxOf(StackPhone phone) =>
      phone.domain.captureDao.watchInbox().first;

  test('a Capture typed without an id reaches the second device', () async {
    final phone = await setUpPhone();
    clock.advance(1000);
    await phone.domain.captureDao.insertCapture(CapturesCompanion(
      title: const Value('Buy milk'),
      captureSource: const Value('manual'),
      userId: const Value(_userId),
      createdAt: Value(clock.asDateTime),
    ));
    await flush(phone);

    final other = await secondPhone();

    expect((await inboxOf(other)).map((capture) => capture.title), ['Buy milk']);
  });
}
