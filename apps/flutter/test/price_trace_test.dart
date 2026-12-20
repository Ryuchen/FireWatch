import 'package:firewatch/main.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('price inspector snaps to real samples including both endpoints',
      (tester) async {
    await tester.pumpWidget(const MaterialApp(
        home: Center(
            child: SizedBox(
                width: 300,
                height: 66,
                child:
                    PriceTrace(values: [0, 1.25, 8.75], color: Colors.blue)))));
    final box = tester.getRect(find.byType(PriceTrace));
    for (final (x, label) in [(1, '0.0'), (150, '1.25'), (299, '8.75')]) {
      await tester.tapAt(box.topLeft + Offset(x.toDouble(), 30));
      await tester.pump();
      expect(find.text(label), findsOneWidget);
    }
  });
}
