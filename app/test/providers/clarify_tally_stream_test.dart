import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/models/clarify_tally.dart';
import 'package:jeeves/providers/clarify_tally_stream.dart';

void main() {
  group('clarifyTallyStream', () {
    test('a count that reads fine is passed through', () async {
      const tally = ClarifyTally(clarifiedCount: 2, skippedCount: 1);
      final stream = clarifyTallyStream(Stream.value(tally));

      expect(await stream.first, tally);
    });

    test('a failed read is reported as an unavailable tally', () async {
      final stream = clarifyTallyStream(
        Stream<ClarifyTally>.error(Exception('the database went away')),
      );

      expect(await stream.first, const ClarifyTally.unavailable());
    });

    test('a failed read after a good one still ends on the unavailable '
        'tally', () async {
      final stream = clarifyTallyStream(
        Stream<ClarifyTally>.multi((controller) {
          controller.add(
              const ClarifyTally(clarifiedCount: 1, skippedCount: 0));
          controller.addError(Exception('the database went away'));
          controller.close();
        }),
      );

      expect(
        await stream.toList(),
        [
          const ClarifyTally(clarifiedCount: 1, skippedCount: 0),
          const ClarifyTally.unavailable(),
        ],
      );
    });
  });
}
