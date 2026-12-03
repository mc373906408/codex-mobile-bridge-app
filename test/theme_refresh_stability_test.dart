import 'package:bridge_mobile/app.dart';
import 'package:bridge_mobile/ui/navigation/app_navigation.dart';
import 'package:bridge_mobile/viewmodels/bridge_view_model.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_repository.dart';

void main() {
  testWidgets(
    'background notifications do not animate the theme or recreate native glass',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final created = <Map<Object?, Object?>>[];
      final disposed = <int>[];
      const accessibility = MethodChannel(
        'dev.waken.bridge_mobile/accessibility',
      );
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        accessibility,
        (call) async => call.method == 'supportsLiquidGlass',
      );
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform_views,
        (call) async {
          if (call.method == 'create') {
            final arguments = call.arguments as Map;
            final bytes = arguments['params'] as Uint8List;
            final parameters = const StandardMessageCodec().decodeMessage(
              ByteData.sublistView(bytes),
            ) as Map;
            created.add({'id': arguments['id'], ...parameters});
          } else if (call.method == 'dispose') {
            disposed.add(call.arguments as int);
          }
          return null;
        },
      );
      addTearDown(() {
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          accessibility,
          null,
        );
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform_views,
          null,
        );
      });
      final repository = FakeRepository();
      final model = BridgeViewModel(repository);
      await model.initialize();
      model.setAppearance(theme: 'dark');
      try {
        await tester.pumpWidget(
          BridgeApp(repository: repository, viewModel: model),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('tab-computers')), findsOneWidget);
        expect(find.byType(UiKitView), findsWidgets);
        final theme = tester
            .state<ImplicitlyAnimatedWidgetState<AnimatedTheme>>(
              find.byType(AnimatedTheme).first,
            );
        final originalCreates = created.length;
        final originalDisposes = disposed.length;
        final animations = <int>[];
        for (var tick = 0; tick < 12; tick++) {
          model.dismissError(); // A no-op business update, as with an unchanged inbox refresh.
          await tester.pump();
          if (theme.animation.status.isAnimating) animations.add(tick);
          await tester.pump(const Duration(milliseconds: 16));
        }
        debugPrint(
          'STABILITY animations=$animations glassCreates=${created.length - originalCreates} glassDisposes=${disposed.length - originalDisposes}',
        );
        expect(
          animations,
          isEmpty,
          reason: 'An unchanged appearance must not start another AnimatedTheme transition.',
        );
        expect(created.length, originalCreates);
        expect(disposed.length, originalDisposes);
        final navGlass = find.descendant(
          of: find.byType(BridgeTabBar),
          matching: find.byType(UiKitView),
        );
        final navState = tester.state(navGlass);
        await model.selectComputer(computerA);
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('tab-chats')), findsOneWidget);
        expect(tester.state(navGlass), same(navState));
        for (final tab in ['settings', 'computers', 'chats']) {
          await tester.tap(find.byKey(ValueKey('tab-$tab')));
          await tester.pumpAndSettle();
          expect(tester.state(navGlass), same(navState));
          expect(theme.animation.status.isAnimating, isFalse);
        }
        final beforeSwitch = created.length;
        model.setAppearance(theme: 'light');
        await tester.pump();
        expect(theme.animation.status.isAnimating, isTrue);
        for (var frame = 0; frame < 20; frame++) {
          await tester.pump(const Duration(milliseconds: 16));
        }
        expect(theme.animation.status.isAnimating, isFalse);
        expect(
          created.length - beforeSwitch,
          1,
          reason: 'The framed UIKit material changes once, not on every interpolated surface color.',
        );
        expect(
          Theme.of(tester.element(find.byType(BridgeTabBar))).brightness,
          Brightness.light,
        );
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        model.dispose();
        await tester.pump();
        debugDefaultTargetPlatformOverride = null;
      }
    },
  );
}
