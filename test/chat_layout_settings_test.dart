import 'package:bridge_mobile/ui/business/activity_message.dart';
import 'package:bridge_mobile/ui/business/appearance_settings.dart';
import 'package:bridge_mobile/viewmodels/bridge_view_model.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_repository.dart';

void main() {
  test(
    'layouts inherit global sizes and normalize invalid or partial settings',
    () {
      const base = ChatAppearance({
        'messageSize': 17,
        'codeSize': 12,
        'density': 'compact',
        'chatLayouts': {
          'narrow': {
            'fontSize': 22,
            'metaSize': 33,
            'density': 'relaxed',
            'actionOrder': ['quote', 'quote', 'other'],
            'hiddenActions': ['fork', 'other'],
            'toolOrder': ['agents', 'files', 'agents'],
            'processHeight': 9,
          },
          'wide': {'bubblePadding': 0, 'actionStyle': 'text'},
        },
      });
      final narrow = base.forWidth(720), wide = base.forWidth(721);
      expect(narrow.fontSize, 22);
      expect(narrow.metaSize, 22);
      expect(narrow.codeSize, 12);
      expect(narrow.bubblePadding, 8);
      expect(narrow.layout.actionOrder, [
        'quote',
        'copy',
        'edit',
        'fork',
        'time',
      ]);
      expect(narrow.layout.hiddenActions, ['fork']);
      expect(narrow.layout.toolOrder, [
        'agents',
        'files',
        'terminal',
        'git',
        'sideChat',
      ]);
      expect(narrow.layout.processHeight, 35);
      expect(narrow.layout.workspaceMode, 'auto');
      expect(wide.layout.workspaceMode, 'pinned');
      expect(wide.layout.actionStyle, 'text');
      expect(wide.fontSize, 17);
      expect(wide.bubblePadding, 0);
      expect(wide.layout.processHeight, 0);
      expect(
        const ChatAppearance({'chatLayouts': 'bad'})
            .forWidth(300)
            .bubblePadding,
        6,
      );
    },
  );

  test('activity sections count Unicode scalars and preserve legacy text', () {
    const sample = '查🙂\n\n输出';
    expect(
      activityParts(sample, {
        'activityInputLength': 2,
        'activityOutputOffset': 4,
      }),
      {'input': '查🙂', 'output': '输出'},
    );
    for (final invalid in [
      <String, dynamic>{},
      {'activityInputLength': 2, 'activityOutputOffset': 1},
      {'activityInputLength': 1, 'activityOutputOffset': 7},
    ]) {
      expect(activityParts(sample, invalid), {'body': sample});
    }
  });

  testWidgets(
    'dragging workspace tools only changes the saved width and preview stays local',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final model = BridgeViewModel(FakeRepository());
      await model.initialize();
      addTearDown(model.dispose);
      await tester.pumpWidget(
        MaterialApp(home: ChatLayoutSettings(model: model)),
      );
      expect(find.text('flutter test'), findsNothing);
      await tester.tap(find.text('Completed in 8s'));
      await tester.pumpAndSettle();
      expect(find.text('flutter test'), findsOneWidget);
      await tester.tap(find.text('Input'));
      await tester.pumpAndSettle();
      expect(find.text('flutter test'), findsNothing);
      await tester.tap(find.text('Workspace'));
      await tester.pumpAndSettle();
      final handle = find.byTooltip('Drag to reorder Files');
      await tester.ensureVisible(find.byTooltip('Drag to reorder Git'));
      await tester.pumpAndSettle();
      expect(handle.hitTestable(), findsOneWidget);
      final start = tester.getCenter(handle);
      final end =
          tester.getCenter(find.byTooltip('Drag to reorder Terminal')) +
          const Offset(0, 20);
      final pointer = await tester.startGesture(start);
      await tester.pump();
      for (var step = 1; step <= 10; step++) {
        await pointer.moveTo(Offset.lerp(start, end, step / 10)!);
        await tester.pump(const Duration(milliseconds: 40));
      }
      await pointer.up();
      await tester.pumpAndSettle();
      expect(
        tester.getTopLeft(find.text('Terminal')).dy,
        lessThan(tester.getTopLeft(find.text('Files')).dy),
      );
      expect(model.presentation['chatLayouts'], isNull);
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      final appearance = ChatAppearance(model.presentation);
      expect(appearance.forWidth(390).layout.toolOrder, [
        'terminal',
        'files',
        'git',
        'sideChat',
        'agents',
      ]);
      expect(appearance.forWidth(900).layout.toolOrder, ChatLayout.tools);
    },
  );

  testWidgets(
    'preview is isolated until save and reset affects only the current width',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final model = BridgeViewModel(FakeRepository());
      await model.initialize();
      addTearDown(model.dispose);
      model.setPresentation('chatLayouts', {
        'wide': {'fontSize': 21},
      });
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => ChatLayoutSettings(model: model),
                  ),
                ),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );
      Future<void> tap(String label) async {
        await tester.tap(find.text(label).last);
        await tester.pumpAndSettle();
      }

      await tap('Open');
      await tap('Message actions');
      await tester.tap(find.byTooltip('Move down Copy'));
      await tester.pumpAndSettle();
      expect(
        ChatAppearance(model.presentation)
            .forWidth(390)
            .layout
            .actionOrder
            .first,
        'copy',
      );
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tap('Open');
      await tap('Text and spacing');
      final slider = find.byKey(const ValueKey('fontSize'));
      await tester.tapAt(tester.getCenter(slider));
      await tester.pumpAndSettle();
      expect(ChatAppearance(model.presentation).forWidth(390).fontSize, 16);
      await tap('Save');
      expect(ChatAppearance(model.presentation).forWidth(390).fontSize, 21);
      await tap('Open');
      await tap('Reset this layout');
      await tap('Save');
      expect(ChatAppearance(model.presentation).forWidth(390).fontSize, 16);
      expect(ChatAppearance(model.presentation).forWidth(800).fontSize, 21);
    },
  );
}
