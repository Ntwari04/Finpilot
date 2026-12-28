import 'package:finpilot/app/keyboard_dismiss.dart';
import 'package:finpilot/app/theme.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Widget _app() => MaterialApp(
  theme: AppTheme.dark(),
  scrollBehavior: const AppScrollBehavior(),
  builder: (context, child) => TapToDismissKeyboard(child: child!),
  home: Builder(
    builder: (context) => Scaffold(
      body: TextButton(
        onPressed: () => Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => const Scaffold(
              body: Column(
                children: [
                  TextField(),
                  Expanded(child: Center(child: Text('Second page'))),
                ],
              ),
            ),
          ),
        ),
        child: const Text('Open'),
      ),
    ),
  ),
);

Future<void> _openSecondPage(WidgetTester tester) async {
  await tester.pumpWidget(_app());
  await tester.tap(find.text('Open'));
  await tester.pumpAndSettle();
}

bool _keyboardUp(WidgetTester tester) => tester.testTextInput.isVisible;

void main() {
  testWidgets(
    'iOS: swiping from the left edge goes back',
    (tester) async {
      await _openSecondPage(tester);

      await tester.dragFrom(const Offset(5, 300), const Offset(600, 0));
      await tester.pumpAndSettle();

      expect(find.text('Second page'), findsNothing);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  testWidgets(
    'iOS: tapping empty space puts the keyboard away',
    (tester) async {
      await _openSecondPage(tester);
      await tester.tap(find.byType(TextField));
      await tester.pumpAndSettle();
      expect(_keyboardUp(tester), isTrue);

      await tester.tap(find.text('Second page'));
      await tester.pumpAndSettle();

      expect(_keyboardUp(tester), isFalse);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  testWidgets(
    'iOS scroll views dismiss the keyboard on drag; Android is unchanged',
    (tester) async {
      await tester.pumpWidget(const SizedBox());
      final context = tester.element(find.byType(SizedBox));

      expect(
        const AppScrollBehavior().getKeyboardDismissBehavior(context),
        defaultTargetPlatform == TargetPlatform.iOS
            ? ScrollViewKeyboardDismissBehavior.onDrag
            : ScrollViewKeyboardDismissBehavior.manual,
      );
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.iOS,
      TargetPlatform.android,
    }),
  );
}
