import 'package:audiosubs_reader/preparation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('Precision stays the default and Hybrid keeps model controls', (
    tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: PreparationScreen()));
    await tester.pumpAndSettle();
    final modes = find.byType(SegmentedButton<String>);
    Set<String> selected() =>
        tester.widget<SegmentedButton<String>>(modes).selected;

    expect(selected(), {'precision'});
    expect(find.textContaining('Speech model'), findsOneWidget);
    await tester.tap(find.text('Fast'));
    await tester.pumpAndSettle();
    expect(selected(), {'fast'});
    expect(find.textContaining('Speech model'), findsNothing);
    await tester.tap(find.text('Hybrid'));
    await tester.pumpAndSettle();
    expect(selected(), {'hybrid'});
    expect(find.textContaining('Existing timings stay fixed'), findsOneWidget);
    expect(find.textContaining('Speech model'), findsOneWidget);
    await tester.tap(find.text('Precision'));
    await tester.pumpAndSettle();
    expect(selected(), {'precision'});
    expect(find.textContaining('Existing timings stay fixed'), findsNothing);
  });
}
