import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/search_result.dart';
import 'package:jeeves/screens/search/widgets/search_result_tile.dart';

Todo _fakeTodo() => Todo(
      id: 'o1',
      title: 'Paint the hallway',
      notes: null,
      doneAt: null,
      priority: 2,
      dueDate: null,
      createdAt: DateTime(2024, 1, 1),
      updatedAt: null,
      intent: 'next',
      timeEstimate: null,
      energyLevel: null,
      captureSource: 'manual',
      locationId: null,
      userId: 'local',
    );

void main() {
  testWidgets('a hit on a Folder names the folder', (tester) async {
    final result = SearchResult(
      todo: _fakeTodo(),
      tags: const [
        Tag(id: 'f1', name: 'Home renovation', type: 'project', userId: 'local'),
      ],
      matchedFields: const {SearchMatchField.projectTag},
    );

    await tester.pumpWidget(
      MaterialApp(home: Scaffold(body: SearchResultTile(result: result))),
    );
    await tester.pump();

    expect(find.textContaining('folder: Home renovation'), findsOneWidget);
    expect(find.textContaining(RegExp('project', caseSensitive: false)),
        findsNothing);
  });

  testWidgets('a Capture result keeps its Inbox chip (#1514)', (tester) async {
    // Every Outcome result now names the list it is on; a Capture is not an
    // Outcome and has no status to name, so its chip is unchanged.
    final result = SearchResult(
      capture: Capture(
        id: 'c1',
        title: 'Buy milk',
        notes: null,
        captureSource: 'manual',
        createdAt: DateTime(2024, 1, 1),
        clarifiedAt: null,
        updatedAt: null,
        userId: 'local',
      ),
      tags: const [],
      matchedFields: const {SearchMatchField.title},
    );

    await tester.pumpWidget(
      MaterialApp(home: Scaffold(body: SearchResultTile(result: result))),
    );
    await tester.pump();

    expect(find.text('Inbox'), findsOneWidget);
  });
}
