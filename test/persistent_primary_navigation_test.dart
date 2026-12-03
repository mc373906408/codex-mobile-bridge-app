import 'package:bridge_mobile/app.dart';
import 'package:bridge_mobile/ui/navigation/app_navigation.dart';
import 'package:bridge_mobile/viewmodels/bridge_view_model.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_repository.dart';

void main() {
  for (final scale in [1.0, 3.1176470588235294]) {
    testWidgets(
      'lists retain navigation and details hide it without resetting state at scale $scale',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1;
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final repository = FakeRepository()
          ..onSnapshot = (session) async => snapshotFor(
            session,
            messages: [
              for (var i = 0; i < 40; i++)
                message(
                  'message-$i',
                  'Long conversation paragraph $i with enough context to preserve reading position.',
                ),
            ],
          );
        final model = BridgeViewModel(repository);
        await model.initialize();
        model.setAppearance(theme: 'dark');
        try {
          await tester.pumpWidget(
            BridgeApp(repository: repository, viewModel: model),
          );
          await tester.pumpAndSettle();
          final retainedBar = find.byType(BridgeTabBar, skipOffstage: false);
          final barState = tester.element(retainedBar);
          final originalBar = tester.getRect(find.byType(BridgeTabBar));
          await model.selectComputer(computerA);
          await tester.pumpAndSettle();
          expect(tester.element(retainedBar), same(barState));
          expect(tester.getRect(find.byType(BridgeTabBar)), originalBar);
          expect(
            find.byKey(const ValueKey('tab-chats')).hitTestable(),
            findsOneWidget,
          );
          await model.openSession(sessionA);
          await tester.pumpAndSettle();
          expect(find.byType(BridgeTabBar), findsNothing);
          expect(tester.element(retainedBar), same(barState));
          final composer = find.byKey(const Key('composer'));
          await tester.enterText(composer, 'Preserve this unfinished draft');
          final field = tester.widget<TextField>(composer);
          field.controller!.selection = const TextSelection.collapsed(
            offset: 8,
          );
          FocusManager.instance.primaryFocus?.unfocus();
          await tester.pumpAndSettle();
          final editorState = tester.state(find.byType(EditableText).last);
          final transcript = find.byKey(const Key('chat-transcript'));
          final scroll = tester.state<ScrollableState>(
            find
                .descendant(of: transcript, matching: find.byType(Scrollable))
                .first,
          );
          final position = scroll.position;
          position.jumpTo(
            (position.minScrollExtent + position.maxScrollExtent) / 2,
          );
          await tester.pumpAndSettle();
          final offset = scroll.position.pixels;
          final connects = repository.connects;
          expect(find.byKey(const Key('bridge-mobile-menu')), findsNothing);
          expect(
            tester.state(find.byType(EditableText).last),
            same(editorState),
          );
          expect(field.controller!.selection.baseOffset, 8);
          expect(
            tester.state<ScrollableState>(
              find
                  .descendant(of: transcript, matching: find.byType(Scrollable))
                  .first,
            ),
            same(scroll),
          );
          expect(scroll.position.pixels, closeTo(offset, .01));
          tester.view.viewInsets = const FakeViewPadding(bottom: 280);
          await tester.pumpAndSettle();
          expect(
            find.byKey(const ValueKey('tab-chats')).hitTestable(),
            findsNothing,
          );
          expect(tester.getRect(composer).bottom, lessThanOrEqualTo(844 - 280));
          tester.view.resetViewInsets();
          await tester.pumpAndSettle();
          expect(find.byType(BridgeTabBar), findsNothing);
          final preferences = model.composerPreferences.toJson();
          tester.view.physicalSize = const Size(844, 390);
          await tester.pumpAndSettle();
          expect(tester.getSize(transcript).height, greaterThanOrEqualTo(70));
          expect(find.byKey(const ValueKey('composer-top')), findsOneWidget);
          expect(find.byKey(const ValueKey('composer-panel')), findsOneWidget);
          expect(
            tester.state(find.byType(EditableText).last),
            same(editorState),
          );
          expect(field.controller!.text, 'Preserve this unfinished draft');
          expect(field.controller!.selection.baseOffset, 8);
          expect(model.composerPreferences.toJson(), preferences);
          tester.view.physicalSize = const Size(390, 844);
          await tester.pumpAndSettle();
          expect(find.byKey(const ValueKey('composer-top')), findsOneWidget);
          expect(find.byType(BridgeTabBar), findsNothing);
          expect(model.composerPreferences.toJson(), preferences);
          await tester.runAsync(model.backToSessions);
          await tester.pumpAndSettle();
          expect(tester.element(retainedBar), same(barState));
          expect(tester.getRect(find.byType(BridgeTabBar)), originalBar);
          for (final tab in ['settings', 'computers', 'chats']) {
            await tester.tap(find.byKey(ValueKey('tab-$tab')));
            await tester.pumpAndSettle();
            expect(model.selected, isNull);
            expect(tester.element(retainedBar), same(barState));
            expect(tester.getRect(find.byType(BridgeTabBar)), originalBar);
            expect(repository.connects, connects);
          }
          await model.openSession(sessionA);
          await tester.pumpAndSettle();
          expect(find.byType(BridgeTabBar), findsNothing);
          expect(model.draftText, 'Preserve this unfinished draft');
          expect(repository.sends + repository.stops + repository.creates, 0);
          expect(tester.takeException(), isNull);
        } finally {
          tester.view.resetViewInsets();
          await tester.pumpWidget(const SizedBox.shrink());
          model.dispose();
          await tester.pump();
        }
      },
    );
  }
}
