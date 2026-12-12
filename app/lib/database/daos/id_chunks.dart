/// Chunked `IN (…)` id lookups.
///
/// SQLite binds one variable per id in an `IN (…)` list, and a statement with
/// more bound variables than the ceiling (32,766 by default) fails before it
/// runs. A lookup over a long list of ids therefore goes in chunks, and the
/// results are put back together.
library;

/// The chunk width for `IN (…)` id lookups, well inside SQLite's default
/// bound-variable ceiling.
///
/// The width is the one `ActionDao.getCurrentActionTexts` uses.
const int idChunkSize = 500;

/// The ids of [ids] in chunks of at most [idChunkSize] ids, in order.
Iterable<List<T>> idChunks<T>(Iterable<T> ids) sync* {
  final list = ids.toList();
  for (var start = 0; start < list.length; start += idChunkSize) {
    yield list.sublist(start, (start + idChunkSize).clamp(0, list.length));
  }
}
