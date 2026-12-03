import 'package:bridge_mobile/ui/business/appearance_settings.dart';
import 'package:bridge_mobile/ui/business/message_content.dart';
import 'package:bridge_mobile/ui/design/shared_typography.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('switching shared typography preserves the navigator and input', (
    tester,
  ) async {
    tester.platformDispatcher.textScaleFactorTestValue = 3.117647;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final enabled = ValueNotifier(true);
    addTearDown(enabled.dispose);
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigator,
        builder: (context, child) => ValueListenableBuilder(
          valueListenable: enabled,
          builder: (context, shared, _) =>
              BridgeSharedTypography(enabled: shared, child: child!),
        ),
        home: const Scaffold(body: TextField()),
      ),
    );
    await tester.enterText(find.byType(TextField), 'Keep the native draft');
    final originalNavigator = navigator.currentState;
    final originalEditor = tester.state<EditableTextState>(
      find.byType(EditableText),
    );
    for (final shared in [false, true]) {
      enabled.value = shared;
      await tester.pumpAndSettle();
      expect(navigator.currentState, same(originalNavigator));
      expect(tester.state(find.byType(EditableText)), same(originalEditor));
      expect(find.text('Keep the native draft'), findsOneWidget);
      expect(
        MediaQuery.textScalerOf(tester.element(find.byType(TextField)))
            .scale(1),
        closeTo(shared ? 1 : 3.117647, .000001),
      );
      final style = Theme.of(tester.element(find.byType(TextField)))
          .textTheme
          .bodyMedium!;
      expect(style.letterSpacing, shared ? 0 : greaterThan(0));
    }
  });

  testWidgets(
    'native navigation keeps its scaler and typography inside shared pages',
    (tester) async {
      tester.platformDispatcher.textScaleFactorTestValue = 1.6;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final enabled = ValueNotifier(true);
      addTearDown(enabled.dispose);
      double? nativeScale, chatScale;
      TextStyle? nativeStyle;
      await tester.pumpWidget(
        MaterialApp(
          home: ValueListenableBuilder(
            valueListenable: enabled,
            builder: (context, shared, _) => BridgeSharedTypography(
              enabled: shared,
              child: Builder(
                builder: (context) {
                  chatScale = MediaQuery.textScalerOf(context).scale(1);
                  return BridgeSharedTypography.native(
                    context,
                    child: Builder(
                      builder: (context) {
                        nativeScale = MediaQuery.textScalerOf(context).scale(1);
                        nativeStyle = Theme.of(context).textTheme.bodyMedium;
                        return const Text('Navigation');
                      },
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      );
      final before = nativeStyle;
      for (final shared in [true, false, true]) {
        enabled.value = shared;
        await tester.pumpAndSettle();
        expect(nativeScale, 1.6);
        expect(nativeStyle, before);
        expect(chatScale, shared ? 1 : 1.6);
      }
    },
  );

  testWidgets(
    'shared CSS typography crosses dialogs and retains explicit reading sizes',
    (tester) async {
      tester.platformDispatcher.textScaleFactorTestValue = 3.117647;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      double? nativeScale, sharedScale, dialogScale;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Column(
              children: [
                Builder(
                  builder: (context) {
                    nativeScale = MediaQuery.textScalerOf(context).scale(1);
                    return const Text('Native-only screen');
                  },
                ),
                BridgeSharedTypography(
                  child: ChatAppearanceScope(
                    appearance: const ChatAppearance({'messageSize': 24}),
                    child: Builder(
                      builder: (context) {
                        sharedScale = MediaQuery.textScalerOf(context).scale(1);
                        return Column(
                          children: [
                            const RichMessageText(text: 'Reading size'),
                            TextButton(
                              onPressed: () => showDialog<void>(
                                context: context,
                                builder: (context) {
                                  dialogScale = MediaQuery.textScalerOf(context)
                                      .scale(1);
                                  return const Dialog(
                                    child: Text('Shared dialog'),
                                  );
                                },
                              ),
                              child: const Text('Open'),
                            ),
                          ],
                        );
                      },
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(nativeScale, closeTo(3.117647, .000001));
      expect(sharedScale, 1);
      expect(
        tester.getSize(find.text('Reading size')).height,
        closeTo(43.2, 1),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      expect(dialogScale, 1);
      expect(tester.takeException(), isNull);
    },
  );
}
