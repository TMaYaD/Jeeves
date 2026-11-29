/// The arrival event, handled one Place at a time (issue #1092).
///
/// The OS can wake Jeeves for several Places at once. One of them failing
/// must not silence the others: an arrival that could not be shown for one
/// Place must not lose the arrival for the next.
library;

/// Handles each of [items] on its own, and reports the first failure.
///
/// Every item is handled, whatever the others did. The first failure is
/// raised once they all are, so it is still reported and not swallowed.
Future<void> handleEachItem<T>(
  Iterable<T> items,
  Future<void> Function(T item) handle,
) async {
  Object? firstError;
  StackTrace? firstStackTrace;
  for (final item in items) {
    try {
      await handle(item);
    } catch (error, stackTrace) {
      firstError ??= error;
      firstStackTrace ??= stackTrace;
    }
  }
  if (firstError != null) {
    Error.throwWithStackTrace(firstError, firstStackTrace!);
  }
}
