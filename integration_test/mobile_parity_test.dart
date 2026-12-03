import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bridge_mobile/app.dart';
import 'package:bridge_mobile/data/bridge_repository.dart';
import 'package:bridge_mobile/data/composer_preferences.dart';
import 'package:bridge_mobile/ui/business/approval_page.dart';
import 'package:bridge_mobile/ui/business/common.dart';
import 'package:bridge_mobile/ui/business/message_management.dart';
import 'package:bridge_mobile/ui/business/content_preview.dart';
import 'package:bridge_mobile/ui/business/pdf_preview.dart';
import 'package:bridge_mobile/ui/business/history_transfer.dart';
import 'package:bridge_mobile/ui/pages/offline_history_page.dart';
import 'package:bridge_mobile/l10n/strings.dart';
import 'package:bridge_mobile/ui/design/viewport_panel_anchor.dart';
import 'package:bridge_mobile/ui/business/visualization.dart';
import 'package:bridge_mobile/ui/business/turn_completion.dart';
import 'package:bridge_mobile/ui/business/workspace_tools.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:pdfrx/pdfrx.dart';

import '../test/support/fake_repository.dart';
import '../test/support/mobile_navigation.dart';
import '../test/support/mobile_parity_fixture.dart';

Map<String, dynamic> _fixture() {
  const compressed = String.fromEnvironment('PARITY_FIXTURE_GZIP_BASE64');
  final bytes = compressed.isNotEmpty
      ? gzip.decode(base64Decode(compressed))
      : base64Decode(const String.fromEnvironment('PARITY_FIXTURE_BASE64'));
  return jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
}

class _PreviewRepository extends MobileParityRepository {
  _PreviewRepository({required super.data});

  @override
  Future<String> sessionResource(
    SessionRef session,
    SessionResource resource,
    Map<String, dynamic> parameters,
  ) async {
    if (resource == SessionResource.visualization) {
      return jsonEncode({
        'revision': 'a' * 64,
        'text':
            '''<div style="min-height:120px">Synthetic interactive chart</div>
<script>
window.openai.setWidgetState({loaded:true,theme:window.openai.theme});
window.openai.sendFollowUpMessage({prompt:'Unrequested automatic draft'}).catch(()=>window.openai.setWidgetState({loaded:true,automaticPromptRejected:true,theme:window.openai.theme}));
window.addEventListener('openai:set_globals', ({detail}) => {
  if (detail.globals.theme) window.openai.setWidgetState({...window.openai.widgetState,theme:detail.globals.theme});
});
</script>''',
      });
    }
    return super.sessionResource(session, resource, parameters);
  }
}

Future<void> eventually(WidgetTester tester, bool Function() condition) async {
  for (var attempt = 0; attempt < 80 && !condition(); attempt++) {
    await tester.pump(const Duration(milliseconds: 250));
  }
  expect(condition(), isTrue);
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'iPhone secondary menus return without changing the draft or submitting',
    (tester) async {
      final repository = MobileParityRepository(data: _fixture())
        ..deletionRetry = true
        ..cliNetworkMode = true;
      final model = BridgeViewModel(repository);
      await model.initialize();
      model.setAppearance(locale: 'en', theme: 'light');
      await model.selectComputer(computerA);
      await model.openSession(sessionA);
      model.editDraft('Keep the iPhone draft');
      await tester.pumpWidget(
        BridgeApp(repository: repository, viewModel: model),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('chat-session-menu')));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Rename chat'));
      await tester.pumpAndSettle();
      final field = find.descendant(
        of: find.byType(BottomSheet),
        matching: find.byType(TextField),
      );
      await tester.enterText(field, 'Unsubmitted iPhone title');
      await tester.tap(find.text('Back to chat menu'));
      await tester.pumpAndSettle();
      expect(find.text('Unsubmitted iPhone title'), findsNothing);
      for (final label in ['Stop and archive…', 'Delete permanently…']) {
        final action = find.text(label);
        await Scrollable.ensureVisible(tester.element(action), alignment: .5);
        await tester.pumpAndSettle();
        await tester.tap(action);
        await tester.pumpAndSettle();
        if (label.startsWith('Delete')) {
          expect(
            tester
                .widget<FilledButton>(
                  find.widgetWithText(FilledButton, 'Delete permanently'),
                )
                .onPressed,
            isNull,
          );
        }
        final cancel = find.text('Cancel');
        await Scrollable.ensureVisible(tester.element(cancel), alignment: .5);
        await tester.pumpAndSettle();
        await tester.tap(cancel);
        await tester.pumpAndSettle();
      }
      await tester.tap(find.byTooltip('Close').last);
      await tester.pumpAndSettle();
      expect(find.text('Send management'), findsNothing);
      await tester.tap(find.byKey(const Key('chat-session-menu')));
      await tester.pumpAndSettle();
      final network = find.text('Check CLI network');
      await Scrollable.ensureVisible(tester.element(network), alignment: .5);
      await tester.pumpAndSettle();
      await tester.tap(network);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Recover after tasks finish…'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Back to results'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Close'));
      await tester.pumpAndSettle();
      expect(find.text('Back to chat menu'), findsNothing);
      await tester.tap(find.byKey(const Key('chat-session-menu')));
      await tester.pumpAndSettle();
      final notifications = find.text('Chat notification settings');
      await Scrollable.ensureVisible(
        tester.element(notifications),
        alignment: .5,
      );
      await tester.pumpAndSettle();
      await tester.tap(notifications);
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Close notification settings'));
      await tester.pumpAndSettle();
      expect(model.draftText, 'Keep the iPhone draft');
      expect(repository.writes, isEmpty);
      expect(repository.sends, 0);
      expect(repository.stops, 0);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      model.dispose();
    },
  );

  testWidgets(
    'iPhone queue inline edit survives close without sending the chat draft',
    (tester) async {
      final repository = MobileParityRepository(data: _fixture())
        ..queueState = 'populated';
      final model = BridgeViewModel(repository);
      await model.initialize();
      model.setAppearance(locale: 'en', theme: 'light');
      await model.selectComputer(computerA);
      await model.openSession(sessionA);
      model.editDraft('Original iPhone draft');
      await tester.pumpWidget(
        BridgeApp(repository: repository, viewModel: model),
      );
      await tester.pumpAndSettle();
      final composer = find.byKey(const Key('composer'));
      final editor = tester.widget<TextField>(composer).controller!;
      editor.selection = const TextSelection.collapsed(offset: 4);
      final scope = SessionBusiness(model, model.snapshot!);
      void open() {
        unawaited(openMessageManagement(tester.element(composer), scope));
      }

      open();
      await tester.pumpAndSettle();
      await tester.tap(find.text('Edit').first);
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('queue-editor')),
        'Saved local queue edit',
      );
      await tester.pumpAndSettle();
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(OutlinedButton, 'Close'));
      await tester.pumpAndSettle();
      expect(editor.text, 'Original iPhone draft');
      expect(editor.selection.baseOffset, 4);
      open();
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<TextField>(find.byKey(const Key('queue-editor')))
            .controller!
            .text,
        'Saved local queue edit',
      );
      await Scrollable.ensureVisible(
        tester.element(find.text('Discard edit')),
        alignment: .5,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Discard edit'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('queue-editor')), findsNothing);
      expect(repository.writes, isEmpty);
      expect(repository.sends, 0);
      await tester.tap(find.widgetWithText(OutlinedButton, 'Close'));
      await tester.pumpAndSettle();
      expect(editor.text, 'Original iPhone draft');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      model.dispose();
    },
  );

  testWidgets(
    'iPhone offline hot read and cold controls preserve the original draft',
    (tester) async {
      final repository = MobileParityCleanupRepository(data: _fixture())
        ..showOffline = true
        ..savedInspections = true;
      final model = BridgeViewModel(repository);
      await model.initialize();
      model.setAppearance(locale: 'zh', theme: 'light');
      await model.selectComputer(computerA);
      await model.openSession(sessionA);
      model.editDraft('离线原草稿');
      await tester.pumpWidget(
        BridgeApp(repository: repository, viewModel: model),
      );
      await tester.pumpAndSettle();
      repository.interruptForOffline();
      await tester.pumpAndSettle();
      expect(model.isReadingOffline, isTrue);
      final composer = find.byKey(const Key('composer'));
      expect(tester.widget<TextField>(composer).controller!.text, '离线原草稿');
      final hotReads = repository.reads.length;
      for (final tool in ['model', 'quota', 'context']) {
        await tester.ensureVisible(find.byKey(Key('composer-$tool')));
        await tester.tap(find.byKey(Key('composer-$tool')));
        await tester.pumpAndSettle();
        expect(find.textContaining('最后同步 ·'), findsOneWidget);
        expect(find.text('应用到此聊天'), findsNothing);
        await tester.tap(find.byTooltip('关闭').last);
        await tester.pumpAndSettle();
      }
      expect(repository.reads.length, hotReads);
      await tester.tap(find.byTooltip('关闭提示'));
      await tester.pumpAndSettle();
      expect(model.draftText, '离线原草稿');
      openLocalHistorySettings(
        tester.element(find.byType(Scaffold).last),
        model,
        const Strings(Locale('zh')),
        [computerA],
      );
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(ListTile, 'Studio'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('检查连接流程').last);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('composer')), findsNothing);
      expect(
        find.byKey(const Key('offline-composer-controls')),
        findsOneWidget,
      );
      final reads = repository.reads.length;
      for (final tool in ['model', 'quota']) {
        await tester.ensureVisible(find.byKey(Key('composer-$tool')));
        await tester.tap(find.byKey(Key('composer-$tool')));
        await tester.pumpAndSettle();
        expect(find.textContaining('最后同步 ·'), findsOneWidget);
        await tester.tap(find.byTooltip('关闭').last);
        await tester.pumpAndSettle();
      }
      await tester.tap(find.byKey(const Key('composer-context')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('context-usage-dialog')), findsOneWidget);
      await tester.tap(find.byTooltip('关闭').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('复制').first);
      await tester.pumpAndSettle();
      expect(find.text('已复制'), findsOneWidget);
      expect(repository.reads.length, reads);
      expect(repository.writes, isEmpty);
      expect(repository.sends, 0);
      await tester.tap(find.byTooltip('返回聊天列表'));
      await tester.pumpAndSettle();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(model.draftText, '离线原草稿');
      expect(tester.widget<TextField>(composer).controller!.text, '离线原草稿');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      model.dispose();
    },
    tags: ['software-keyboard'],
  );

  testWidgets(
    'iPhone native PDF and image previews keep the draft and local attachment',
    (tester) async {
      await pdfrxFlutterInitialize();
      final repository = MobileParityRepository(data: _fixture());
      final model = BridgeViewModel(repository);
      await model.initialize();
      model.setAppearance(locale: 'zh', theme: 'light');
      await model.selectComputer(computerA);
      await model.openSession(sessionA);
      model.editDraft('保留预览前的草稿');
      await tester.pumpWidget(
        BridgeApp(repository: repository, viewModel: model),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('新标签页'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey(('new-workspace-tool', WorkspaceTool.files))),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('notes'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('sample.pdf'));
      await tester.tap(find.text('sample.pdf'));
      await tester.pumpAndSettle();
      final pdf = tester.state<WorkspacePdfPreviewState>(
        find.byType(WorkspacePdfPreview),
      );
      await eventually(tester, () => pdf.controller.isReady);
      expect(find.text('1 / 2'), findsOneWidget);
      final center = tester.getCenter(find.byType(PdfViewer));
      final left = await tester.startGesture(
        center - const Offset(40, 0),
        pointer: 1,
      );
      final right = await tester.startGesture(
        center + const Offset(40, 0),
        pointer: 2,
      );
      await left.moveBy(const Offset(-25, 0));
      await right.moveBy(const Offset(25, 0));
      await left.up();
      await right.up();
      await tester.pumpAndSettle();
      final zoom = pdf.controller.currentZoom;
      expect(zoom, greaterThan(1));
      await tester.drag(find.byType(PdfViewer), const Offset(0, -500));
      await tester.pumpAndSettle();
      final page = pdf.controller.pageNumber;
      await tester.tap(find.byTooltip('全屏预览'));
      await tester.pumpAndSettle();
      expect(pdf.controller.currentZoom, closeTo(zoom, .001));
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(pdf.controller.pageNumber, page);
      await tester.tap(find.byTooltip('关闭sample.pdf标签页'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('sample.png'));
      await tester.tap(find.text('sample.png'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byWidgetPredicate(
          (widget) => widget is Image && widget.semanticLabel == 'sample.png',
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('放大图片'));
      await tester.pumpAndSettle();
      expect(find.text('125%'), findsOneWidget);
      await tester.tap(find.byTooltip('适应屏幕'));
      await tester.pumpAndSettle();
      expect(find.text('100%'), findsOneWidget);
      await tester.tap(find.byTooltip('引用'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('image-preview-dialog')), findsNothing);
      expect(model.stagedAttachments.single.name, 'sample.png');
      expect(model.draftText, '保留预览前的草稿');
      expect(repository.writes, isEmpty);
      expect(repository.uploads, 0);
      expect(repository.sends, 0);
      await tester.pumpWidget(const SizedBox.shrink());
      model.dispose();
    },
  );

  testWidgets(
    'iPhone transfer panel keeps state across workspace and native keyboard',
    (tester) async {
      final repository = MobileParityArchiveRepository(data: _fixture())
        ..showArchive = true
        ..transferState = 'paused';
      final model = BridgeViewModel(repository);
      await model.initialize();
      model.setAppearance(locale: 'zh', theme: 'light');
      await model.selectComputer(computerA);
      await model.openSession(sessionA);
      await tester.pumpWidget(
        BridgeApp(repository: repository, viewModel: model),
      );
      await tester.pumpAndSettle();
      model.revealArchivePanel();
      await tester.pumpAndSettle();
      final state = tester.state(find.byType(HistoryTransferPanel));
      final card = find.byKey(const Key('history-transfer-card'));
      final composer = find.byType(ViewportPanelAnchor);
      expect(
        tester.getRect(card).bottom,
        lessThanOrEqualTo(tester.getRect(composer).top - 9),
      );
      final input = find.byKey(const Key('composer'));
      await tester.tap(input);
      await tester.pumpAndSettle();
      await eventually(
        tester,
        () => View.of(tester.element(input)).viewInsets.bottom > 0,
      );
      expect(
        tester.getRect(card).bottom,
        lessThanOrEqualTo(tester.getRect(composer).top - 9),
      );
      await SystemChannels.textInput.invokeMethod<void>('TextInput.hide');
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('收起下载浮窗'));
      await tester.pumpAndSettle();
      model.backToSessions();
      await tester.pumpAndSettle();
      expect(
        identical(tester.state(find.byType(HistoryTransferPanel)), state),
        isTrue,
      );
      expect(tester.getSize(card).height, lessThan(65));
      expect(repository.transferControls, isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
      model.dispose();
    },
    tags: ['software-keyboard'],
  );

  testWidgets(
    'iPhone client swipe commits only after release and respects its setting',
    (tester) async {
      final repository = MobileParityRepository(data: _fixture());
      final model = BridgeViewModel(repository);
      await model.initialize();
      await model.selectComputer(computerA);
      await tester.pumpWidget(
        BridgeApp(repository: repository, viewModel: model),
      );
      await tester.pumpAndSettle();
      final region = tester.getRect(find.byKey(const Key('client-list-swipe')));
      final origin = Offset(region.center.dx, region.top + 90);
      final gesture = await tester.startGesture(origin);
      await gesture.moveBy(const Offset(-90, 0));
      await tester.pump();
      expect(model.provider, Provider.codex);
      await gesture.up();
      await tester.pumpAndSettle();
      expect(model.provider, Provider.claude);
      await tester.dragFrom(origin, const Offset(90, 0));
      await tester.pumpAndSettle();
      expect(model.provider, Provider.codex);
      model.setClientNavigationPreference('swipe', false);
      await tester.pump();
      await tester.dragFrom(origin, const Offset(-90, 0));
      await tester.pumpAndSettle();
      expect(model.provider, Provider.codex);
      expect(repository.writes, isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
      model.dispose();
      await tester.pump();
    },
  );

  testWidgets('isolated HTML runs local scripts and keeps state while zooming', (
    tester,
  ) async {
    const content =
        '<button>Local HTML</button><script>let count=0;addEventListener("message",async event=>{if(event.source!==parent||event.data!=="probe")return;let networkBlocked=false,parentBlocked=false;try{await fetch("https://example.invalid/blocked")}catch(_){networkBlocked=true}try{parent.document.body}catch(_){parentBlocked=true}parent.postMessage({type:"probe",count:++count,networkBlocked,parentBlocked},"*")});</script>';
    final zoom = ValueNotifier<double>(1);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ValueListenableBuilder(
            valueListenable: zoom,
            builder: (_, value, _) =>
                IsolatedContentPreview(content: content, zoom: value),
          ),
        ),
      ),
    );
    final state = tester.state<IsolatedContentPreviewState>(
      find.byType(IsolatedContentPreview),
    );
    await eventually(tester, () => state.controller != null);
    final controller = state.controller!;
    var loaded = false;
    for (var attempt = 0; attempt < 80 && !loaded; attempt++) {
      loaded =
          await controller.runJavaScriptReturningResult(
            'document.readyState === "complete" && !!document.getElementById("bridge-html-frame")',
          ) ==
          true;
      if (!loaded) await tester.pump(const Duration(milliseconds: 250));
    }
    expect(loaded, isTrue);
    await controller.runJavaScript(
      'window.fixtureProbe=null;addEventListener("message",event=>{if(event.source===document.getElementById("bridge-html-frame").contentWindow&&event.origin==="null"&&event.data.type==="probe")window.fixtureProbe=event.data});',
    );
    Future<Map> probe() async {
      await controller.runJavaScript(
        'window.fixtureProbe=null;document.getElementById("bridge-html-frame").contentWindow.postMessage("probe","*");',
      );
      for (var attempt = 0; attempt < 80; attempt++) {
        final raw = await controller.runJavaScriptReturningResult(
          'JSON.stringify(window.fixtureProbe)',
        );
        final result = raw is String ? jsonDecode(raw) : raw;
        if (result is Map) return result;
        await tester.pump(const Duration(milliseconds: 250));
      }
      throw StateError('Isolated HTML did not respond');
    }

    expect(await probe(), {
      'type': 'probe',
      'count': 1,
      'networkBlocked': true,
      'parentBlocked': true,
    });
    zoom.value = 20 / 14;
    await tester.pumpAndSettle();
    expect(identical(controller, state.controller), isTrue);
    expect(
      double.parse(
        (await controller.runJavaScriptReturningResult(
          'document.getElementById("bridge-html-frame").style.zoom',
        )).toString(),
      ),
      closeTo(20 / 14, .0001),
    );
    expect((await probe())['count'], 2);
    await tester.pumpWidget(const SizedBox.shrink());
    zoom.dispose();
  });
  testWidgets('iOS retained archive uses the system authentication boundary', (
    tester,
  ) async {
    const channel = MethodChannel('dev.waken.bridge_mobile/history_transfer');
    final available = await channel.invokeMethod<bool>(
      'archiveAuthenticationAvailable',
    );
    expect(available, isNotNull);
    if (available != true) {
      await expectLater(
        channel.invokeMethod<String>('authorizeArchive', {
          'reason': 'Verify offline history access',
        }),
        throwsA(
          isA<PlatformException>().having(
            (error) => error.code,
            'code',
            'screen_lock_unavailable',
          ),
        ),
      );
    } else {
      final pending = channel.invokeMethod<String>('authorizeArchive', {
        'reason': 'Verify offline history access',
      });
      await tester.pump(const Duration(milliseconds: 300));
      await channel.invokeMethod<void>('cancelArchiveAuthorization');
      expect(await pending, 'cancelled');
    }
    await channel.invokeMethod<void>('cancelArchiveAuthorization');
  });
  testWidgets('iOS archive exposes the actual network and storage conditions', (
    tester,
  ) async {
    const channel = MethodChannel('dev.waken.bridge_mobile/history_transfer');
    final conditions = await channel.invokeMapMethod<String, Object?>(
      'conditions',
    );
    expect(conditions?['available'], isA<bool>());
    expect(conditions?['unmetered'], isA<bool>());
    expect(
      conditions?['epoch'],
      isA<String>().having((value) => value.isNotEmpty, 'nonempty', isTrue),
    );
    expect(
      conditions?['freeBytes'],
      isA<int>().having((value) => value >= 0, 'nonnegative', isTrue),
    );
    if (conditions?['unmetered'] == true) {
      expect(conditions?['available'], isTrue);
    }
  });
  testWidgets(
    'shared fixture keeps draft through composer customization and navigation',
    (tester) async {
      final repository = MobileParityRepository(data: _fixture());
      final model = BridgeViewModel(repository);
      await model.initialize();
      model.setAppearance(locale: 'zh', theme: 'light');
      await model.selectComputer(computerA);
      await tester.pumpWidget(
        BridgeApp(repository: repository, viewModel: model),
      );
      await tester.pumpAndSettle();
      expect(find.text('检查连接流程'), findsOneWidget);
      await tester.tap(find.text('检查连接流程'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('composer')), '保留输入、附件与引用');
      final editor = tester
          .widget<TextField>(find.byKey(const Key('composer')))
          .controller!;
      editor.selection = const TextSelection.collapsed(offset: 3);
      await tester.tap(find.byKey(const Key('composer-panel')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('定制'));
      await tester.pumpAndSettle();
      final singleRow = find.text('单栏默认');
      await tester.ensureVisible(singleRow);
      await tester.tap(singleRow);
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, '确认'));
      await tester.pumpAndSettle();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(model.draftText, '保留输入、附件与引用');
      expect(editor.selection.baseOffset, 3);
      expect(model.composerPreferences.visible(ComposerZone.topLeft), isEmpty);
      await SystemChannels.textInput.invokeMethod<void>('TextInput.hide');
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('返回聊天列表'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('检查连接流程'));
      await tester.pumpAndSettle();
      expect(model.draftText, '保留输入、附件与引用');
      expect(repository.writes, isEmpty);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      model.dispose();
    },
  );

  testWidgets('native long process keeps the iPhone reading anchor and draft', (
    tester,
  ) async {
    final repository = MobileParityRepository(data: _fixture())
      ..chatState = 'long-process';
    final model = BridgeViewModel(repository);
    await model.initialize();
    model.setAppearance(locale: 'zh', theme: 'light');
    await model.selectComputer(computerA);
    await model.openSession(sessionA);
    model.editDraft('保留正在编辑的内容');
    await tester.pumpWidget(
      BridgeApp(repository: repository, viewModel: model),
    );
    await tester.pumpAndSettle();
    final completion = find.byType(TurnCompletionRow).first;
    await tester.ensureVisible(completion);
    final top = tester.getTopLeft(completion).dy;
    await tester.tap(
      find.descendant(of: completion, matching: find.byType(TextButton)),
    );
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(completion).dy, closeTo(top, 2));
    expect(
      model.transcriptMessages.where(
        (row) => jsonDecode(row.metadata)['kind'] == 'commandExecution',
      ),
      hasLength(45),
    );
    expect(model.draftText, '保留正在编辑的内容');
    await tester.tap(find.byKey(const Key('chat-return-latest')));
    await tester.pumpAndSettle();
    expect(model.transcriptFollowing, isTrue);
    expect(repository.writes, isEmpty);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    model.dispose();
  });

  testWidgets('shared tools return to the same iPhone chat without a write', (
    tester,
  ) async {
    final repository = MobileParityRepository(data: _fixture());
    final model = BridgeViewModel(repository);
    await model.initialize();
    model.setAppearance(locale: 'zh', theme: 'light');
    await model.selectComputer(computerA);
    await model.openSession(sessionA);
    await tester.pumpWidget(
      BridgeApp(repository: repository, viewModel: model),
    );
    await tester.pumpAndSettle();
    final generation = model.selectionGeneration;
    await tester.tap(find.byKey(const Key('composer-context')));
    await tester.pumpAndSettle();
    expect(find.text('使用占比 · 24.0%'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('composer-model')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('model-options')), findsOneWidget);
    expect(find.byKey(const Key('apply-model')), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('composer-permissions')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('permission-ask')), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await openComposerTool(tester, 'Skill');
    await tester.pumpAndSettle();
    expect(find.text('Review checklist'), findsOneWidget);
    await tester.tap(find.byKey(const Key('done-skills')));
    await tester.pumpAndSettle();
    expect(model.selected, sessionA);
    expect(model.selectionGeneration, generation);
    expect(repository.writes, isEmpty);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    model.dispose();
  });

  testWidgets(
    'iPhone workspace preview and Git details return without losing the draft',
    (tester) async {
      final repository = MobileParityRepository(data: _fixture());
      final model = BridgeViewModel(repository);
      await model.initialize();
      model.setAppearance(locale: 'zh', theme: 'light');
      await model.selectComputer(computerA);
      await model.openSession(sessionA);
      model.editDraft('iPhone workspace draft');
      await tester.pumpWidget(
        BridgeApp(repository: repository, viewModel: model),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('tab-chats')), findsNothing);
      Future<void> openTool(WorkspaceTool tool) async {
        await tester.tap(find.byTooltip('新标签页'));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(ValueKey(('new-workspace-tool', tool))));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('tab-chats')), findsNothing);
      }

      await openTool(WorkspaceTool.files);
      await tester.tap(find.text('hello.txt'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('下载文件'), findsOneWidget);
      await tester.tap(find.byTooltip('全屏预览'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('退出全屏'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byTooltip('全屏预览'), findsOneWidget);
      await tester.tap(find.byTooltip('关闭hello.txt标签页'));
      await tester.pumpAndSettle();
      await openTool(WorkspaceTool.git);
      await tester.tap(find.text('Synthetic baseline'));
      await tester.pumpAndSettle();
      expect(find.text('+Hello Bridge'), findsOneWidget);
      final window = find.byKey(const Key('workspace-floating-window'));
      final height = tester.getSize(window).height;
      await tester.tap(find.byTooltip('展开至完整高度'));
      await tester.pumpAndSettle();
      expect(tester.getSize(window).height, greaterThan(height));
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(window, findsNothing);
      expect(find.text('Synthetic baseline'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(model.selected, sessionA);
      expect(model.draftText, 'iPhone workspace draft');
      expect(repository.writes, isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
      model.dispose();
    },
  );

  testWidgets(
    'iPhone terminal editing and subagent references preserve the chat',
    (tester) async {
      final repository = MobileParityRepository(data: _fixture());
      final model = BridgeViewModel(repository);
      await model.initialize();
      model.setAppearance(locale: 'zh', theme: 'light');
      await model.selectComputer(computerA);
      await model.openSession(sessionA);
      model.editDraft('Preserved iPhone draft');
      await tester.pumpWidget(
        BridgeApp(repository: repository, viewModel: model),
      );
      await tester.pumpAndSettle();
      Future<void> openTool(WorkspaceTool tool) async {
        await tester.tap(find.byTooltip('新标签页'));
        await tester.pumpAndSettle();
        final choice = find.byKey(ValueKey(('new-workspace-tool', tool)));
        await tester.ensureVisible(choice);
        await tester.tap(choice);
        await tester.pumpAndSettle();
      }

      await openTool(WorkspaceTool.terminal);
      await tester.tap(find.byKey(const Key('terminal-input-mode')));
      await tester.pumpAndSettle();
      final field = find.byKey(const Key('terminal-draft-field'));
      await tester.enterText(field, 'cd no');
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.tap(find.byKey(const Key('terminal-key-Tab')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('notes/'));
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(field).controller!.text, 'cd notes/');
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('terminal-input-mode')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('terminal-input-mode')));
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(field).controller!.text, 'cd notes/');
      await tester.tap(find.byTooltip('关闭终端标签页'));
      await tester.pumpAndSettle();
      expect(
        repository.writes.where(
          (write) =>
              const {'close', 'stop', 'input'}.contains(write.$2['action']),
        ),
        isEmpty,
      );
      await openTool(WorkspaceTool.subagents);
      await tester.tap(find.text('Researcher'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('展开至完整高度'));
      await tester.pumpAndSettle();
      final quote = find.text('引用').last;
      await tester.ensureVisible(quote);
      await tester.tap(quote);
      await tester.pumpAndSettle();
      expect(model.draftText, 'Preserved iPhone draft');
      expect(model.quotes.single['text'], 'The saved result is ready.');
      expect(repository.sends, 0);
      await tester.tap(find.byTooltip('移除引用'));
      await tester.pumpAndSettle();
      expect(model.quotes, isEmpty);
      expect(model.draftText, 'Preserved iPhone draft');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      model.dispose();
    },
  );

  testWidgets('inline plan feedback preserves the iPhone composer', (
    tester,
  ) async {
    final repository = MobileParityRepository(data: _fixture())
      ..chatState = 'approval-plan';
    final model = BridgeViewModel(repository);
    await model.initialize();
    model.setAppearance(locale: 'en', theme: 'dark');
    await model.selectComputer(computerA);
    await model.openSession(sessionA);
    await tester.pumpWidget(
      BridgeApp(repository: repository, viewModel: model),
    );
    await tester.pumpAndSettle();
    final composer = find.byKey(const Key('composer'));
    await tester.enterText(composer, 'This draft is not a plan reply');
    final editor = tester.widget<TextField>(composer).controller!;
    editor.selection = const TextSelection.collapsed(offset: 5);
    final feedback = find.descendant(
      of: find.byType(ApprovalPage),
      matching: find.byType(TextField),
    );
    await tester.ensureVisible(feedback);
    await tester.enterText(feedback, 'Check the synthetic sample only');
    await tester.pumpAndSettle();
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    final revise = find.widgetWithText(
      FilledButton,
      'Revise the plan using feedback',
    );
    await tester.ensureVisible(revise);
    await tester.pumpAndSettle();
    final selection = model.selectionGeneration;
    await tester.tap(revise);
    await tester.pumpAndSettle();
    final write = repository.writes.single;
    expect(write.$1, SessionCommand.respond);
    expect(write.$2['requestId'], 18);
    expect(write.$2['response'], {
      'action': 'revise',
      'text': 'Check the synthetic sample only',
    });
    expect(model.selectionGeneration, selection);
    expect(editor.text, 'This draft is not a plan reply');
    expect(editor.selection.baseOffset, 5);
    expect(repository.sends, 0);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    model.dispose();
  });

  testWidgets(
    'isolated iOS WebKit mounts, saves state and rejects automatic follow-up',
    (tester) async {
      final repository = _PreviewRepository(data: _fixture());
      final model = BridgeViewModel(repository);
      await model.initialize();
      await model.selectComputer(computerA);
      await model.openSession(sessionA);
      final inserted = <String>[];
      final theme = ValueNotifier(ThemeData.light());
      addTearDown(theme.dispose);
      await tester.pumpWidget(
        ValueListenableBuilder(
          valueListenable: theme,
          builder: (context, theme, _) => MaterialApp(
            theme: theme,
            home: Scaffold(
              body: SingleChildScrollView(
                child: VisualizationCard(
                  model: model,
                  snapshot: model.snapshot!,
                  messageId: 'synthetic-chart',
                  reference: VisualizationReference(
                    'b' * 64,
                    'Synthetic chart',
                  ),
                  onPrompt: inserted.add,
                ),
              ),
            ),
          ),
        ),
      );
      await eventually(
        tester,
        () => model.presentation['visualizationState'] is Map,
      );
      final saved = model.presentation['visualizationState'] as Map;
      await eventually(
        tester,
        () => (model.presentation['visualizationState'] as Map).values.any(
          (value) => value['automaticPromptRejected'] == true,
        ),
      );
      expect(saved, isNotEmpty);
      expect(inserted, isEmpty);
      expect(find.text('Add to message'), findsNothing);
      expect(find.byType(WebViewWidget), findsOneWidget);
      theme.value = ThemeData.dark();
      await eventually(
        tester,
        () => (model.presentation['visualizationState'] as Map).values.any(
          (value) => value['theme'] == 'dark',
        ),
      );
      await tester.tap(find.text('Full screen'));
      await tester.pumpAndSettle();
      expect(find.byType(WebViewWidget), findsOneWidget);
      await tester.tap(find.byType(CloseButton));
      await tester.pumpAndSettle();
      expect(find.byType(WebViewWidget), findsOneWidget);
      expect(inserted, isEmpty);
      expect(repository.sends, 0);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      model.dispose();
    },
  );
}
