import 'dart:async';

import 'package:bridge_mobile/ui/business/appearance_color_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const channel = MethodChannel('dev.waken.bridge_mobile/appearance_color');
  testWidgets(
    'iOS colors update live and ignore malformed and late callbacks',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final reply = Completer<String>();
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) {
        expect(call.method, 'choose');
        expect(call.arguments, {'color': '#4664ed'});
        return reply.future;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final colors = <String>[];
      late BuildContext routeContext;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) {
              routeContext = context;
              return const SizedBox.shrink();
            },
          ),
        ),
      );
      final picker = chooseAppearanceColor(
        routeContext,
        const Color(0xff4664ed),
        colors.add,
      );
      await tester.pump();
      Future<void> change(String color) => messenger.handlePlatformMessage(
        channel.name,
        const StandardMethodCodec().encodeMethodCall(
          MethodCall('changed', color),
        ),
        (_) {},
      );
      await change('#24836b');
      expect(colors, ['#24836b']);
      await change('#000000ff');
      expect(colors, ['#24836b']);
      await tester.pumpWidget(const SizedBox.shrink());
      await change('#ffffff');
      reply.complete('#000000');
      await picker;
      expect(colors, ['#24836b']);
      debugDefaultTargetPlatformOverride = null;
    },
  );

  testWidgets(
    'Flutter color form applies valid RGB immediately and retains it on close',
    (tester) async {
      final colors = <String>[];
      late BuildContext routeContext;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) {
              routeContext = context;
              return const SizedBox.shrink();
            },
          ),
        ),
      );
      final picker = chooseAppearanceColor(
        routeContext,
        const Color(0xff4664ed),
        colors.add,
      );
      await tester.pumpAndSettle();
      final input = find.byKey(const Key('appearance-color-hex'));
      await tester.enterText(input, '#24836b');
      expect(colors.last, '#24836b');
      await tester.enterText(input, '#broken');
      expect(colors, ['#24836b']);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await picker;
      expect(colors, ['#24836b']);
    },
  );
}
