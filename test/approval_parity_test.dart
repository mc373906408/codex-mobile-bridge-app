import 'dart:convert';

import 'package:bridge_mobile/app.dart';
import 'package:bridge_mobile/data/bridge_repository.dart';
import 'package:bridge_mobile/ui/business/approval_page.dart';
import 'package:bridge_mobile/ui/design/selection_controls.dart';
import 'package:bridge_mobile/viewmodels/bridge_view_model.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_repository.dart';

void main() {
  testWidgets(
    'MCP fields preserve native response types and require valid input',
    (tester) async {
      final repository = _ApprovalFixture([
        _request('mcpServer/elicitation/request', {
          'message': 'Synthetic review',
          'requestedSchema': {
            'properties': {
              'label': {'type': 'string', 'title': 'Review label'},
              'level': {
                'type': 'string',
                'title': 'Detail level',
                'enum': ['brief', 'full'],
                'enumNames': ['Brief', 'Full'],
              },
              'includeNotes': {'type': 'boolean', 'title': 'Include notes'},
              'count': {'type': 'integer', 'title': 'Sample count'},
            },
            'required': ['label', 'level', 'count'],
          },
        }, 'mcp-fields'),
      ]);
      final model = await _showChat(tester, repository);
      Future<void> tap(Finder finder) async {
        await Scrollable.ensureVisible(tester.element(finder), alignment: .5);
        await tester.pumpAndSettle();
        await tester.tap(finder);
        await tester.pumpAndSettle();
      }

      await tap(find.text('Allow once'));
      expect(repository.calls, isEmpty);
      await tester.ensureVisible(find.byKey(const ValueKey('mcp-label')));
      await tester.enterText(
        find.byKey(const ValueKey('mcp-label')),
        'Fixture',
      );
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pumpAndSettle();
      await tap(find.byType(DropdownButton<int>));
      await tap(find.text('Full').last);
      await tap(find.byType(BridgeCheckbox));
      await tester.ensureVisible(find.byKey(const ValueKey('mcp-count')));
      await tester.enterText(find.byKey(const ValueKey('mcp-count')), '1.5');
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pumpAndSettle();
      await tap(find.text('Allow once'));
      expect(repository.calls, isEmpty);
      await tester.enterText(find.byKey(const ValueKey('mcp-count')), '3');
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pumpAndSettle();
      await tap(find.bySemanticsLabel('Increase Sample count'));
      expect(
        tester
            .widget<TextField>(find.byKey(const ValueKey('mcp-count')))
            .controller!
            .text,
        '4',
      );
      await tap(find.bySemanticsLabel('Decrease Sample count'));
      expect(repository.calls, isEmpty);
      await tap(find.text('Allow once'));
      expect(repository.calls.single['response'], {
        'action': 'accept',
        'content': {
          'label': 'Fixture',
          'level': 'full',
          'includeNotes': true,
          'count': 3,
        },
      });
      expect(repository.sends, 0);
      await _closeChat(tester, model);
    },
  );
  testWidgets('accepting a plan does not reopen chat or submit twice', (
    tester,
  ) async {
    final repository = _ApprovalFixture([_plan]);
    final model = await _showChat(tester, repository);
    model.setDraftOption('workMode', 'plan');
    final composer = find.byKey(const Key('composer'));
    await tester.enterText(composer, 'Unsent conversation');
    final editor = tester.widget<TextField>(composer).controller!;
    editor.selection = const TextSelection.collapsed(offset: 3);
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    final transcript = find.byKey(const Key('chat-transcript'));
    final card = find.byType(ApprovalPage);
    expect(find.descendant(of: transcript, matching: card), findsOneWidget);
    expect(find.text('Plan ready'), findsOneWidget);
    expect(find.text('Synthetic plan body'), findsNothing);
    await tester.ensureVisible(find.text('View plan'));
    await tester.tap(find.text('View plan'));
    await tester.pumpAndSettle();
    expect(
      find.text('Synthetic plan body', findRichText: true),
      findsOneWidget,
    );
    expect(repository.calls, isEmpty);

    final execute = find.widgetWithText(
      FilledButton,
      'Execute the current plan',
    );
    await tester.ensureVisible(execute);
    await tester.pumpAndSettle();
    final generation = model.selectionGeneration;
    await tester.tap(execute);
    await tester.pumpAndSettle();
    expect(repository.calls.single, {
      'requestId': 17,
      'expectedRequestFingerprint': 'plan-one',
      'response': {'action': 'implement'},
    });
    expect(
      find.text('Sent. Waiting for the desktop to confirm…'),
      findsOneWidget,
    );
    expect(tester.widget<FilledButton>(execute).onPressed, isNull);
    expect(model.selectionGeneration, generation);
    expect(model.draftOptions['workMode'], 'default');
    expect(editor.text, 'Unsent conversation');
    expect(editor.selection.baseOffset, 3);
    expect(repository.sends, 0);
    await tester.tap(execute, warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(repository.calls, hasLength(1));
    await _closeChat(tester, model);
  });

  testWidgets(
    'plan feedback makes revise primary; an unknown reply is not replayed',
    (tester) async {
      final repository = _ApprovalFixture([_plan])
        ..outcome = OutcomeKind.unknown;
      final model = await _showChat(tester, repository);
      model.setDraftOption('workMode', 'goal');
      final card = find.byType(ApprovalPage);
      final feedback = find.descendant(
        of: card,
        matching: find.byType(TextField),
      );
      final revise = find.text('Revise the plan using feedback');
      expect(
        tester
            .widget<OutlinedButton>(
              find.widgetWithText(
                OutlinedButton,
                'Revise the plan using feedback',
              ),
            )
            .onPressed,
        isNull,
      );
      await tester.enterText(feedback, 'Keep the test read-only');
      await tester.pumpAndSettle();
      final previous = tester
          .widget<FilledButton>(
            find.widgetWithText(FilledButton, 'Revise the plan using feedback'),
          )
          .onPressed!;
      await Scrollable.ensureVisible(tester.element(revise), alignment: .5);
      await tester.pumpAndSettle();
      await tester.tap(revise);
      await tester.pumpAndSettle();
      expect(repository.calls.single['response'], {
        'action': 'revise',
        'text': 'Keep the test read-only',
      });
      expect(model.draftOptions['workMode'], 'goal');
      expect(
        find.text('Sent. Waiting for the desktop to confirm…'),
        findsNothing,
      );
      expect(
        tester
            .widget<FilledButton>(
              find.widgetWithText(
                FilledButton,
                'Revise the plan using feedback',
              ),
            )
            .onPressed,
        isNull,
      );
      previous();
      await tester.pumpAndSettle();
      expect(repository.calls, hasLength(1));
      await _closeChat(tester, model);
    },
  );

  testWidgets('a verified skip retains answers for unchanged questions', (
    tester,
  ) async {
    final first = {'id': 'first', 'question': 'Choose a scope'};
    final second = {'id': 'second', 'question': 'Provide the expected result'};
    ApprovalRequest questions(
      List<Map<String, String>> items,
      String version,
    ) =>
        _request('bridge/requestUserInputAsync', {'questions': items}, version);
    final repository = _ApprovalFixture([
      questions([first, second], 'questions-one'),
    ]);
    repository.afterWrite = (parameters) {
      if ((parameters['response'] as Map)['action'] == 'skip') {
        repository.requests = [
          questions([second], 'questions-two'),
        ];
        return '{"status":"skipped"}';
      }
      return '{"status":"submitted"}';
    };
    final model = await _showChat(tester, repository);
    final card = find.byType(ApprovalPage);
    final fields = find.descendant(of: card, matching: find.byType(TextField));
    await tester.ensureVisible(fields.last);
    await tester.enterText(fields.last, 'Only check the fixture');
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    final skip = find.text('Skip').first;
    await tester.ensureVisible(skip);
    await tester.pumpAndSettle();
    await tester.tap(skip);
    await tester.pumpAndSettle();
    expect(find.text('Choose a scope'), findsNothing);
    expect(fields, findsOneWidget);
    expect(
      tester.widget<TextField>(fields).controller?.text,
      'Only check the fixture',
    );
    final answer = find.text('Submit reply');
    await tester.ensureVisible(answer);
    await tester.pumpAndSettle();
    await tester.tap(answer);
    await tester.pumpAndSettle();
    expect(repository.calls.map((call) => call['response']), [
      {'action': 'skip', 'questionId': 'first'},
      {
        'answers': {
          'second': ['Only check the fixture'],
        },
      },
    ]);
    expect(
      repository.calls.last['expectedRequestFingerprint'],
      'questions-two',
    );
    await _closeChat(tester, model);
  });
}

ApprovalRequest _request(
  String method,
  Map<String, Object?> parameters,
  String fingerprint,
) => ApprovalRequest(
  id: '17',
  wireId: '17',
  fingerprint: fingerprint,
  kind: ApprovalKind.structured,
  title: method,
  detail: 'Raw fields should not render',
  supported: true,
  canAccept: true,
  canDecline: true,
  questions: const [],
  metadata: jsonEncode({
    'id': 17,
    'method': method,
    'params': parameters,
    'supported': true,
  }),
);

final _plan = _request('item/plan/requestImplementation', {
  'planContent': 'Synthetic plan body',
}, 'plan-one');

Future<BridgeViewModel> _showChat(
  WidgetTester tester,
  _ApprovalFixture repository,
) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final model = BridgeViewModel(repository);
  await model.initialize();
  await model.selectComputer(computerA);
  await model.openSession(sessionA);
  await tester.pumpWidget(BridgeApp(repository: repository, viewModel: model));
  await tester.pumpAndSettle();
  return model;
}

Future<void> _closeChat(WidgetTester tester, BridgeViewModel model) async {
  await tester.pumpWidget(const SizedBox.shrink());
  model.dispose();
  await tester.pump();
}

class _ApprovalFixture extends FakeRepository {
  _ApprovalFixture(this.requests) {
    onSnapshot = (session) async => snapshotFor(session, approvals: requests);
  }

  List<ApprovalRequest> requests;
  OutcomeKind outcome = OutcomeKind.accepted;
  final calls = <Map<String, Object?>>[];
  String Function(Map<String, Object?>)? afterWrite;

  @override
  Future<BusinessReply> sessionCommand(
    SessionSnapshot snapshot,
    String id,
    SessionCommand command,
    Map<String, Object?> parameters,
  ) async {
    expect(command, SessionCommand.respond);
    calls.add(parameters);
    return BusinessReply(
      outcome: OperationOutcome(
        id: id,
        kind: outcome,
        message: outcome == OutcomeKind.unknown
            ? 'The result needs review; the request will not be replayed'
            : '',
      ),
      data: afterWrite?.call(parameters) ?? '{"status":"submitted"}',
    );
  }
}
