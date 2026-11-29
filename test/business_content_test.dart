import 'dart:convert';
import 'dart:async';

import 'package:bridge_mobile/ui/business/content_preview.dart';
import 'package:bridge_mobile/ui/business/bridge_markdown.dart';
import 'package:bridge_mobile/ui/business/source_code_view.dart';
import 'package:bridge_mobile/ui/business/markdown_links.dart';
import 'package:bridge_mobile/ui/business/message_content.dart';
import 'package:bridge_mobile/ui/business/output_directives.dart';
import 'package:bridge_mobile/ui/business/appearance_settings.dart';
import 'package:bridge_mobile/ui/business/approval_page.dart';
import 'package:bridge_mobile/ui/business/common.dart';
import 'package:bridge_mobile/data/bridge_repository.dart';
import 'package:bridge_mobile/data/bridge_types.dart';
import 'package:flutter/material.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:markdown/markdown.dart' as md;

import 'support/fake_repository.dart';

void main() {
  testWidgets('Markdown uses the available line width and native selection', (
    tester,
  ) async {
    String? selected;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SelectionArea(
            onSelectionChanged: (value) => selected = value?.plainText,
            child: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: 160,
                child: BridgeMarkdown(
                  data: 'abcdefghij',
                  styleSheet: MarkdownStyleSheet(
                    p: const TextStyle(
                      fontFamily: 'Ahem',
                      fontSize: 16,
                      height: 1.8,
                      letterSpacing: 0,
                    ),
                  ),
                  onTapLink: (_, _, _) {},
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.getSize(find.text('abcdefghij')).height, closeTo(28.8, 1));
    expect(find.byType(EditableText), findsNothing);
    await tester.longPress(find.text('abcdefghij'));
    await tester.pumpAndSettle();
    expect(selected, 'abcdefghij');
  });

  test('appearance uses the pinned Bridge contrast colors without recoloring the accent', () {
    for (final value in [
      ('#4664ed', 0xff4664ed, 0xff627bf0, Colors.white),
      ('#24836b', 0xff24836b, 0xff3a8f7a, Colors.white),
      ('#ffffff', 0xff737373, 0xffffffff, Colors.black),
      ('#000000', 0xff000000, 0xff8c8c8c, Colors.white),
      ('#d77b37', 0xffac622c, 0xffd77b37, Colors.black),
    ]) {
      final appearance = ChatAppearance({'accent': value.$1});
      expect(appearance.readableAccent(false), Color(value.$2));
      expect(appearance.readableAccent(true), Color(value.$3));
      expect(appearance.actionInk, value.$4);
    }
    final base = ThemeData();
    expect(
      const ChatAppearance({'density': 'relaxed'}).apply(base).visualDensity,
      base.visualDensity,
    );
  });
  testWidgets(
    'Markdown opens web links only after a tap and leaves external images unloaded',
    (tester) async {
      final opened = <String>[];
      const channel = MethodChannel('dev.waken.bridge_mobile/links');
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
        call,
      ) async {
        opened.add((call.arguments as Map)['url'] as String);
        return true;
      });
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          null,
        ),
      );
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: SourcePreviewPage(
              title: 'links.md',
              text: '[Documentation](https://example.test/docs)\n\n![Diagram](https://example.test/chart.png)\n\n[Local](file:///private/example)',
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(opened, isEmpty);
      expect(find.byType(Image), findsNothing);
      await tester.tap(find.text('Documentation'));
      await tester.pumpAndSettle();
      expect(opened, isEmpty);
      expect(find.text('example.test'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(opened, isEmpty);
      await tester.tap(find.text('Documentation'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Diagram'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      expect(opened, [
        'https://example.test/docs',
        'https://example.test/chart.png',
      ]);
      expect(markdownWebLink('file:///private/example'), isNull);
      expect(markdownWebLink('javascript:alert(1)'), isNull);
      expect(markdownWebLink('codex://threads/example'), isNull);
      expect(markdownWebLink('/api/auth'), isNull);
    },
  );

  test(
    'source selection keeps original Unicode tabs and mixed line endings',
    () {
      const source = 'alpha\tβ🙂\r\n/* first\nsecond */\r\tend';
      final document = SourceDocument(source);
      expect(
        document.selection(
          TextSelection(baseOffset: 0, extentOffset: document.text.length),
        ),
        source,
      );
      final start = document.text.indexOf('β'),
          end = document.text.indexOf('second') + 6;
      expect(
        document.selection(TextSelection(baseOffset: end, extentOffset: start)),
        'β🙂\r\n/* first\nsecond',
      );
      final spans = SourceDocument('/* first\nsecond */\nconst x = "value";')
          .syntax('example.js', false);
      final flattened = <(String, Color?)>[];
      void visit(TextSpan span, Color? inherited) {
        final color = span.style?.color ?? inherited;
        if (span.text != null) flattened.add((span.text!, color));
        for (final child in span.children ?? <InlineSpan>[]) {
          visit(child as TextSpan, color);
        }
      }

      for (final span in spans) {
        visit(span, null);
      }
      expect(
        flattened.where((part) => part.$1.contains('second')).single.$2,
        const Color(0xff687787),
      );
      expect(
        flattened.map((part) => part.$1).join(),
        '/* first\nsecond */\nconst x = "value";',
      );
    },
  );

  testWidgets(
    'source selection copies across lines without gutter text and survives wrapping',
    (tester) async {
      const source = 'alpha\tβ\r\nsecond\nlast';
      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied = (call.arguments as Map)['text'] as String;
          }
          if (call.method == 'Clipboard.hasStrings') return {'value': true};
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: SourcePreviewPage(title: 'example.js', text: source),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final selectable = find.byKey(const Key('source-selection'));
      await tester.longPress(selectable);
      await tester.pumpAndSettle();
      final editor = tester.state<EditableTextState>(
        find.descendant(of: selectable, matching: find.byType(EditableText)),
      );
      editor.selectAll(SelectionChangedCause.toolbar);
      await tester.pumpAndSettle();
      editor.showToolbar();
      await tester.pumpAndSettle();
      final copy = find.text('Copy').last;
      await tester.tap(copy);
      await tester.pumpAndSettle();
      expect(copied, source);
      await tester.tap(find.text('Wrap lines'));
      await tester.pumpAndSettle();
      expect(find.text('Original line width'), findsOneWidget);
      expect(
        tester.widget<SelectableText>(selectable).textSpan!.toPlainText(),
        SourceDocument(source).text,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('Markdown remembers its mode and independent reading position', (
    tester,
  ) async {
    final model = BridgeViewModel(FakeRepository());
    await model.initialize();
    await model.selectComputer(computerA);
    await model.openSession(sessionA);
    final scope = SessionBusiness(model, model.snapshot!);
    model.editDraft('Keep this draft');
    final source = List.generate(
      80,
      (index) => '# Heading $index\n\nParagraph $index.',
    ).join('\n\n');
    Future<void> show(String key, {int line = 1}) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SourcePreviewPage(
              key: ValueKey(key),
              title: '/demo/readme.md',
              text: source,
              scope: scope,
              line: line,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    await show('first');
    expect(find.text('Reading'), findsOneWidget);
    expect(find.text('Copy'), findsOneWidget);
    final reading = find.byType(BridgeMarkdown);
    final scrollView = find.ancestor(
      of: reading,
      matching: find.byType(SingleChildScrollView),
    );
    final scroll = tester
        .widget<SingleChildScrollView>(scrollView.first)
        .controller!;
    await tester.drag(scrollView.first, const Offset(0, -260));
    await tester.pumpAndSettle();
    final position = scroll.offset;
    expect(position, greaterThan(0));
    await tester.tap(find.text('Source code'));
    await tester.pumpAndSettle();
    expect(model.presentation['fileMarkdownMode'], 'source');
    await tester.tap(find.text('Reading'));
    await tester.pumpAndSettle();
    expect(scroll.offset, closeTo(position, .01));
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String;
        }
        return null;
      },
    );
    await tester.tap(find.text('Copy'));
    await tester.pump();
    expect(copied, source);
    await tester.pump(const Duration(seconds: 3));
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      null,
    );
    await tester.tap(find.text('Source code'));
    await tester.pumpAndSettle();
    await show('reopen');
    expect(find.byType(BridgeMarkdown), findsNothing);
    await tester.tap(find.text('Reading'));
    await tester.pumpAndSettle();
    await show('reference', line: 4);
    expect(find.byType(BridgeMarkdown), findsNothing);
    expect(model.presentation['fileMarkdownMode'], 'reading');
    expect(model.draftText, 'Keep this draft');
    await tester.pumpWidget(const SizedBox.shrink());
    model.dispose();
    await tester.pump();
  });

  testWidgets('business errors hide native traces and keep retry reachable', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    var retried = false;
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('zh'),
        supportedLocales: const [Locale('en'), Locale('zh')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        home: Scaffold(
          body: BusinessLoading(
            error:
                'AnyhowException(Relay connection: access_denied\n\nStack backtrace:\n${List.filled(80, '   0: secret-diagnostic').join('\n')})',
            retry: () => retried = true,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('访问被拒绝'), findsOneWidget);
    expect(find.textContaining('secret-diagnostic'), findsNothing);
    await tester.ensureVisible(find.text('重新读取'));
    await tester.tap(find.text('重新读取'));
    expect(retried, isTrue);
    expect(tester.takeException(), isNull);
  });

  for (final language in ['en', 'zh']) {
    testWidgets(
      'appearance controls fit a narrow screen with large $language text',
      (tester) async {
        tester.view.physicalSize = const Size(320, 640);
        tester.view.devicePixelRatio = 1;
        tester.platformDispatcher.textScaleFactorTestValue = 2;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        final state = BridgeViewModel(FakeRepository());
        await state.initialize();
        await tester.pumpWidget(
          MaterialApp(
            locale: Locale(language),
            supportedLocales: const [Locale('en'), Locale('zh')],
            localizationsDelegates: GlobalMaterialLocalizations.delegates,
            home: AppearanceSettingsPage(model: state),
          ),
        );
        await tester.pumpAndSettle();
        await tester.scrollUntilVisible(
          find.byType(DropdownButton<String>).first,
          120,
        );
        await tester.tap(find.byType(DropdownButton<String>).first);
        await tester.pumpAndSettle();
        await tester.tap(find.text(language == 'zh' ? '深色' : 'Dark').last);
        await tester.pumpAndSettle();
        expect(state.theme, 'dark');
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        state.dispose();
      },
    );
  }

  testWidgets(
    'approval preserves offered decisions and the original wire identifier',
    (tester) async {
      final repository = _ApprovalRepository();
      final state = BridgeViewModel(repository);
      await state.initialize();
      await state.selectComputer(computerA);
      final request = ApprovalRequest(
        id: '17',
        wireId: '17',
        fingerprint: 'request-version',
        kind: ApprovalKind.command,
        title: 'Run command',
        detail: '',
        supported: true,
        canAccept: true,
        canDecline: true,
        questions: const [],
        metadata: jsonEncode({
          'method': 'item/commandExecution/requestApproval',
          'params': {
            'availableDecisions': ['acceptForSession', 'decline'],
          },
        }),
      );
      final original = snapshotFor(sessionA, approvals: [request]);
      repository.onSnapshot = (_) async => original;
      await state.openSession(sessionA);
      await tester.pumpWidget(
        MaterialApp(
          home: ApprovalPage(
            model: state,
            snapshot: original,
            request: request,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Allow once'), findsNothing);
      await tester.tap(find.text('Allow for this chat'));
      await tester.pumpAndSettle();
      expect(repository.response?['requestId'], 17);
      expect(repository.response?['response'], {
        'decision': 'acceptForSession',
      });
      expect(
        repository.response?['expectedRequestFingerprint'],
        'request-version',
      );
      await tester.pumpWidget(const SizedBox.shrink());
      state.dispose();
    },
  );

  test('read markers reject another account and late verification after a new list', () async {
    final repository = FakeRepository();
    final state = BridgeViewModel(repository);
    await state.initialize();
    await state.selectComputer(computerA);
    await state.markSessionRead(sessionA, true);
    expect(state.isSessionRead(sessionA), isTrue);
    final delayed = Completer<SessionSnapshot>();
    repository.onSnapshot = (_) => delayed.future;
    await state.refreshSessions();
    expect(state.isSessionRead(sessionA), isFalse);
    repository.onSnapshot = (s) async => snapshotFor(s, account: 'account-b');
    await state.refreshSessions();
    await Future<void>.delayed(Duration.zero);
    delayed.complete(snapshotFor(sessionA));
    await Future<void>.delayed(Duration.zero);
    expect(state.isSessionRead(sessionA), isFalse);
    await state.markSessionRead(sessionA, true);
    expect(state.isSessionRead(sessionA), isTrue);
    repository.onSessions = (_, _, _, _) async => const SessionPage(
      sessions: [
        SessionSummary(
          session: sessionA,
          title: 'Changed',
          cwd: '/work/bridge',
          updatedAt: '2026-11-10',
          status: 'idle',
          backend: 'desktop',
        ),
      ],
      notice: '',
      nextOffset: null,
    );
    await state.refreshSessions();
    expect(state.isSessionRead(sessionA), isFalse);
    state.dispose();
    await Future<void>.delayed(Duration.zero);
  });

  test('visibility preferences preserve user and error content', () {
    const value = ChatAppearance({
      'showReasoning': false,
      'showProcess': false,
      'messageSize': 99,
      'codeSize': 1,
    });
    expect(value.visible('user', {'phase': 'commentary'}), isTrue);
    expect(value.visible('error', {'kind': 'reasoning'}), isTrue);
    expect(value.visible('reasoning', {}), isFalse);
    expect(value.visible('assistant', {'kind': 'reasoning'}), isFalse);
    expect(value.visible('assistant', {'phase': 'commentary'}), isFalse);
    expect(value.visible('assistant', {}), isTrue);
    expect(value.fontSize, 32);
    expect(value.codeSize, 8);
  });

  test(
    'output directives preserve Windows paths and reject malformed actions',
    () {
      final comment = readOutputDirective(
        r'::code-comment{title="[P1] Fix" body="Use \"quoted\" values" file="D:\work\x.dart" start=21 end=23 priority=1}',
        0,
      )!;
      expect(comment['attributes']['file'], r'D:\work\x.dart');
      expect(comment['attributes']['body'], 'Use "quoted" values');
      for (final value in [
        ':codex-followup[Run]{prompt="a" prompt="b"}',
        ':codex-followup[Run]{prompt="a" url="https://example.test"}',
        '::code-comment{title="x" body="y" file="z" start=3 end=2}',
        '::code-comment{title="x" body="y" file="z" priority=4}',
        ':codex-file-citation{path="x" artifact_kind=1}',
      ]) {
        expect(readOutputDirective(value, 0), isNull, reason: value);
      }
      expect(
        readOutputDirective(
          ':codex-followup[Run]{prompt="${List.filled(65536, 'x').join()}"}',
          0,
        ),
        isNull,
      );
      final code = md.markdownToHtml(
        '`:codex-followup[Run]{prompt="echo x"}`',
        inlineSyntaxes: [OutputDirectiveSyntax()],
      );
      expect(code, contains('<code>'));
      expect(code, isNot(contains('bridge-directive')));
    },
  );

  testWidgets(
    'follow-up fills a draft callback without executing and review opens the supplied line',
    (tester) async {
      String? prompt;
      (String, int)? location;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: RichMessageText(
                text: ':codex-followup[Inspect]{prompt="Inspect only"}\n\n::code-comment{title="Finding" body="Check this line" file="src/main.dart" start=24 priority=2}',
                onPrompt: (value) => prompt = value,
                onFile: (path, line) => location = (path, line),
              ),
            ),
          ),
        ),
      );
      expect(prompt, isNull);
      await tester.tap(find.text('Inspect'));
      expect(prompt, 'Inspect only');
      await tester.tap(find.text('src/main.dart:24'));
      expect(location, ('src/main.dart', 24));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'source preview positions the requested line under large text scaling',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(1.5)),
            child: child!,
          ),
          home: SourcePreviewPage(
            title: 'sample.dart',
            text: List.generate(500, (i) => 'line ${i + 1}').join('\n'),
            line: 240,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('240'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  test(
    'HTML is confined to an opaque sandbox and Mermaid cannot inject a script',
    () {
      final html = isolatedPreviewHtml(
        '<script>fetch("https://example.test")</script><iframe src="file:///private"></iframe>',
      );
      expect(html, contains('sandbox="allow-scripts"'));
      expect(html, isNot(contains('allow-same-origin')));
      expect(html, contains("worker-src 'none'"));
      expect(html, contains("frame-src 'none'"));
      expect(
        () => isolatedPreviewHtml('a' * (512 * 1024 + 1)),
        throwsStateError,
      );
      expect(html, contains("connect-src 'none'"));
      expect(html, isNot(contains('<script>fetch')));
      final diagram = isolatedPreviewHtml(
        '</pre><script>alert(1)</script>',
        renderer: 'window.mermaid={initialize:function(){}}',
        nonce: 'fixture',
      );
      expect(diagram, contains('&lt;/pre&gt;&lt;script&gt;'));
      expect(diagram, contains('securityLevel:"strict"'));
      expect(diagram, isNot(contains('<script>alert')));
    },
  );

  test(
    'quotes survive draft reload, remain removable and are account scoped',
    () async {
      final repository = FakeRepository();
      final state = BridgeViewModel(repository);
      await state.initialize();
      await state.selectComputer(computerA);
      await state.openSession(sessionA);
      state.addQuote('alpha\nbeta', 'source-a');
      state.editDraft('Reply');
      expect(state.composedText, '> alpha\n> beta\n\nReply');
      await state.flushDraft();
      await state.openSession(sessionA);
      expect(state.quotes.single['source'], 'source-a');
      repository.onSnapshot = (session) async =>
          snapshotFor(session, account: 'account-b');
      await state.openSession(sessionA);
      expect(state.quotes, isEmpty);
      expect(
        repository.drafts.values.any(
          (d) => jsonDecode(d.options)['quotes'] is List,
        ),
        isTrue,
      );
      state.dispose();
      await Future<void>.delayed(Duration.zero);
    },
  );
}

class _ApprovalRepository extends FakeRepository {
  Map<String, Object?>? response;
  @override
  Future<BusinessReply> sessionCommand(
    SessionSnapshot snapshot,
    String id,
    SessionCommand command,
    Map<String, Object?> parameters,
  ) async {
    response = parameters;
    return BusinessReply(
      outcome: OperationOutcome(
        kind: OutcomeKind.accepted,
        message: '',
        id: id,
      ),
      data: '{}',
    );
  }
}
