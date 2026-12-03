import 'package:bridge_mobile/app.dart';
import 'package:bridge_mobile/ui/navigation/app_navigation.dart';
import 'package:bridge_mobile/viewmodels/bridge_view_model.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:integration_test/integration_test.dart';

import '../test/support/fake_repository.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const hardwareKeyboard = bool.fromEnvironment('PARITY_HARDWARE_KEYBOARD');

  testWidgets(
    'iOS native navigation stays still during refresh and across connected tabs',
    (tester) async {
      final repository = FakeRepository();
      final model = BridgeViewModel(repository);
      await model.initialize();
      model.setAppearance(theme: 'dark', locale: 'zh');
      try {
        await tester.pumpWidget(
          BridgeApp(repository: repository, viewModel: model),
        );
        await tester.pumpAndSettle();
        final bar = find.byType(BridgeTabBar);
        final retainedNative = find.descendant(
          of: find.byType(BridgeTabBar, skipOffstage: false),
          matching: find.byType(UiKitView, skipOffstage: false),
          skipOffstage: false,
        );
        final native = find.descendant(
          of: bar,
          matching: find.byType(UiKitView),
        );
        expect(native, findsOneWidget);
        final nativeState = tester.state(native);
        final barRect = tester.getRect(bar);
        final theme = tester
            .state<ImplicitlyAnimatedWidgetState<AnimatedTheme>>(
              find.byType(AnimatedTheme).first,
            );
        final measurements = <String, Object>{};
        for (final brightness in ['dark', 'light']) {
          model.setAppearance(theme: brightness);
          await tester.pumpAndSettle();
          await tester.pump(const Duration(milliseconds: 400));
          final styleNative = tester.state(native);
          image.Image? settledBaseline;
          for (final refresh in [false, true]) {
            final phase = refresh ? 'refresh' : 'idle';
            image.Image? previous = refresh ? settledBaseline : null;
            final samples = <Map<String, num>>[];
            for (var sample = 0; sample < 4; sample++) {
              for (var tick = 0; tick < 8; tick++) {
                if (refresh) model.dismissError();
                await tester.pump();
                expect(theme.animation.status.isAnimating, isFalse);
                expect(tester.state(native), same(styleNative));
                await tester.pump(const Duration(milliseconds: 50));
              }
              final frame = image.decodePng(
                Uint8List.fromList(
                  await binding.takeScreenshot(
                    'navigation-$brightness-$phase-$sample',
                  ),
                ),
              )!;
              if (previous != null) {
                final scale =
                    frame.width /
                    (tester.view.physicalSize.width /
                        tester.view.devicePixelRatio);
                final difference = _difference(previous, frame, barRect, scale);
                samples.add(difference);
                expect(
                  difference['maximum'],
                  0,
                  reason:
                      'settled native navigation must not change during $phase',
                );
              }
              previous = frame;
            }
            if (!refresh) settledBaseline = previous;
            measurements['$brightness-$phase'] = samples;
            debugPrint('NAVIGATION_STABILITY $brightness $phase: $samples');
          }
        }
        binding.reportData!['navigationStability'] = measurements;
        // The explicit theme switch above is allowed to replace the native style.
        expect(tester.state(native), isNot(same(nativeState)));
        final stableNativeState = tester.state(native);
        await model.selectComputer(computerA);
        await tester.pumpAndSettle();
        expect(tester.state(native), same(stableNativeState));
        expect(tester.getRect(bar), barRect);
        await model.openSession(sessionA);
        await tester.pumpAndSettle();
        expect(bar, findsNothing);
        expect(tester.state(retainedNative), same(stableNativeState));
        await binding.takeScreenshot('navigation-detail-hidden');
        final input = find.byKey(const Key('composer'));
        await tester.tap(input);
        await tester.pumpAndSettle();
        await SystemChannels.textInput.invokeMethod<void>('TextInput.show');
        for (var frame = 0; frame < 40; frame++) {
          if (View.of(tester.element(input)).viewInsets.bottom > 0) break;
          await tester.pump(const Duration(milliseconds: 100));
        }
        binding.reportData!['keyboard'] = {
          'focused': tester.widget<TextField>(input).focusNode?.hasFocus,
          'bottomInset': View.of(tester.element(input)).viewInsets.bottom,
          'lifecycle': binding.lifecycleState?.name,
          'mode': hardwareKeyboard ? 'hardware' : 'software',
          'softwareKeyboardVerified': !hardwareKeyboard,
        };
        expect(
          View.of(tester.element(input)).viewInsets.bottom,
          hardwareKeyboard ? equals(0) : greaterThan(0),
          reason: hardwareKeyboard
              ? 'This run explicitly uses the simulator hardware keyboard.'
              : 'The software keyboard must be visibly open.',
        );
        expect(tester.widget<TextField>(input).focusNode!.hasFocus, isTrue);
        await tester.enterText(input, '原始草稿不能丢失');
        final controller = tester.widget<TextField>(input).controller!;
        controller.selection = const TextSelection.collapsed(offset: 3);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('tab-chats')).hitTestable(),
          findsNothing,
        );
        await binding.takeScreenshot(
          hardwareKeyboard
              ? 'navigation-hardware-keyboard-input'
              : 'navigation-keyboard-open',
        );
        FocusManager.instance.primaryFocus?.unfocus();
        await tester.pumpAndSettle();
        expect(bar, findsNothing);
        expect(find.byKey(const Key('bridge-mobile-menu')), findsNothing);
        expect(controller.text, '原始草稿不能丢失');
        expect(controller.selection.baseOffset, 3);
        await binding.takeScreenshot('navigation-connected-chat');
        final preferences = model.composerPreferences.toJson();
        await SystemChrome.setPreferredOrientations([
          DeviceOrientation.landscapeLeft,
        ]);
        for (var frame = 0; frame < 30; frame++) {
          await tester.pump(const Duration(milliseconds: 100));
          if (tester.view.physicalSize.width >
              tester.view.physicalSize.height) {
            break;
          }
        }
        await tester.pumpAndSettle();
        expect(
          tester.view.physicalSize.width,
          greaterThan(tester.view.physicalSize.height),
        );
        expect(
          find.byKey(const ValueKey('tab-chats')).hitTestable(),
          findsNothing,
        );
        expect(
          tester.getSize(find.byKey(const Key('chat-transcript'))).height,
          greaterThan(60),
        );
        expect(controller.text, '原始草稿不能丢失');
        expect(controller.selection.baseOffset, 3);
        expect(model.composerPreferences.toJson(), preferences);
        expect(tester.state(retainedNative), same(stableNativeState));
        await binding.takeScreenshot('navigation-landscape-chat');
        await model.backToSessions();
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('tab-chats')).hitTestable(),
          findsOneWidget,
        );
        expect(tester.state(native), same(stableNativeState));
        expect(
          (await repository.draft(sessionA, 'account-a')).text,
          '原始草稿不能丢失',
        );
        await binding.takeScreenshot('navigation-landscape-list');
        for (final tab in ['settings', 'computers', 'chats']) {
          await tester.tap(find.byKey(ValueKey('tab-$tab')));
          await tester.pumpAndSettle();
          expect(model.selected, isNull);
          expect(tester.state(retainedNative), same(stableNativeState));
          expect(bar, findsOneWidget);
        }
        await model.openSession(sessionA);
        await tester.pumpAndSettle();
        expect(bar, findsNothing);
        expect(model.draftText, '原始草稿不能丢失');
        expect(repository.sends + repository.stops + repository.creates, 0);
        expect(tester.takeException(), isNull);
      } finally {
        await SystemChrome.setPreferredOrientations([]);
        await tester.pump(const Duration(milliseconds: 150));
        await SystemChrome.setPreferredOrientations([
          DeviceOrientation.portraitUp,
        ]);
        for (var frame = 0; frame < 30; frame++) {
          await tester.pump(const Duration(milliseconds: 100));
          if (tester.view.physicalSize.height >
              tester.view.physicalSize.width) {
            break;
          }
        }
        await SystemChrome.setPreferredOrientations([]);
        await tester.pumpWidget(const SizedBox.shrink());
        model.dispose();
        await tester.pump();
      }
    },
  );
}

Map<String, num> _difference(
  image.Image before,
  image.Image after,
  Rect rect,
  double scale,
) {
  var sum = 0.0, maximum = 0.0;
  var channels = 0, changedOverFour = 0;
  for (
    var y = (rect.top * scale).ceil();
    y < (rect.bottom * scale).floor();
    y++
  ) {
    for (
      var x = (rect.left * scale).ceil();
      x < (rect.right * scale).floor();
      x++
    ) {
      final a = before.getPixel(x, y), b = after.getPixel(x, y);
      for (final value in [
        (a.r - b.r).abs(),
        (a.g - b.g).abs(),
        (a.b - b.b).abs(),
      ]) {
        sum += value;
        if (value > maximum) maximum = value.toDouble();
        if (value > 4) changedOverFour++;
        channels++;
      }
    }
  }
  return {
    'mean': sum / channels,
    'maximum': maximum,
    'overFourRatio': changedOverFour / channels,
  };
}
