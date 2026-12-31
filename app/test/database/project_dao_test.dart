/// Projects in the domain store (issue #1761).
@TestOn('!browser')
library;

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/sync/domain_op_capture.dart';

import '../test_helpers.dart';

const _userId = 'test-user';
final _ts = DateTime.utc(2026, 12, 31, 9);

void main() {
  setUpAll(configureSqliteForTests);

  late RecordingDomainOpCapture capture;
  late GtdDatabase db;

  setUp(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    capture = RecordingDomainOpCapture();
    db = GtdDatabase(NativeDatabase.memory(), opCapture: capture);
  });
  tearDown(() async => db.close());

  test('getTodo returns the stored projectId', () async {
    await db.into(db.todos).insert(TodosCompanion(
          id: const Value('o-1'),
          title: const Value('Pack'),
          userId: const Value(_userId),
          createdAt: Value(_ts),
          projectId: const Value('p-1'),
        ));

    expect((await db.todoDao.getTodo('o-1'))!.projectId, 'p-1');
  });
}
