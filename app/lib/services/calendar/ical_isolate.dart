/// An isolate for reading iCalendar text, which can be killed.
///
/// A repeat rule can keep the thread that expands it busy without end, and a
/// time limit cannot fire on that thread. `Isolate.run` and `compute` cannot be
/// killed. An error stays in the isolate: its text can carry an event's fields,
/// so a failure is answered with no text and nothing is printed.
library;

import 'dart:async';
import 'dart:isolate';

/// The work failed, or the isolate is gone. Says nothing of why.
class IcalIsolateFailure implements Exception {
  const IcalIsolateFailure();
}

/// One isolate, spawned on first use, running one piece of work at a time.
class IcalIsolate {
  IcalIsolate({this.onSpawn});

  /// Told of the isolate once it runs, so a test can watch it.
  final void Function(Isolate isolate)? onSpawn;

  final _replies = ReceivePort();
  late final _inbox = StreamIterator<Object?>(_replies);
  Isolate? _isolate;
  SendPort? _requests;
  var _isClosed = false;

  /// [work] applied to [message] on the isolate. [work] must be a top-level or
  /// static function.
  Future<R> run<M, R>(R Function(M message) work, M message) async {
    if (_isClosed) throw const IcalIsolateFailure();
    final requests = _requests ??= await _spawn();
    requests.send(_Request<M, R>(work, message));
    final reply = await _reply();
    if (reply is! List) throw const IcalIsolateFailure();
    return reply.single as R;
  }

  /// Kills the isolate, whatever it is doing. Work in hand fails.
  void close() {
    _isClosed = true;
    _isolate?.kill(priority: Isolate.immediate);
    _replies.close();
  }

  Future<SendPort> _spawn() async {
    // The exit is answered with null, which reads as a failure.
    final isolate = await Isolate.spawn(_serve, _replies.sendPort,
        onExit: _replies.sendPort);
    if (_isClosed) {
      isolate.kill(priority: Isolate.immediate);
      throw const IcalIsolateFailure();
    }
    _isolate = isolate;
    onSpawn?.call(isolate);
    final requests = await _reply();
    if (requests is! SendPort) throw const IcalIsolateFailure();
    return requests;
  }

  Future<Object?> _reply() async {
    if (!await _inbox.moveNext()) throw const IcalIsolateFailure();
    return _inbox.current;
  }
}

class _Request<M, R> {
  const _Request(this.work, this.message);

  final R Function(M message) work;
  final M message;

  /// The result in a list, so that it cannot be taken for a failure.
  List<Object?> answer() => [work(message)];
}

/// The isolate's side.
void _serve(SendPort replies) {
  runZonedGuarded(
    () {
      final requests = ReceivePort();
      requests.listen((request) {
        try {
          replies.send((request as _Request).answer());
        } on Object {
          replies.send(null);
        }
      });
      replies.send(requests.sendPort);
    },
    (_, _) {},
    zoneSpecification: ZoneSpecification(print: (_, _, _, _) {}),
  );
}
