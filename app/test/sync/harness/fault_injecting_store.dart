/// A [QueryInterceptor] that fails one chosen write, on demand.
///
/// The receive pipeline's atomicity (#618) can only be asserted by killing a
/// write *mid-apply* and proving the store recovers. `interceptWith` wraps a
/// real executor — and, crucially, the transaction executors it hands out — so a
/// throw from [runInsert] here lands inside `SyncClient`'s receive transaction
/// exactly as a real `SQLITE_FULL`/`SQLITE_IOERR` would, and drift rolls the unit
/// back around it.
///
/// It arms a *single* fault: the next insert whose statement names the target
/// table throws once, then the injector disarms itself. Everything else — and
/// every write once disarmed — passes straight through. The fault is armed
/// **after** a device has enrolled (enrolment's own control writes must land
/// cleanly), so the store is built with a disarmed injector and armed only for
/// the write the test means to interrupt.
library;

import 'package:drift/drift.dart';
import 'package:sqlite3/common.dart' show SqliteException;

/// A non-slot-taken extended result code, so the injected fault is classified as
/// a genuine storage fault (the rollback path) rather than an author-chain slot
/// collision. `SQLITE_IOERR` is `10`.
const int _sqliteIoerr = 10;

class FaultInjectingInterceptor extends QueryInterceptor {
  /// The table name that, when its next matching insert runs, should throw — or
  /// null when disarmed. Matched as a substring of the statement, which for a
  /// drift insert is `INSERT INTO "table" (...)`.
  String? _failNextInsertIntoTable;

  /// How many matching inserts to let pass before the fault fires. Lets a test
  /// target the *Nth* insert into a table when the earlier ones belong to a
  /// different op — e.g. a chain-successor replay whose `op_log` write follows
  /// its predecessor's own write into the same table in one pull.
  int _skipMatchingInserts = 0;

  /// Whether `INSERT OR REPLACE INTO "table"` counts as a matching insert too.
  /// Off by default, so existing users see no change. A link written through
  /// `InsertMode.insertOrReplace` (`todo_tags`) never matches the plain form.
  bool _matchInsertOrReplace = false;

  /// How many faults this injector has thrown, so a test can assert the write it
  /// meant to interrupt was actually reached.
  int firedCount = 0;

  /// Arm the injector: the next insert into [table] throws a [SqliteException]
  /// once, then disarms. Names a table rather than a statement so a test says
  /// *which durable effect* it is interrupting, not how drift spells the SQL.
  void failNextInsertInto(String table, {bool includeInsertOrReplace = false}) =>
      failNthInsertInto(table, 1, includeInsertOrReplace: includeInsertOrReplace);

  /// Arm the injector on the [n]th (1-based) insert into [table]: the first
  /// `n - 1` matching inserts pass through, the nth throws once, then it disarms.
  /// The op-agnostic way to interrupt a write that shares its table with an
  /// earlier write in the same unit of work.
  void failNthInsertInto(String table, int n,
      {bool includeInsertOrReplace = false}) {
    assert(n >= 1, 'the target insert is 1-based');
    _failNextInsertIntoTable = table;
    _matchInsertOrReplace = includeInsertOrReplace;
    _skipMatchingInserts = n - 1;
  }

  /// Drop any armed fault. Writes pass through untouched from here on.
  void disarm() {
    _failNextInsertIntoTable = null;
    _skipMatchingInserts = 0;
    _matchInsertOrReplace = false;
  }

  @override
  Future<int> runInsert(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) {
    final target = _failNextInsertIntoTable;
    // Anchored to `INSERT INTO "table"` rather than a bare `"table"` substring,
    // so a column or literal that happens to share the target's name elsewhere
    // in the statement can never mistakenly arm the fault on the wrong insert.
    if (target != null &&
        (statement.contains('INSERT INTO "$target"') ||
            (_matchInsertOrReplace &&
                statement.contains('INSERT OR REPLACE INTO "$target"')))) {
      if (_skipMatchingInserts > 0) {
        _skipMatchingInserts--;
        return super.runInsert(executor, statement, args);
      }
      _failNextInsertIntoTable = null;
      firedCount++;
      throw SqliteException(
        extendedResultCode: _sqliteIoerr,
        message: 'fault injected before inserting into "$target"',
        operation: 'executing a statement',
        causingStatement: statement,
      );
    }
    return super.runInsert(executor, statement, args);
  }
}
