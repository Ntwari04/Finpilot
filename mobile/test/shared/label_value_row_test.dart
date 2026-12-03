import 'package:finpilot/shared/widgets/label_value_row.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
    'long label and value wrap at a large text size without overflow',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(
              size: Size(360, 640),
              textScaler: TextScaler.linear(2.0),
            ),
            child: const Scaffold(
              body: Padding(
                padding: EdgeInsets.all(16),
                child: LabelValueRow(
                  children: [
                    Text('Spent more than received this month'),
                    Text('RWF 129,000,000'),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
      expect(find.text('RWF 129,000,000'), findsOneWidget);
    },
  );
}
