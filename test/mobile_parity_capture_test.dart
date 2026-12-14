import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:bridge_mobile/app.dart';
import 'package:bridge_mobile/ui/business/approval_page.dart';
import 'package:bridge_mobile/data/composer_preferences.dart';
import 'package:bridge_mobile/data/bridge_repository.dart';
import 'package:bridge_mobile/ui/business/appearance_settings.dart';
import 'package:bridge_mobile/ui/business/history_transfer.dart';
import 'package:bridge_mobile/ui/business/history_cleanup.dart';
import 'package:bridge_mobile/ui/business/pdf_preview.dart';
import 'package:bridge_mobile/ui/business/git_panel.dart';
import 'package:bridge_mobile/ui/business/turn_completion.dart';
import 'package:bridge_mobile/ui/business/workspace_tools.dart';
import 'package:bridge_mobile/ui/message_card.dart';
import 'package:bridge_mobile/ui/pages/offline_history_page.dart';
import 'package:bridge_mobile/l10n/strings.dart';
import 'package:bridge_mobile/viewmodels/bridge_view_model.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_repository.dart';
import 'support/native_pdf.dart';
import 'support/mobile_navigation.dart';
import 'support/mobile_parity_fixture.dart';

void main() {
  const fallbackFont = String.fromEnvironment('PARITY_FALLBACK_FONT');
  setUpAll(() async {
    await initializeNativePdf();
    const nativeFonts = String.fromEnvironment('PARITY_NATIVE_FONTS');
    final font = File(
      fallbackFont.isEmpty
          ? '/System/Library/Fonts/Supplemental/Arial Unicode.ttf'
          : fallbackFont,
    );
    if (fallbackFont.isNotEmpty && !font.existsSync()) {
      throw StateError('Missing screenshot fallback font');
    }
    final bytes = font.existsSync()
        ? ByteData.sublistView(font.readAsBytesSync())
        : await rootBundle.load('assets/fonts/PlexSans.ttf');
    for (final family in [
      'Ahem',
      'sans-serif',
      'Arial',
      'Roboto',
      '.SF UI Text',
      '.SF UI Display',
    ]) {
      final loader = FontLoader(family);
      if (nativeFonts.isEmpty) {
        loader.addFont(Future.value(bytes));
      } else {
        for (final weight in [400, 500, 600]) {
          loader.addFont(
            Future.value(
              ByteData.sublistView(
                File('$nativeFonts/PingFangSC-$weight.ttf').readAsBytesSync(),
              ),
            ),
          );
        }
      }
      await loader.load();
    }
    if (nativeFonts.isNotEmpty) {
      final fallback = FontLoader('PingFang SC');
      for (final weight in [400, 500, 600]) {
        fallback.addFont(
          Future.value(
            ByteData.sublistView(
              File('$nativeFonts/PingFangSC-$weight.ttf').readAsBytesSync(),
            ),
          ),
        );
      }
      await fallback.load();
    }
    await (FontLoader(
      'PlexMono',
    )..addFont(rootBundle.load('assets/fonts/PlexMono.ttf'))).load();
    final menlo = File('/System/Library/Fonts/Menlo.ttc');
    if (menlo.existsSync()) {
      await (FontLoader('monospace')..addFont(
            Future.value(ByteData.sublistView(menlo.readAsBytesSync())),
          ))
          .load();
    }
    await (FontLoader(
      'MaterialIcons',
    )..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
    await (FontLoader('packages/cupertino_icons/CupertinoIcons')..addFont(
          rootBundle.load('packages/cupertino_icons/assets/CupertinoIcons.ttf'),
        ))
        .load();
  });
  final cases = const bool.fromEnvironment('PARITY_QUICK')
      ? [(390.0, 844.0, 'zh', 'light', 1.0)]
      : [
          (320.0, 740.0, 'zh', 'light', 1.0),
          (390.0, 844.0, 'zh', 'light', 1.0),
          (390.0, 844.0, 'en', 'dark', 1.0),
          (844.0, 390.0, 'zh', 'light', 1.0),
          (1024.0, 768.0, 'en', 'light', 1.0),
          (390.0, 844.0, 'zh', 'dark', 1.5),
        ];
  const onlyWidth = int.fromEnvironment('PARITY_WIDTH');
  for (final c in cases.where(
    (value) => onlyWidth == 0 || value.$1 == onlyWidth,
  )) {
    testWidgets('shared mobile fixture $c', (tester) async {
      tester.view.physicalSize = Size(c.$1, c.$2);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final oldShadows = debugDisableShadows;
      debugDisableShadows = false;
      addTearDown(() => debugDisableShadows = oldShadows);
      final previewDirectory = Directory.systemTemp.createTempSync(
        'bridge-capture-',
      );
      const pathChannel = MethodChannel('plugins.flutter.io/path_provider');
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        pathChannel,
        (_) async => previewDirectory.path,
      );
      addTearDown(() {
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          pathChannel,
          null,
        );
        previewDirectory.deleteSync(recursive: true);
      });
      final repository = MobileParityCleanupRepository();
      final model = BridgeViewModel(repository);
      await model.initialize();
      model.setAppearance(locale: c.$3, theme: c.$4);
      if (c.$5 != 1) {
        model.setPresentation('messageSize', (16 * c.$5).round());
        model.setPresentation('codeSize', (13 * c.$5).round());
      }
      await model.selectComputer(computerA);
      await tester.pumpWidget(
        RepaintBoundary(
          key: const Key('parity-capture'),
          child: BridgeApp(repository: model.repository, viewModel: model),
        ),
      );
      await tester.runAsync(() async {
        for (final client in model.clients) {
          await precacheImage(
            AssetImage('assets/client-icons/${client.provider.name}.png'),
            tester.element(find.byType(BridgeApp)),
          );
        }
      });
      await tester.pumpAndSettle();
      final commit = repository.fixture['commit'] as String;
      final caseName =
          '${c.$1.round()}x${c.$2.round()}-${c.$3}-${c.$4}-${c.$5.toString().replaceAll('.0', '')}';
      const captureOutput = String.fromEnvironment('PARITY_APP_OUTPUT');
      final dir = Directory(
        captureOutput.isEmpty
            ? '.tmp/mobile-app-${commit.substring(0, 8)}'
            : captureOutput,
      );
      final states = <String, Object?>{};
      Map<String, double>? bounds(Finder finder) {
        if (finder.evaluate().isEmpty) return null;
        final rect = tester.getRect(finder.first);
        return {
          'x': rect.left,
          'y': rect.top,
          'width': rect.width,
          'height': rect.height,
        };
      }

      Future<void> tapVisible(Finder finder) async {
        await Scrollable.ensureVisible(tester.element(finder), alignment: .5);
        await tester.pumpAndSettle();
        await tester.tap(finder);
        await tester.pumpAndSettle();
      }

      Future<void> capture(String state) async {
        // Finish finite control transitions even when a running task keeps its
        // progress indicator animating. A single pump only begins a new tween.
        await tester.pump(const Duration(milliseconds: 250));
        expect(tester.takeException(), isNull, reason: state);
        if (const bool.fromEnvironment('PARITY_CAPTURE')) {
          states[state] = {
            'fontSource': const String.fromEnvironment(
              'PARITY_NATIVE_FONTS',
              defaultValue: fallbackFont == ''
                  ? 'Arial Unicode fallback'
                  : fallbackFont,
            ),
            'fonts': {
              for (final widget in tester.widgetList<RichText>(
                find.byType(RichText),
              ))
                if (const {
                  '复制',
                  '计划已就绪',
                  '按照当前规划结果执行',
                }.contains(widget.text.toPlainText()))
                  widget.text.toPlainText(): widget.text.style.toString(),
            },
            if (state == 'approval-mcp')
              'approvalFields': {
                for (final label in [
                  '待确认请求',
                  'Configure the synthetic review',
                  'Review label',
                  'Name the sample review',
                  'Detail level',
                  'Include notes',
                  'Sample count',
                  '本次允许',
                ])
                  label: bounds(find.text(label)),
                for (final key in ['mcp-label', 'mcp-count'])
                  key: bounds(find.byKey(ValueKey(key))),
              },
            if (state.startsWith('message-management'))
              'queueFields': {
                for (final label in [
                  '网关待发送队列',
                  'Gateway queue',
                  'Review the connection retry path.',
                  'retry-notes.txt',
                  'Add a focused regression check.',
                  'Codex 中待发送',
                  'Queued in Codex',
                  'Native follow-up waiting in Codex.',
                  'native-notes.txt',
                  '发送结果未确认',
                  'Send result unknown',
                  '服务端记录',
                  'Gateway record',
                  'Inspect the previous transport result.',
                  '忽略此记录',
                  'Dismiss this record',
                ])
                  label: bounds(find.text(label)),
              },
            'dialog': bounds(
              find.descendant(
                of: find.byType(Dialog),
                matching: find.byType(Material),
              ),
            ),
            'sheet': bounds(
              find.descendant(
                of: find.byType(BottomSheet),
                matching: find.byType(Material),
              ),
            ),
            'composer': bounds(find.byKey(const Key('composer'))),
            'transcript': bounds(find.byKey(const Key('chat-transcript'))),
            'firstMessage': bounds(find.byType(MessageCard)),
            'messageGeometry': [
              for (final element in find.byType(MessageCard).evaluate())
                if (element.widget case final MessageCard card)
                  {
                    'id': card.message.id,
                    'role': card.message.role,
                    'card': bounds(find.byWidget(card)),
                    'content': bounds(
                      find.byKey(
                        ValueKey(('message-content', card.message.id)),
                      ),
                    ),
                  },
            ],

            'assistantContent': bounds(
              find.byWidgetPredicate((widget) {
                final key = widget.key;
                return key is ValueKey<(String, String)> &&
                    key.value.$1 == 'message-content' &&
                    repository.fixture['timeline']['rows'].any(
                      (row) =>
                          row['role'] == 'assistant' &&
                          row['key'] == key.value.$2,
                    );
              }),
            ),
            'menu': bounds(find.byKey(const Key('chat-session-menu'))),
            if (state.startsWith('session-menu'))
              'menuText': [
                for (final e
                    in find
                        .descendant(
                          of: find.byType(BottomSheet),
                          matching: find.byType(Text),
                        )
                        .evaluate())
                  if ((e.widget as Text).data case final text?)
                    {
                      'text': text,
                      'bounds': bounds(find.byWidget(e.widget)),
                      'style': DefaultTextStyle.of(e).style
                          .merge((e.widget as Text).style)
                          .toString(),
                    },
              ],
            'sessionMenuPopover': bounds(
              find.byKey(const Key('session-menu-popover')),
            ),
            for (final part in [
              'header',
              'back',
              'client-icon',
              'connection-status',
            ])
              'chat-$part': bounds(find.byKey(Key('chat-$part'))),
            'quotaButton': bounds(find.byKey(const Key('composer-quota'))),
            'modelOptions': bounds(find.byKey(const Key('model-options'))),
            'applyModel': bounds(find.byKey(const Key('apply-model'))),
            'skillList': bounds(find.byKey(const Key('skill-list'))),
            'approval': bounds(find.byKey(const Key('approval-surface'))),
            'fileSort': bounds(find.byKey(const Key('workspace-file-sort'))),
            for (final part in ['preview', 'library', 'inspector'])
              'editor-$part': bounds(find.byKey(Key('composer-editor-$part'))),
          };
          final boundary = tester.renderObject<RenderRepaintBoundary>(
            find.byKey(const Key('parity-capture')),
          );
          await tester.runAsync(() async {
            final image = await boundary.toImage(pixelRatio: 1);
            final bytes = await image.toByteData(
              format: ui.ImageByteFormat.png,
            );
            dir.createSync(recursive: true);
            File('${dir.path}/$caseName-$state.png')
                .writeAsBytesSync(bytes!.buffer.asUint8List());
            image.dispose();
          });
        }
      }

      await capture('list');
      final swipeArea = tester.getRect(
        find.byKey(const Key('client-list-swipe')),
      );
      final listSwipe = await tester.startGesture(
        Offset(swipeArea.center.dx, swipeArea.top + 60),
      );
      await listSwipe.moveBy(const Offset(-45, 0));
      await tester.pump();
      await capture('list-swipe');
      await listSwipe.up();
      await tester.pumpAndSettle();
      expect(model.provider, Provider.codex);
      await tester.tap(find.byKey(const Key('new-chat')));
      await tester.pumpAndSettle();
      await capture('new-chat');
      await tester.tap(
        find.byTooltip(
          MaterialLocalizations.of(tester.element(find.byType(Dialog)))
              .closeButtonTooltip,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(repository.meta['title'] as String));
      await tester.pumpAndSettle();
      if (c == (390.0, 844.0, 'zh', 'light', 1.0)) {
        expect(
          tester.getRect(find.byKey(const Key('chat-header'))),
          const Rect.fromLTWH(0, 0, 390, 56),
        );
        expect(
          tester.getRect(find.byKey(const Key('chat-back'))),
          const Rect.fromLTWH(8, 4, 40, 48),
        );
        expect(
          tester.getRect(find.byKey(const Key('chat-client-icon'))),
          const Rect.fromLTWH(54, 18, 20, 20),
        );
        expect(
          tester.getTopLeft(find.byKey(const Key('chat-session-menu'))),
          const Offset(80, 4),
        );
        expect(find.text('已连接'), findsOneWidget);
      }
      await capture('chat');
      await tester.tap(find.byKey(const Key('composer-context')));
      await tester.pumpAndSettle();
      expect(
        find.text(c.$3 == 'zh' ? '使用占比 · 24.0%' : 'Context used · 24.0%'),
        findsOneWidget,
      );
      await capture('context-usage');
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('composer-model')));
      await tester.pumpAndSettle();
      final modelPicker = find.byKey(const Key('model-options'));
      expect(
        find.descendant(of: modelPicker, matching: find.text('GPT-6.2 Sol')),
        findsOneWidget,
      );
      await capture('model-settings');
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      repository.showFastCatalog = true;
      await model.loadModelCatalog(model.snapshot!, refresh: true);
      await tester.tap(find.byKey(const Key('composer-model')));
      await tester.pumpAndSettle();
      expect(find.text(c.$3 == 'zh' ? 'Fast 模式' : 'Fast mode'), findsOneWidget);
      await capture('model-fast');
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      repository.showFastCatalog = false;
      await model.loadModelCatalog(model.snapshot!, refresh: true);
      await tester.tap(find.byKey(const Key('composer-permissions')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('permission-ask')), findsOneWidget);
      await capture('permissions');
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await openComposerTool(tester, 'Skill');
      await tester.pumpAndSettle();
      expect(find.text('Review checklist'), findsOneWidget);
      await capture('skills');
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('chat-session-menu')));
      await tester.pumpAndSettle();
      await capture('session-menu');
      for (final (name, zh, en) in [
        ('rename', '修改聊天名称', 'Rename chat'),
        ('project', '项目', 'Projects'),
        ('section', '分区', 'Section'),
        ('details', '会话详情', 'Chat details'),
        ('archive', '停止任务并归档…', 'Stop and archive…'),
        ('delete', '永久删除…', 'Delete permanently…'),
      ]) {
        final label = c.$3 == 'zh' ? zh : en;
        final target = name == 'rename'
            ? find.byTooltip(label)
            : find.text(label);
        await Scrollable.ensureVisible(tester.element(target), alignment: .5);
        await tester.pumpAndSettle();
        await tester.tap(target);
        await tester.pumpAndSettle();
        await capture('session-menu-$name');
        tester.testTextInput.hide();
        await tester.tap(
          find.text(c.$3 == 'zh' ? '返回会话菜单' : 'Back to chat menu'),
        );
        await tester.pumpAndSettle();
      }

      for (final (name, zh, en) in [
        ('project', '项目', 'Projects'),
        ('section', '分区', 'Section'),
        ('delete', '永久删除…', 'Delete permanently…'),
      ]) {
        repository.bridgeOrganization = name != 'delete';
        repository.deletionRetry = name == 'delete';
        final target = find.text(c.$3 == 'zh' ? zh : en);
        await Scrollable.ensureVisible(tester.element(target), alignment: .5);
        await tester.pumpAndSettle();
        await tester.tap(target);
        await tester.pumpAndSettle();
        await capture(
          'session-menu-$name-${name == 'delete' ? 'retry' : 'bridge'}',
        );
        await tester.tap(
          find.text(c.$3 == 'zh' ? '返回会话菜单' : 'Back to chat menu'),
        );
        await tester.pumpAndSettle();
      }
      repository.bridgeOrganization = false;
      repository.deletionRetry = false;

      for (final state in ['available', 'no-channel', 'read-error']) {
        repository.notificationState = state;
        final target = find.text(
          c.$3 == 'zh' ? '聊天通知设置' : 'Chat notification settings',
        );
        await Scrollable.ensureVisible(tester.element(target), alignment: .5);
        await tester.pumpAndSettle();
        await tester.tap(target);
        await tester.pumpAndSettle();
        await capture('notifications-$state');
        await tester.tap(
          find.byTooltip(
            c.$3 == 'zh' ? '关闭通知设置' : 'Close notification settings',
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('chat-session-menu')));
        await tester.pumpAndSettle();
      }
      repository.notificationState = null;

      final sendManagement = find.text(
        c.$3 == 'zh' ? '发送管理' : 'Send management',
      );
      await tester.ensureVisible(sendManagement);
      await tester.pumpAndSettle();
      expect(sendManagement.hitTestable(), findsOneWidget);
      await tester.tap(sendManagement);
      await tester.pumpAndSettle();
      expect(
        find.text(c.$3 == 'zh' ? '消息管理' : 'Message management'),
        findsOneWidget,
      );
      expect(
        repository.reads.map((call) => call['resource']),
        contains('messageManagement'),
      );
      await capture('message-management');
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      for (final state in ['populated', 'native-error', 'read-error']) {
        repository.queueState = state;
        await tester.tap(find.byKey(const Key('chat-session-menu')));
        await tester.pumpAndSettle();
        await tester.ensureVisible(sendManagement);
        await tester.pumpAndSettle();
        await tester.tap(sendManagement);
        await tester.pumpAndSettle();
        await capture('message-management-$state');
        if (state == 'populated') {
          await tester.tap(find.text(c.$3 == 'zh' ? '编辑' : 'Edit').first);
          await tester.pumpAndSettle();
          await tester.enterText(
            find.byKey(const Key('queue-editor')),
            'Fixture edited follow-up.',
          );
          await tester.pumpAndSettle();
          await Scrollable.ensureVisible(
            tester.element(find.byKey(const Key('queue-editor'))),
            alignment: .5,
          );
          await tester.pumpAndSettle();
          await capture('message-management-editor');
          final discard = find.text(c.$3 == 'zh' ? '放弃编辑' : 'Discard edit');
          await Scrollable.ensureVisible(
            tester.element(discard),
            alignment: .5,
          );
          await tester.pumpAndSettle();
          await tester.tap(discard);
          await tester.pumpAndSettle();
        }
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
      }
      repository.queueState = null;

      repository.cliNetworkMode = true;
      repository.emit(await repository.snapshot(sessionA));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('chat-session-menu')));
      await tester.pumpAndSettle();
      await tapVisible(
        find.text(c.$3 == 'zh' ? '检查 CLI 网络' : 'Check CLI network'),
      );
      await tester.pumpAndSettle();
      await capture('cli-network');
      await tapVisible(
        find.text(c.$3 == 'zh' ? '等待任务结束后恢复…' : 'Recover after tasks finish…'),
      );
      await tester.pumpAndSettle();
      await capture('cli-network-recover-confirm');
      await tapVisible(find.text(c.$3 == 'zh' ? '返回检查结果' : 'Back to results'));
      await tester.pumpAndSettle();
      await tapVisible(
        find.text(c.$3 == 'zh' ? '检查强制恢复范围…' : 'Review force recovery scope…'),
      );
      await tester.pumpAndSettle();
      await capture('cli-network-force-confirm');
      await tapVisible(find.text(c.$3 == 'zh' ? '返回检查结果' : 'Back to results'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip(c.$3 == 'zh' ? '关闭' : 'Close'));
      await tester.pumpAndSettle();
      repository.cliNetworkMode = false;
      repository.emit(await repository.snapshot(sessionA));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip(c.$3 == 'zh' ? '新标签页' : 'New tab'));
      await tester.pumpAndSettle();
      await capture('new-tab');
      Future<void> chooseTool(WorkspaceTool tool) async {
        final option = find.byKey(ValueKey(('new-workspace-tool', tool)));
        await tester.ensureVisible(option);
        await tester.tap(option);
        await tester.pumpAndSettle();
      }

      await chooseTool(WorkspaceTool.files);
      final sort = find.byKey(const Key('workspace-file-sort'));
      await tester.ensureVisible(sort);
      await tester.tap(sort);
      await tester.pumpAndSettle();
      final bigger = find.text(c.$3 == 'zh' ? '大小降序' : 'Size descending').last;
      await tester.ensureVisible(bigger);
      await tester.tap(bigger);
      await tester.pumpAndSettle();
      if (find.text('hello.txt').evaluate().isEmpty) {
        await tester.scrollUntilVisible(
          find.text('hello.txt'),
          65,
          scrollable: find
              .descendant(
                of: find.byType(CustomScrollView),
                matching: find.byType(Scrollable),
              )
              .hitTestable()
              .last,
        );
      }
      expect(
        tester.getTopLeft(find.text('sample.txt')).dy,
        lessThan(tester.getTopLeft(find.text('hello.txt')).dy),
      );
      await capture('files-sorted');
      await tester.tap(find.text('hello.txt'));
      await tester.pumpAndSettle();
      await capture('file-preview');
      await tester.tap(
        find.byTooltip(c.$3 == 'zh' ? '全屏预览' : 'Full screen preview'),
      );
      await tester.pumpAndSettle();
      await capture('file-preview-full');
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(
        find.byTooltip(c.$3 == 'zh' ? '全屏预览' : 'Full screen preview'),
        findsOneWidget,
      );
      await tester.tap(
        find.byTooltip(c.$3 == 'zh' ? '关闭hello.txt标签页' : 'Close hello.txt tab'),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('notes'));
      await tester.pumpAndSettle();
      for (final entry in [
        ('readme.md', 'markdown-reading', 'markdown-source'),
        ('sample.py', 'source-syntax', 'source-wrapped'),
      ]) {
        await tester.ensureVisible(find.text(entry.$1));
        await tester.tap(find.text(entry.$1));
        await tester.pumpAndSettle();
        await capture(entry.$2);
        await tester.tap(
          find.text(
            entry.$1 == 'readme.md'
                ? (c.$3 == 'zh' ? '源代码' : 'Source code')
                : (c.$3 == 'zh' ? '自动换行' : 'Wrap lines'),
          ),
        );
        await tester.pumpAndSettle();
        await capture(entry.$3);
        await tester.tap(
          find.byTooltip(
            c.$3 == 'zh' ? '关闭${entry.$1}标签页' : 'Close ${entry.$1} tab',
          ),
        );
        await tester.pumpAndSettle();
      }
      await tapVisible(find.text('sample.png'));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();
      await capture('image-preview');
      final image = find.byWidgetPredicate(
        (widget) => widget is Image && widget.semanticLabel == 'sample.png',
      );
      await tester.tap(image);
      await tester.pumpAndSettle();
      await capture('image-viewer');
      await tester.tap(find.byTooltip(c.$3 == 'zh' ? '放大图片' : 'Zoom in'));
      await tester.pumpAndSettle();
      await capture('image-viewer-zoom');
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tester.tap(
        find.byTooltip(
          c.$3 == 'zh' ? '关闭sample.png标签页' : 'Close sample.png tab',
        ),
      );
      await tester.pumpAndSettle();
      await tapVisible(find.text('sample.pdf'));
      final pdf = tester.state<WorkspacePdfPreviewState>(
        find.byType(WorkspacePdfPreview),
      );
      for (
        var attempt = 0;
        attempt < 100 && !pdf.controller.isReady;
        attempt++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 40)),
        );
        await tester.pump();
      }
      expect(
        pdf.controller.isReady,
        isTrue,
        reason:
            'PDF texts ${tester.widgetList<Text>(find.byType(Text)).map((w) => w.data).toList()}, last read ${repository.reads.lastOrNull}',
      );
      await waitForPdfFixturePaint(
        tester,
        find.byKey(const Key('parity-capture')),
      );
      await capture('pdf-preview');
      await tester.tap(
        find.byTooltip(c.$3 == 'zh' ? '全屏预览' : 'Full screen preview'),
      );
      await tester.pumpAndSettle();
      await waitForPdfFixturePaint(
        tester,
        find.byKey(const Key('parity-capture')),
      );
      await capture('pdf-preview-full');
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tester.tap(
        find.byTooltip(
          c.$3 == 'zh' ? '关闭sample.pdf标签页' : 'Close sample.pdf tab',
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip(c.$3 == 'zh' ? '新标签页' : 'New tab'));
      await tester.pumpAndSettle();
      await chooseTool(WorkspaceTool.git);
      expect(find.text('Synthetic baseline'), findsOneWidget);
      await tester.tap(find.text(c.$3 == 'zh' ? '变更' : 'Changes'));
      await tester.pumpAndSettle();
      await capture('git-changes');
      await tester.tap(find.text(c.$3 == 'zh' ? '提交 · 1' : 'Commit · 1'));
      await tester.pumpAndSettle();
      await capture('git-commit-confirm');
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tester.tap(find.text(c.$3 == 'zh' ? '分支' : 'Branches'));
      await tester.pumpAndSettle();
      await capture('git-branches');
      for (final action in [
        ('创建分支', 'Create branch', 'git-branch-create'),
        ('切换', 'Switch', 'git-branch-switch'),
        ('合并到当前分支', 'Merge into current branch', 'git-branch-merge'),
      ]) {
        final button = find.text(c.$3 == 'zh' ? action.$1 : action.$2);
        if (button.evaluate().isEmpty) {
          await tester.scrollUntilVisible(
            button,
            100,
            scrollable: find
                .descendant(
                  of: find.byType(GitPanel),
                  matching: find.byWidgetPredicate(
                    (widget) =>
                        widget is Scrollable &&
                        widget.axisDirection == AxisDirection.down,
                  ),
                )
                .first,
          );
        }
        await tester.ensureVisible(button);
        await tester.pumpAndSettle();
        await tester.tap(button);
        await tester.pumpAndSettle();
        expect(find.byType(Dialog), findsOneWidget, reason: action.$3);
        await capture(action.$3);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
      }
      await tester.tap(find.text(c.$3 == 'zh' ? '历史' : 'History'));
      await tester.pumpAndSettle();
      await capture('git-history');
      await tester.tap(find.text('Synthetic baseline'));
      await tester.pumpAndSettle();
      expect(find.text('+2 / −0'), findsOneWidget);
      await capture('git-detail');
      await tester.tap(find.text('Synthetic baseline').last);
      await tester.pumpAndSettle();
      await capture('git-detail-expanded');
      await tester.tap(
        find.byTooltip(c.$3 == 'zh' ? '展开至完整高度' : 'Expand to full height'),
      );
      await tester.pumpAndSettle();
      await capture('git-detail-full');
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('workspace-floating-window')), findsNothing);
      expect(find.text('Synthetic baseline'), findsOneWidget);
      await tester.tap(find.byTooltip(c.$3 == 'zh' ? '新标签页' : 'New tab'));
      await tester.pumpAndSettle();
      await chooseTool(WorkspaceTool.terminal);
      await capture('terminal-direct');
      await tester.tap(find.byKey(const Key('terminal-input-mode')));
      await tester.pumpAndSettle();
      await capture('terminal-draft');
      await tester.enterText(
        find.byKey(const Key('terminal-draft-field')),
        'cd no',
      );
      await tester.tap(find.byKey(const Key('terminal-key-Tab')));
      await tester.pumpAndSettle();
      await capture('terminal-completion');
      await tester.ensureVisible(
        find.byTooltip(c.$3 == 'zh' ? '关闭终端标签页' : 'Close Terminal tab'),
      );
      await tester.tap(
        find.byTooltip(c.$3 == 'zh' ? '关闭终端标签页' : 'Close Terminal tab'),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip(c.$3 == 'zh' ? '新标签页' : 'New tab'));
      await tester.pumpAndSettle();
      await chooseTool(WorkspaceTool.sideChat);
      expect(find.text('Saved side chat'), findsOneWidget);
      await capture('side-chats');
      await tester.tap(find.byTooltip(c.$3 == 'zh' ? '新标签页' : 'New tab'));
      await tester.pumpAndSettle();
      await chooseTool(WorkspaceTool.subagents);
      await capture('subagents');
      await tester.tap(find.text('Researcher'));
      await tester.pumpAndSettle();
      await capture('subagent-detail');
      await tester.tap(
        find.byTooltip(c.$3 == 'zh' ? '展开至完整高度' : 'Expand to full height'),
      );
      await tester.pumpAndSettle();
      await capture('subagent-detail-full');
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('workspace-floating-window')), findsNothing);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('composer-panel')));
      await tester.pumpAndSettle();
      await capture('tools');
      await tester.tap(find.text(c.$3 == 'zh' ? '定制' : 'Customize'));
      await tester.pumpAndSettle();
      await capture('customize');
      if (c == (390.0, 844.0, 'zh', 'light', 1.0)) {
        final plan = find.byKey(const Key('customize-tool-plan'));
        final permissions = find.byKey(const Key('customize-tool-permissions'));
        final gesture = await tester.startGesture(tester.getCenter(plan));
        await tester.pump(const Duration(milliseconds: 330));
        await gesture.moveTo(
          tester.getCenter(permissions) + const Offset(5, 0),
        );
        await tester.pump();
        await gesture.up();
        await tester.pumpAndSettle();
        expect(model.composerPreferences.layout[ComposerZone.topLeft], [
          ComposerTool.panel,
          ComposerTool.permissions,
          ComposerTool.plan,
        ]);
        await tester.tap(find.byKey(const Key('composer-display-hidden')));
        await tester.pumpAndSettle();
        expect(
          model.composerPreferences.zoneOf(ComposerTool.plan),
          ComposerZone.panel,
        );
        expect(
          model.composerPreferences.style(ComposerTool.plan),
          ComposerDisplay.hidden,
        );
        final move = find.byKey(
          const ValueKey(('composer-move', ComposerZone.topLeft)),
        );
        await tester.ensureVisible(move);
        await tester.tap(move);
        await tester.pumpAndSettle();
        expect(
          model.composerPreferences.zoneOf(ComposerTool.plan),
          ComposerZone.topLeft,
        );
        expect(
          model.composerPreferences.style(ComposerTool.plan),
          ComposerDisplay.icon,
        );
        model.setComposerPreferences(
          computerA.id,
          model.composerPreferences.preset(single: false),
        );
      }
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      final context = tester.element(find.byKey(const Key('composer-panel')));
      openAppearanceSettings(context, model);
      await tester.pumpAndSettle();
      await capture('appearance');
      await Scrollable.ensureVisible(
        tester.element(find.byKey(const Key('appearance-conversation'))),
        alignment: 0,
      );
      await tester.pumpAndSettle();
      await capture('appearance-conversation');
      await Scrollable.ensureVisible(
        tester.element(find.byKey(const Key('appearance-reset'))),
        alignment: 1,
      );
      await tester.pumpAndSettle();
      await capture('appearance-reading');
      await tester.binding.handlePopRoute();
      repository.showQuota = true;
      await model.loadChatQuota(model.snapshot!, refresh: true);
      await tester.pumpAndSettle();
      final quota = find.byKey(const Key('composer-quota'));
      await tester.ensureVisible(quota);
      await tester.tap(quota);
      await tester.pumpAndSettle();
      final dialog = find.byType(Dialog);
      expect(
        find.descendant(of: dialog, matching: find.text('0%')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: dialog, matching: find.text('—')),
        findsOneWidget,
      );
      await capture('quota');
      await tester.tap(find.text('Fixture Codex quota'));
      await tester.pumpAndSettle();
      expect(find.text(c.$3 == 'zh' ? '已用 100%' : 'Used 100%'), findsOneWidget);
      expect(
        find.text(
          c.$3 == 'zh' ? '共用模型：GPT-6.2 Sol' : 'Shared models: GPT-6.2 Sol',
        ),
        findsOneWidget,
      );
      await capture('quota-expanded');
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      openHistoryCleanup(context, model);
      await tester.pumpAndSettle();
      await capture('history-cleanup');
      await tapVisible(find.text('Studio'));
      await tester.pumpAndSettle();
      await capture('history-cleanup-dates');
      await tapVisible(find.text('2026-11-25'));
      await tapVisible(find.text('2026-11-22'));
      await tester.pumpAndSettle();
      final nextCleanup = find.text(c.$3 == 'zh' ? '下一步' : 'Next');
      await tester.ensureVisible(nextCleanup);
      await tester.pumpAndSettle();
      await tapVisible(nextCleanup);
      await tester.pumpAndSettle();
      expect(
        find.text(c.$3 == 'zh' ? '确认清理' : 'Confirm cleanup'),
        findsOneWidget,
      );
      await capture('history-cleanup-confirm');
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(repository.clearedDateRanges, isEmpty);
      repository.showArchive = true;
      showHistoryTransferUsage(context, model, computerA);
      await tester.pumpAndSettle();
      await capture('history-usage');
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      openHistoryTransfer(context, model, computerA);
      await tester.pumpAndSettle();
      await capture('history-selection');
      await tapVisible(
        find.text(c.$3 == 'zh' ? '全选当前 Agent' : 'Select all in this Agent'),
      );
      await tester.pumpAndSettle();
      await capture('history-selected');
      await tapVisible(
        find.text(c.$3 == 'zh' ? '查看下载量' : 'Review download size'),
      );
      await tester.pumpAndSettle();
      expect(model.archiveProgress?.state, 'ready');
      await capture('history-ready');
      repository.meteredArchive = true;
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();
      await capture('history-metered');
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      openHistoryTransfer(context, model, computerA);
      await tester.pumpAndSettle();
      await tapVisible(find.text(c.$3 == 'zh' ? '调整选择' : 'Adjust selection'));
      await tester.pumpAndSettle();
      expect(
        find.text(c.$3 == 'zh' ? '已选择 2 个' : '2 selected'),
        findsOneWidget,
      );
      expect(repository.preparedSelections, hasLength(1));
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      repository.transferState = 'paused';
      model.revealArchivePanel();
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();
      await capture('history-paused');
      await tapVisible(
        find.byTooltip(c.$3 == 'zh' ? '收起下载浮窗' : 'Collapse download panel'),
      );
      await tester.pumpAndSettle();
      await capture('history-compact');
      openHistoryTransfer(context, model, computerA);
      await tester.pumpAndSettle();
      expect(find.byType(Dialog), findsNothing);
      expect(
        find.byTooltip(c.$3 == 'zh' ? '收起下载浮窗' : 'Collapse download panel'),
        findsOneWidget,
      );
      for (final reason in ['space', 'error']) {
        repository.transferReason = reason;
        await tester.pump(const Duration(seconds: 2));
        await tester.pumpAndSettle();
        await capture('history-paused-$reason');
      }
      repository.transferReason = '';
      for (final state in ['preparing', 'completed', 'prepare-error']) {
        repository.transferState = state;
        repository.transferError = state == 'prepare-error'
            ? 'Synthetic preparation failed'
            : '';
        // Opening the panel re-reads the saved local task, including a terminal state.
        model.revealArchivePanel();
        await tester.pump();
        if (state == 'preparing') {
          await tester.pump(const Duration(milliseconds: 200));
        } else {
          await tester.pumpAndSettle();
        }
        await capture('history-$state');
      }
      repository.transferState = null;
      model.revealArchivePanel();
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();
      repository.showArchive = false;
      expect(repository.transferControls, [HistoryTransferControl.adjust]);
      expect(repository.preparedSelections.single.length, 2);
      repository.chatState = 'long-process';
      await model.refreshSessionHistory();
      await tester.pumpAndSettle();
      await capture('long-process-collapsed');
      final completionRows = find.byType(TurnCompletionRow);
      if (completionRows.evaluate().isEmpty) {
        await tester.scrollUntilVisible(
          completionRows,
          180,
          scrollable: find
              .descendant(
                of: find.byKey(const Key('chat-transcript')),
                matching: find.byType(Scrollable),
              )
              .first,
        );
      }
      final completed = completionRows.first;
      final disclosure = find.descendant(
        of: completed,
        matching: find.byType(TextButton),
      );
      Future<void> revealProcess() async {
        await tester.ensureVisible(completed);
        await tester.pumpAndSettle();
        expect(disclosure.hitTestable(), findsOneWidget);
      }

      await revealProcess();
      final processAnchor = tester.getTopLeft(completed).dy;
      await tester.tap(disclosure);
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(completed).dy, closeTo(processAnchor, 2));
      expect(
        model.transcriptMessages.where(
          (row) => jsonDecode(row.metadata)['kind'] == 'commandExecution',
        ),
        hasLength(45),
      );
      await revealProcess();
      await capture('long-process-expanded');
      await tester.tap(disclosure);
      await tester.pumpAndSettle();
      repository.chatState = null;
      if (find.byKey(const Key('chat-return-latest')).evaluate().isNotEmpty) {
        await tester.tap(find.byKey(const Key('chat-return-latest')));
        await tester.pumpAndSettle();
      }
      for (final state
          in (repository.fixture['chatStates'] as Map).keys.cast<String>()) {
        repository.chatState = state;
        repository.emit(await repository.snapshot(sessionA));
        await tester.pump(const Duration(milliseconds: 250));
        if (find.byKey(const Key('chat-return-latest')).evaluate().isNotEmpty) {
          await tester.tap(find.byKey(const Key('chat-return-latest')));
          await tester.pump(const Duration(milliseconds: 100));
        }
        if (state.startsWith('approval-')) {
          expect(
            model.canStopComposer,
            isTrue,
            reason:
                '$state: foreground=${model.foreground} authenticated=${model.authenticated} fresh=${model.fresh} connected=${model.snapshot?.connected} running=${model.snapshot?.running} stop=${model.snapshot?.capabilities.stop} busy=${model.busy} pending=${model.pending.length}',
          );
          final position = tester
              .state<ScrollableState>(
                find
                    .descendant(
                      of: find.byKey(const Key('chat-transcript')),
                      matching: find.byType(Scrollable),
                    )
                    .first,
              )
              .position;
          expect(
            position.pixels,
            closeTo(position.minScrollExtent, 1),
            reason: 'New approvals remain visible while following the live end',
          );
          expect(
            find.descendant(
              of: find.byKey(const Key('chat-transcript')),
              matching: find.byType(ApprovalPage),
            ),
            findsOneWidget,
          );
        } else if (state == 'running') {
          expect(model.canStopComposer, isTrue);
        } else if (state == 'failed') {
          expect(
            find.text('Fixture could not read the example.'),
            findsOneWidget,
          );
        }
        await capture(state);
      }
      repository.chatState = null;
      repository.showOffline = true;
      unawaited(model.backToSessions());
      await tester.pumpAndSettle();
      unawaited(model.openSession(sessionA));
      await tester.pumpAndSettle();
      expect(model.snapshot?.session, sessionA);
      repository.interruptForOffline();
      await tester.pump(const Duration(milliseconds: 250));
      await tester.pumpAndSettle(
        const Duration(milliseconds: 100),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 5),
      );
      expect(model.isReadingOffline, isTrue);
      expect(
        tester
            .widget<TextField>(find.byKey(const Key('composer')))
            .decoration!
            .hintText,
        c.$3 == 'zh' ? '离线撰写草稿' : 'Write an offline draft',
      );
      expect(
        find.text(c.$3 == 'zh' ? '存入待发' : 'Save to outbox'),
        findsOneWidget,
      );
      expect(model.canStoreOfflineMessage, isFalse);
      await capture('offline-hot-reader');
      repository.savedInspections = true;
      final hotReads = repository.reads.length;
      for (final tool in ['model', 'quota', 'context']) {
        await tester.ensureVisible(find.byKey(Key('composer-$tool')));
        await tester.tap(find.byKey(Key('composer-$tool')));
        await tester.pumpAndSettle();
        expect(
          find.textContaining(c.$3 == 'zh' ? '最后同步 ·' : 'Last synced ·'),
          findsOneWidget,
        );
        await capture('offline-hot-$tool');
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
      }
      expect(repository.reads.length, hotReads);
      repository.savedInspections = false;
      openLocalHistorySettings(
        tester.element(find.byKey(const Key('composer-panel'))),
        model,
        Strings(Locale(c.$3)),
        [computerA],
      );
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(ListTile, 'Studio'));
      await tester.pumpAndSettle();
      await capture('offline-list');
      await tester.tap(find.text('检查连接流程').last);
      await tester.pumpAndSettle();
      expect(
        find.textContaining(c.$3 == 'zh' ? '只读' : 'Read only'),
        findsOneWidget,
      );
      await capture('offline-reader');
      final coldReads = repository.reads.length;
      await tester.tap(find.byTooltip(c.$3 == 'zh' ? '设置' : 'Settings'));
      await tester.pumpAndSettle();
      await capture('offline-appearance');
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      for (final entry in {
        'context': 'offline-context',
        'model': 'offline-model',
        'quota': 'offline-quota',
      }.entries) {
        await tester.tap(find.byKey(Key('composer-${entry.key}')));
        await tester.pumpAndSettle();
        expect(
          find.text(c.$3 == 'zh' ? '本机暂无记录' : 'No local record yet.'),
          findsOneWidget,
        );
        await capture(entry.value);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
      }
      repository.savedInspections = true;
      for (final tool in ['model', 'quota', 'context']) {
        await tester.ensureVisible(find.byKey(Key('composer-$tool')));
        await tester.tap(find.byKey(Key('composer-$tool')));
        await tester.pumpAndSettle();
        expect(
          find.textContaining(c.$3 == 'zh' ? '最后同步 ·' : 'Last synced ·'),
          findsOneWidget,
        );
        await capture('offline-saved-$tool');
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
      }
      await tester.tap(find.byKey(const Key('composer-panel')));
      await tester.pumpAndSettle();
      await capture('offline-tools');
      await tester.tap(find.text(c.$3 == 'zh' ? '定制' : 'Customize'));
      await tester.pumpAndSettle();
      await capture('offline-customize');
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(repository.reads.length, coldReads);

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(
        repository.writes.every(
          (request) =>
              (request.$1 == SessionCommand.cliNetwork &&
                  request.$2['action'] == 'forcePreview') ||
              (request.$1 == SessionCommand.terminal &&
                  const {
                    'open',
                    'resize',
                    'complete',
                  }.contains(request.$2['action'])),
        ),
        isTrue,
      );
      expect(
        repository.writes.where((request) => request.$2['action'] == 'open'),
        hasLength(1),
      );
      expect(
        repository.writes
            .where((request) => request.$2['action'] == 'complete')
            .single
            .$2,
        containsPair('text', 'cd no'),
      );
      if (const bool.fromEnvironment('PARITY_CAPTURE')) {
        File('${dir.path}/$caseName.json').writeAsStringSync(
          const JsonEncoder.withIndent('  ').convert({
            'commit': commit,
            'case': caseName,
            'states': states,
            'reads': repository.reads,
            'writes': [
              for (final request in repository.writes)
                {'command': request.$1.name, 'parameters': request.$2},
            ],
          }),
        );
      }
      await tester.pumpWidget(const SizedBox.shrink());
      model.dispose();
      await tester.pump();
      debugDisableShadows = oldShadows;
    });
  }
}
