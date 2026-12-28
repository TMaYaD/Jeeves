/// The suggestion row under the Outcome field (issue #1433).
library;

import 'dart:async';

import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/providers/outcome_suggestion_provider.dart';
import 'package:jeeves/widgets/outcome_suggestion_row.dart';

import '../helpers/fake_on_device_model.dart';
import '../test_helpers.dart';

const _suggestion = 'Teeth cleaned and checked for the year';

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.runAsync(() => pumpEventQueue());
    await tester.pump(const Duration(milliseconds: 20));
  }
}

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;
  late FakeOnDeviceModel model;

  setUp(() {
    db = GtdDatabase(NativeDatabase.memory());
    model = FakeOnDeviceModel(answer: _suggestion);
  });
  tearDown(() => db.close());

  Future<Capture> insertCapture({
    String id = 'c1',
    String title = 'call dentist',
    String? notes,
  }) async {
    final now = DateTime(2026, 12, 7, 9);
    await db.captureDao.insertCapture(
      CapturesCompanion(
        id: Value(id),
        title: Value(title),
        notes: notes == null ? const Value.absent() : Value(notes),
        captureSource: const Value('manual'),
        userId: const Value('local'),
        createdAt: Value(now),
        updatedAt: Value(now),
      ),
    );
    return (await db.captureDao.getCapture(id))!;
  }

  Future<void> mount(
    WidgetTester tester,
    Capture capture, {
    bool enabled = true,
    bool useSetsTheText = true,
  }) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [onDeviceModelProvider.overrideWithValue(model)],
        child: MaterialApp(
          home: Scaffold(
            body: _Host(
              capture: capture,
              enabled: enabled,
              useSetsTheText: useSetsTheText,
            ),
          ),
        ),
      ),
    );
  }

  String fieldText(WidgetTester tester) => tester
      .widget<TextField>(find.byKey(const Key('outcome_field')))
      .controller!
      .text;

  testWidgets('a phone without the model shows nothing', (tester) async {
    model.ready = false;
    await mount(tester, await insertCapture());
    await _settle(tester);

    expect(find.byKey(const Key('outcome_suggestion')), findsNothing);
    expect(model.prompts, isEmpty);
  });

  testWidgets('while the model answers, the frame says so', (tester) async {
    final hold = Completer<void>();
    model.holdAnswer = hold;
    await mount(tester, await insertCapture());
    await _settle(tester);

    expect(find.byKey(const Key('outcome_suggestion')), findsOneWidget);
    expect(find.text('Suggesting an Outcome…'), findsOneWidget);
    expect(find.byKey(const Key('outcome_suggestion_use')), findsNothing);
    expect(find.byKey(const Key('outcome_suggestion_dismiss')), findsNothing);

    hold.complete();
    await _settle(tester);
  });

  testWidgets('the suggestion arrives with Use and a dismiss', (tester) async {
    await mount(tester, await insertCapture());
    await _settle(tester);

    expect(find.byKey(const Key('outcome_suggestion')), findsOneWidget);
    expect(find.text('Suggested Outcome'), findsOneWidget);
    expect(find.text(_suggestion), findsOneWidget);
    expect(find.byKey(const Key('outcome_suggestion_use')), findsOneWidget);
    expect(find.byKey(const Key('outcome_suggestion_dismiss')), findsOneWidget);
    expect(find.byIcon(Icons.auto_awesome), findsOneWidget);
    expect(find.byTooltip('Dismiss suggestion'), findsOneWidget);
    expect(find.text('Suggesting an Outcome…'), findsNothing);
  });

  testWidgets('the frame keeps its height when the text arrives',
      (tester) async {
    model.answer = 'Passport renewed';
    final hold = Completer<void>();
    model.holdAnswer = hold;
    await mount(tester, await insertCapture(title: 'passport'));
    await _settle(tester);
    final thinking = tester
        .getSize(find.byKey(const Key('outcome_suggestion')))
        .height;

    hold.complete();
    await _settle(tester);
    final offered = tester
        .getSize(find.byKey(const Key('outcome_suggestion')))
        .height;

    expect(offered, thinking);
  });

  testWidgets('a suggestion that wraps to two lines keeps the frame height',
      (tester) async {
    // On a phone the suggestion sits beside its two buttons, and the usual
    // answer takes two lines there. The frame holds room for both while the
    // model answers, so the fields below it stay where they were.
    tester.view.physicalSize = const Size(412, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    // The test font draws every glyph a full em wide, so this wraps to two
    // lines at this width where the app's font wraps a longer answer.
    model.answer = 'Teeth cleaned and checked';
    final hold = Completer<void>();
    model.holdAnswer = hold;
    await mount(tester, await insertCapture(title: 'passport'));
    await _settle(tester);
    final thinking = tester
        .getSize(find.byKey(const Key('outcome_suggestion')))
        .height;

    hold.complete();
    await _settle(tester);
    final offered = tester
        .getSize(find.byKey(const Key('outcome_suggestion')))
        .height;

    final style = Theme.of(
      tester.element(find.byType(OutcomeSuggestionRow)),
    ).textTheme.bodyMedium;
    final oneLine = TextPainter(
      text: TextSpan(text: 'x', style: style),
      textDirection: TextDirection.ltr,
    )..layout();
    addTearDown(oneLine.dispose);
    expect(
      tester.getSize(find.text('Teeth cleaned and checked')).height,
      oneLine.height * 2,
      reason: 'the premise: the answer takes two lines',
    );
    expect(offered, thinking);
  });

  testWidgets('a long suggestion is shown whole, not cut short',
      (tester) async {
    // The clean-up takes an answer of up to 120 characters, which beside the
    // buttons on a narrow phone wraps to several lines. The frame grows to
    // hold all of it: a suggestion nobody can read is one nobody can accept.
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    const long =
        'Teeth cleaned and checked for the year, with the appointment booked '
        'and the old filling replaced by my dentist';
    expect(long.length, lessThanOrEqualTo(120),
        reason: 'the clean-up takes an answer this long');
    model.answer = long;
    final hold = Completer<void>();
    model.holdAnswer = hold;
    await mount(tester, await insertCapture());
    await _settle(tester);
    final thinking = tester
        .getSize(find.byKey(const Key('outcome_suggestion')))
        .height;

    hold.complete();
    await _settle(tester);

    expect(find.text(long), findsOneWidget);
    final text = tester.widget<Text>(find.text(long));
    expect(text.maxLines, isNull, reason: 'the suggestion is never cut short');
    expect(text.overflow, isNull, reason: 'the suggestion is never cut short');
    final offered = tester
        .getSize(find.byKey(const Key('outcome_suggestion')))
        .height;
    expect(offered, greaterThan(thinking),
        reason: 'the frame grows for a long answer instead of clipping it');
  });

  testWidgets('Use puts the text in the field and takes the row away',
      (tester) async {
    await mount(tester, await insertCapture());
    await _settle(tester);

    await tester.tap(find.byKey(const Key('outcome_suggestion_use')));
    await _settle(tester);

    expect(fieldText(tester), _suggestion);
    expect(find.byKey(const Key('outcome_suggestion')), findsNothing);
  });

  testWidgets('dismiss takes the row away and leaves the field alone',
      (tester) async {
    await mount(tester, await insertCapture());
    await _settle(tester);

    await tester.tap(find.byKey(const Key('outcome_suggestion_dismiss')));
    await _settle(tester);

    expect(fieldText(tester), '');
    expect(find.byKey(const Key('outcome_suggestion')), findsNothing);
  });

  testWidgets('a host that sets nothing keeps the suggestion on screen',
      (tester) async {
    await mount(tester, await insertCapture(), useSetsTheText: false);
    await _settle(tester);

    await tester.tap(find.byKey(const Key('outcome_suggestion_use')));
    await _settle(tester);

    expect(fieldText(tester), '');
    expect(find.byKey(const Key('outcome_suggestion')), findsOneWidget);
    expect(find.text(_suggestion), findsOneWidget);
  });

  testWidgets('enabled: false blocks both buttons', (tester) async {
    await mount(tester, await insertCapture(), enabled: false);
    await _settle(tester);

    await tester.tap(find.byKey(const Key('outcome_suggestion_use')));
    await _settle(tester);
    await tester.tap(find.byKey(const Key('outcome_suggestion_dismiss')));
    await _settle(tester);

    expect(fieldText(tester), '');
    expect(find.byKey(const Key('outcome_suggestion')), findsOneWidget);
    expect(find.text(_suggestion), findsOneWidget);
  });

  testWidgets('a new Capture text asks the model again', (tester) async {
    await mount(tester, await insertCapture());
    await _settle(tester);
    expect(model.prompts, hasLength(1));

    await mount(tester, await insertCapture(id: 'c2', title: 'passport'));
    await _settle(tester);

    expect(model.prompts, hasLength(2));
    expect(model.prompts.last, contains('Note: passport'));
  });
}

/// The Outcome field and the row under it, as a clarify screen has them.
class _Host extends StatefulWidget {
  const _Host({
    required this.capture,
    required this.enabled,
    required this.useSetsTheText,
  });

  final Capture capture;
  final bool enabled;
  final bool useSetsTheText;

  @override
  State<_Host> createState() => _HostState();
}

class _HostState extends State<_Host> {
  final TextEditingController _field = TextEditingController();

  @override
  void dispose() {
    _field.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Column(
    children: [
      TextField(
        key: const Key('outcome_field'),
        controller: _field,
        onChanged: (_) => setState(() {}),
      ),
      OutcomeSuggestionRow(
        capture: widget.capture,
        draftUntouched: _field.text.isEmpty,
        enabled: widget.enabled,
        onUse: (text) {
          if (!widget.useSetsTheText) return false;
          _field.text = text;
          _field.selection = TextSelection.collapsed(offset: text.length);
          setState(() {});
          return true;
        },
      ),
    ],
  );
}
