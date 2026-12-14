import 'package:bridge_mobile/app.dart';
import 'package:bridge_mobile/ui/business/history_transfer.dart';
import 'package:bridge_mobile/ui/design/viewport_panel_anchor.dart';
import 'package:bridge_mobile/ui/navigation/app_navigation.dart';
import 'package:bridge_mobile/viewmodels/bridge_view_model.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_repository.dart';
import 'support/mobile_parity_fixture.dart';

void main() {
  testWidgets('transfer avoids primary navigation and the composer', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetViewInsets);
    final repository = MobileParityArchiveRepository()
      ..showArchive = true
      ..transferState = 'paused';
    final model = BridgeViewModel(repository);
    await model.initialize();
    await model.selectComputer(computerA);
    await tester.pumpWidget(
      BridgeApp(repository: repository, viewModel: model),
    );
    await tester.pumpAndSettle();
    model.revealArchivePanel();
    await tester.pumpAndSettle();
    final card = find.byKey(const Key('history-transfer-card'));
    final composer = find.byType(ViewportPanelAnchor);
    final navigation = find.byType(BridgeTabBar);
    expect(composer, findsNothing);
    expect(
      tester.getRect(card).bottom,
      closeTo(tester.getRect(navigation).top - 12, .01),
    );
    await model.openSession(sessionA);
    await tester.pumpAndSettle();
    final panelState = tester.state(find.byType(HistoryTransferPanel));
    expect(
      tester.getRect(card).bottom,
      closeTo(tester.getRect(composer).top - 10, .01),
    );

    // A short visual viewport compacts the card before it can cover the input.
    final expandedHeight = tester.getSize(card).height;
    final partialKeyboard = tester.getRect(composer).top - expandedHeight + 25;
    for (final inset in [partialKeyboard, 440.0]) {
      tester.view.viewInsets = FakeViewPadding(bottom: inset);
      await tester.pumpAndSettle();
      expect(tester.getSize(card).height, lessThan(60));
      expect(
        tester.getRect(card).bottom,
        lessThanOrEqualTo(tester.getRect(composer).top - 9.9),
      );
    }
    tester.view.resetViewInsets();
    await tester.pumpAndSettle();
    expect(tester.getSize(card).height, closeTo(expandedHeight, .01));
    expect(
      tester.getRect(card).bottom,
      closeTo(tester.getRect(composer).top - 10, .01),
    );
    tester.view.physicalSize = const Size(844, 390);
    await tester.pumpAndSettle();
    expect(tester.getSize(card).height, greaterThan(150));
    expect(tester.getRect(card).top, greaterThanOrEqualTo(8));
    expect(tester.getRect(card).bottom, lessThanOrEqualTo(382));
    expect(tester.takeException(), isNull);

    // Dragging can cover the composer and still receives taps outside the transcript.
    await tester.drag(
      find.byKey(const Key('history-transfer-drag')),
      const Offset(-80, 260),
    );
    await tester.pumpAndSettle();
    expect(tester.getRect(card).bottom, closeTo(382, .01));
    await tester.tap(find.byTooltip('Collapse download panel'));
    await tester.pumpAndSettle();
    expect(tester.getSize(card).height, lessThan(60));
    model.backToSessions();
    await tester.pumpAndSettle();
    expect(
      identical(tester.state(find.byType(HistoryTransferPanel)), panelState),
      isTrue,
    );
    expect(tester.getSize(card).height, lessThan(60));
    await model.openSession(sessionA);
    await tester.pumpAndSettle();
    expect(
      identical(tester.state(find.byType(HistoryTransferPanel)), panelState),
      isTrue,
    );
    expect(repository.transferControls, isEmpty);
    expect(repository.sends, 0);
    await tester.pumpWidget(const SizedBox.shrink());
    model.dispose();
    await tester.pump();
  });
}
