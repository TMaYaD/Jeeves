import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/widgets/outcome_row.dart';
import 'package:jeeves/widgets/project_group_frame.dart';

Widget _host(Widget child) => MaterialApp(home: Scaffold(body: child));

Widget _framed({
  required Widget child,
  bool isInProject = false,
  bool isFirstOfProject = false,
  bool isLastOfProject = false,
  bool showsRule = false,
}) => ProjectGroupFrame(
  isInProject: isInProject,
  isFirstOfProject: isFirstOfProject,
  isLastOfProject: isLastOfProject,
  showsRule: showsRule,
  child: child,
);

Widget _row(String title) => SizedBox(height: 60, child: Text(title));

void main() {
  testWidgets('the line runs from the first row of a Project to its last', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(
        Column(
          children: [
            _framed(
              isInProject: true,
              isFirstOfProject: true,
              child: _row('first'),
            ),
            _framed(isInProject: true, child: _row('middle')),
            _framed(
              isInProject: true,
              isLastOfProject: true,
              child: _row('last'),
            ),
          ],
        ),
      ),
    );

    final lines = find.byKey(projectGroupLineKey);
    expect(lines, findsNWidgets(3));
    final frames = find.byType(ProjectGroupFrame);
    for (final (index, title) in ['first', 'middle', 'last'].indexed) {
      final line = tester.getRect(lines.at(index));
      // Each frame is as wide and as tall as its own row, so the line is
      // measured against the frame it belongs to.
      final frame = tester.getRect(frames.at(index));
      expect(find.text(title), findsOneWidget);
      expect(line.left, moreOrLessEquals(frame.left + 6));
      expect(line.width, moreOrLessEquals(2));
      // The line stops short of the first row's top and of the last row's
      // bottom, and covers everything between.
      expect(line.top, moreOrLessEquals(frame.top + (index == 0 ? 14 : 0)));
      expect(
        line.bottom,
        moreOrLessEquals(frame.bottom - (index == 2 ? 14 : 0)),
      );
      expect(
        tester.widget<ColoredBox>(lines.at(index)).color,
        const Color(0xFFA9B2C0),
      );
    }
  });

  testWidgets('a Project of one row, and a row in none, have no line', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(
        Column(
          children: [
            _framed(
              isInProject: true,
              isFirstOfProject: true,
              isLastOfProject: true,
              child: _row('only'),
            ),
            _framed(child: _row('no project')),
          ],
        ),
      ),
    );

    expect(find.byKey(projectGroupLineKey), findsNothing);
  });

  testWidgets('the rule stands above the first Outcome with no Project', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(
        Column(
          children: [
            _framed(child: _row('in a project')),
            _framed(showsRule: true, child: _row('no project')),
          ],
        ),
      ),
    );

    final rule = find.byKey(projectGroupRuleKey);
    expect(rule, findsOneWidget);
    final ruleRect = tester.getRect(rule);
    final frame = tester.getRect(find.byType(ProjectGroupFrame).last);
    final row = tester.getRect(find.text('no project'));
    expect(ruleRect.height, moreOrLessEquals(1));
    expect(ruleRect.left, moreOrLessEquals(frame.left + 16));
    expect(ruleRect.right, moreOrLessEquals(frame.right - 16));
    expect(ruleRect.bottom, moreOrLessEquals(row.top - 6));
    expect(
      tester.widget<ColoredBox>(rule).color,
      const Color(0xFFE5E7EB),
    );
  });

  testWidgets('a row without a rule above it has none', (tester) async {
    await tester.pumpWidget(_host(_framed(child: _row('no project'))));

    expect(find.byKey(projectGroupRuleKey), findsNothing);
  });

  testWidgets('a tap on the line still reaches the row', (tester) async {
    var taps = 0;
    await tester.pumpWidget(
      _host(
        _framed(
          isInProject: true,
          child: OutcomeRow(
            title: 'Pack',
            priority: null,
            onTap: () => taps++,
          ),
        ),
      ),
    );

    await tester.tap(find.byKey(projectGroupLineKey));
    expect(taps, 1);
  });

  testWidgets("the Project's icon stands clear of the line", (tester) async {
    await tester.pumpWidget(
      _host(
        Column(
          children: [
            _framed(
              isInProject: true,
              isFirstOfProject: true,
              child: OutcomeRow(
                title: 'Pack',
                priority: null,
                projectName: 'Move house',
              ),
            ),
            _framed(
              isInProject: true,
              isLastOfProject: true,
              child: OutcomeRow(title: 'Book the van', priority: null),
            ),
          ],
        ),
      ),
    );

    final icon = tester.getRect(find.byIcon(Icons.account_tree_outlined));
    final line = tester.getRect(find.byKey(projectGroupLineKey).first);
    // The line stands in the row's own margin and the icon stands with the
    // title, so the two never meet.
    expect(line.overlaps(icon), isFalse);
    expect(icon.left, greaterThanOrEqualTo(line.right));
  });

  testWidgets('a long Project name wraps at 320 dp with text at 130%', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(
        MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(1.3)),
          child: SizedBox(
            width: 320,
            child: _framed(
              isInProject: true,
              isFirstOfProject: true,
              isLastOfProject: true,
              child: OutcomeRow(
                title: 'Pack',
                priority: null,
                projectName: 'Reorganise the whole garage ${'and the loft ' * 5}',
              ),
            ),
          ),
        ),
      ),
    );

    expect(tester.takeException(), isNull);
    final name = find.textContaining('Reorganise the whole garage');
    expect(name, findsOneWidget);
    final nameRect = tester.getRect(name);
    final row = tester.getRect(find.byType(OutcomeRow));
    // Wrapped onto more than one line, and nothing sticks out of the row.
    expect(nameRect.height, greaterThan(24));
    expect(nameRect.right, lessThanOrEqualTo(row.right));
    expect(nameRect.left, greaterThanOrEqualTo(row.left));
  });
}
