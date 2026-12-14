import 'dart:async';
import 'dart:convert';

import 'package:bridge_mobile/data/bridge_repository.dart';
import 'package:bridge_mobile/data/conversation_sync.dart';
import 'package:bridge_mobile/l10n/strings.dart';
import 'package:bridge_mobile/ui/business/common.dart';
import 'package:bridge_mobile/ui/business/git_diff.dart';
import 'package:bridge_mobile/ui/business/message_content.dart';
import 'package:bridge_mobile/ui/business/turn_completion.dart';
import 'package:bridge_mobile/ui/message_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_repository.dart';

const processKey = 'process-aaaaaaaaaaaaaaaaaaaaaaaa';
Map<String, dynamic> row(
  String key,
  String role, {
  String status = 'completed',
  String version = 'v1',
}) => {
  'key': key,
  'version': version,
  'role': role,
  'text': '$role $key',
  'turnId': 'turn',
  'turnStatus': status,
  'bridgeSync': true,
  if (role == 'assistant') 'phase': 'final_answer',
  if (key == processKey) 'kind': 'processPage',
  if (key == processKey) 'processCursor': processKey,
};

class SyncRepository extends FakeRepository {
  String status = 'completed', version = 'v1';
  bool answer = true;
  String account = 'account-a';
  final reads = <Map<String, Object?>>[];
  Completer<String>? hold;
  bool fail = false;
  bool more = false;
  List<ChatMessage>? overrideRows;
  Map<String, dynamic>? rangeReply;
  @override
  Future<HistoryPage> history(SessionRef session, String before) async =>
      const HistoryPage(
        messages: [],
        before: null,
        hasMore: false,
        epoch: 'sync-v1',
        reset: false,
      );
  @override
  Future<SessionSnapshot> snapshot(SessionRef session) async {
    final base = snapshotFor(
      session,
      account: account,
      running: status == 'inProgress',
    );
    return SessionSnapshot(
      session: session,
      title: base.title,
      cwd: base.cwd,
      connected: true,
      running: base.running,
      status: base.status,
      model: base.model,
      effort: base.effort,
      capabilities: base.capabilities,
      approvals: const [],
      controlToken: base.controlToken,
      accountIdentity: account,
      sequence: 1,
      notice: '',
      metadata: '{}',
      history: HistoryPage(
        messages:
            overrideRows ??
            [
              syncChatMessage(row('question', 'user', status: status)),
              syncChatMessage(
                row(processKey, 'activity', status: status, version: version),
              ),
              if (answer)
                syncChatMessage(row('answer', 'assistant', status: status)),
            ],
        before: more ? 'new-before' : null,
        hasMore: more,
        epoch: 'sync-v1',
        reset: false,
      ),
    );
  }

  @override
  Future<String> sessionResource(
    SessionRef session,
    SessionResource resource,
    Map<String, Object?> parameters,
  ) async {
    expect(resource, SessionResource.historySync);
    reads.add({...parameters});
    if (parameters['mode'] == 'range') {
      return jsonEncode(
        rangeReply ?? {'index': [], 'rows': [], 'deleted': [], 'reset': true},
      );
    }
    if (fail) throw StateError('Disconnected');
    if (hold != null) return hold!.future;
    if (parameters['mode'] == 'body') {
      return jsonEncode({
        'key': parameters['key'],
        'version': parameters['version'],
        'offset': 0,
        'text': 'Full native body 😀',
        'next': null,
      });
    }
    return page(parameters);
  }

  String page(Map<String, Object?> parameters) {
    final before = parameters['before'] as String?,
        after = parameters['after'] as String?;
    final start = after == 'latest'
        ? 25
        : before != null
        ? (int.parse(before.substring(5)) - 20).clamp(0, 45)
        : after != null
        ? int.parse(after.substring(5)) + 1
        : 0;
    final end = before != null
        ? int.parse(before.substring(5))
        : (start + 20).clamp(0, 45);
    final rows = [
      for (var i = start; i < end; i++)
        row('step-$i', 'activity', status: status, version: version),
    ];
    return jsonEncode({
      'index': [
        for (final row in rows) {'key': row['key'], 'version': row['version']},
      ],
      'rows': rows,
      'previous': start > 0 ? 'step-$start' : null,
      'next': end < 45 ? 'step-${end - 1}' : null,
      'deleted': [],
    });
  }
}

Future<BridgeViewModel> open(SyncRepository repository) async {
  final model = BridgeViewModel(repository);
  await model.initialize();
  await model.selectComputer(computerA);
  await model.openSession(sessionA);
  return model;
}

Future<void> settle() async {
  for (var i = 0; i < 12; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

List<String> steps(BridgeViewModel model) => model.transcriptMessages
    .where((row) => row.id.startsWith('step-'))
    .map((row) => row.id)
    .toList();

Future<BridgeViewModel> showChanges(
  WidgetTester tester,
  SyncRepository repository, {
  bool offline = false,
}) async {
  final changes = syncChatMessage({
    ...row('changes', 'fileChanges'),
    'detailCursor': 'changes',
    'fileSummary': {
      'count': 2,
      'files': [
        {'path': 'a.js', 'added': 1},
        {'path': 'b.dart', 'removed': 1},
      ],
    },
  });
  repository.overrideRows = [changes];
  final model = await open(repository);
  addTearDown(model.dispose);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: MessageCard(
          message: changes,
          session: sessionA,
          model: offline ? null : model,
          strings: const Strings(Locale('en')),
          repository: repository,
        ),
      ),
    ),
  );
  await tester.tap(find.byType(ExpansionTile));
  await tester.pumpAndSettle();
  return model;
}

String patchPage({
  int index = 1,
  int offset = 0,
  String text = '-old',
  int? next,
}) => jsonEncode({
  'key': 'changes',
  'version': 'v1',
  'offset': offset,
  'fileIndex': index,
  'text': text,
  'available': text.isNotEmpty,
  'next': next,
});

void main() {
  testWidgets(
    'turn patches load only the chosen file and follow Unicode offsets',
    (tester) async {
      final repository = SyncRepository();
      await showChanges(tester, repository);
      expect(repository.reads, isEmpty);
      expect(find.byTooltip('Open current file'), findsNWidgets(2));
      repository.hold = Completer<String>()
        ..complete(patchPage(text: '-😀\n', next: 3));
      await tester.tap(find.text('b.dart'));
      await tester.pumpAndSettle();
      expect(repository.reads.single, {
        'mode': 'body',
        'key': 'changes',
        'fileIndex': 1,
        'version': 'v1',
        'offset': 0,
      });
      expect(find.byType(GitDiffView), findsOneWidget);
      repository.hold = Completer<String>()
        ..complete(patchPage(offset: 3, text: '+new'));
      await tester.tap(find.text('Load more changes'));
      await tester.pumpAndSettle();
      expect(repository.reads.last['offset'], 3);
      expect(
        tester.widget<GitDiffView>(find.byType(GitDiffView)).data['text'],
        '-😀\n+new',
      );
      expect(find.text('Load more changes'), findsNothing);
      expect(
        parseGitDiff('-😀\n+new', turnPatch: true).map((line) => line.kind),
        ['removed', 'added'],
      );
    },
  );

  testWidgets(
    'switching files ignores the old response and keeps patch sections independent',
    (tester) async {
      final repository = SyncRepository();
      await showChanges(tester, repository);
      final pending = Completer<String>();
      repository.hold = pending;
      await tester.tap(find.text('b.dart'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.byTooltip('Switch changed file'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      const patch = '@@ -1 +1 @@\n+const count = 1;\n@@ -4 +4 @@\n-previous';
      repository.hold = Completer<String>()
        ..complete(patchPage(index: 0, text: patch));
      await tester.tap(find.textContaining('a.js  +1'));
      await tester.pumpAndSettle();
      pending.complete(patchPage(text: 'late response'));
      await tester.pumpAndSettle();
      expect(repository.reads.map((entry) => entry['fileIndex']), [1, 0]);
      expect(
        tester.widget<GitDiffView>(find.byType(GitDiffView)).data['text'],
        patch,
      );
      final addition = find.text('+const count = 1;', findRichText: true);
      final styled = tester.widget<RichText>(addition).text as TextSpan;
      bool keywordHighlighted(TextSpan span) =>
          span.text == 'const' && span.style?.color != null ||
          (span.children?.whereType<TextSpan>().any(keywordHighlighted) ??
              false);
      expect(keywordHighlighted(styled), isTrue);
      await tester.tap(find.text('@@ -1 +1 @@'));
      await tester.pumpAndSettle();
      expect(addition, findsNothing);
      expect(find.text('-previous', findRichText: true), findsOneWidget);
      await tester.tap(find.text('@@ -1 +1 @@'));
      await tester.pumpAndSettle();
      expect(addition, findsOneWidget);
      expect(repository.reads, hasLength(2));
    },
  );

  testWidgets(
    'mismatched turn patches are discarded and retry never reads live files',
    (tester) async {
      final repository = SyncRepository();
      await showChanges(tester, repository);
      repository.hold = Completer<String>()..complete(patchPage(index: 0));
      await tester.tap(find.text('b.dart'));
      await tester.pumpAndSettle();
      expect(find.byType(GitDiffView), findsNothing);
      repository.hold = Completer<String>()..complete(patchPage(text: ''));
      await tester.tap(find.text('Could not read patch. Retry'));
      await tester.pumpAndSettle();
      expect(find.text('No patch was recorded'), findsOneWidget);
      expect(repository.reads.last, repository.reads.first);
    },
  );

  testWidgets('late patch is discarded after account change', (tester) async {
    final repository = SyncRepository();
    await showChanges(tester, repository);
    repository.hold = Completer<String>();
    await tester.tap(find.text('b.dart'));
    await tester.pump();
    expect(repository.reads, hasLength(1));
    repository.account = 'other-account';
    repository.hold!.complete(patchPage());
    await tester.pumpAndSettle();
    expect(find.byType(GitDiffView), findsNothing);
  });

  testWidgets('offline turn summary cannot read patch or open the workspace', (
    tester,
  ) async {
    final repository = SyncRepository();
    await showChanges(tester, repository, offline: true);
    expect(find.byTooltip('Open current file'), findsNothing);
    await tester.tap(find.text('b.dart'));
    await tester.pumpAndSettle();
    expect(repository.reads, isEmpty);
    expect(find.byType(GitDiffView), findsNothing);
  });

  test(
    'sync attachments accept only native identities and preserve source',
    () {
      final message = syncChatMessage({
        ...row('attachment', 'assistant'),
        'attachments': [
          {'id': '../untrusted'},
          {
            'uploadId': '11111111-1111-4111-8111-111111111111',
            'thumb': 'image/jpeg',
          },
          {'uploadId': 'invalid', 'desktopId': 'a' * 64, 'thumb': 'image/jpeg'},
        ],
      });
      expect(message.attachments.map((a) => a.source), ['upload', 'desktop']);
      expect(message.attachments.map((a) => a.hasThumbnail), [true, false]);
    },
  );
  test('range reconciliation updates a retained prefix and removes only proved deletions', () async {
    final repo = SyncRepository(), model = await open(repo);
    addTearDown(model.dispose);
    model.messages = [
      for (final key in ['old-a', 'old-b', 'old-c'])
        syncChatMessage(row(key, 'user')),
      ...model.messages,
    ];
    final replacement = {
      ...row('old-a', 'user', version: 'v2'),
      'text': 'Edited history',
    };
    repo.rangeReply = {
      'index': [replacement],
      'rows': [replacement],
      'deleted': ['old-b'],
      'range': {'complete': true},
    };
    await model.refreshSessionHistory();
    await settle();
    expect(model.messages.first.text, 'Edited history');
    expect(model.messages.any((row) => row.id == 'old-b'), isFalse);
    expect(model.messages.any((row) => row.id == 'old-c'), isTrue);
    expect(repo.reads.single['mode'], 'range');
  });
  test(
    'a disjoint latest window waits until the reader returns to latest',
    () async {
      final repo = SyncRepository(), model = await open(repo);
      addTearDown(model.dispose);
      model.editDraft('Still editing');
      model.setTranscriptFollowing(false);
      repo.more = true;
      repo.overrideRows = [
        syncChatMessage(row('new-question', 'user')),
        syncChatMessage(row('new-answer', 'assistant')),
      ];
      await model.refreshSessionHistory();
      await settle();
      expect(model.messages.first.id, 'question');
      expect(model.draftText, 'Still editing');
      model.setTranscriptFollowing(true);
      await settle();
      expect(model.messages.first.id, 'new-question');
      expect(model.draftText, 'Still editing');
    },
  );
  test('completed without a final answer still reads the process', () async {
    final repo = SyncRepository()..answer = false;
    final model = await open(repo);
    addTearDown(model.dispose);
    await settle();
    expect(steps(model), hasLength(45));
    expect(
      TurnCompletion.project(model.transcriptMessages).single.foldable,
      isFalse,
    );
  });
  test('completed conversation reads no process until expanded and fills contiguous pages', () async {
    final repo = SyncRepository(), model = await open(repo);
    addTearDown(model.dispose);
    await settle();
    expect(repo.reads, isEmpty);
    expect(
      TurnCompletion.project(model.transcriptMessages).single.foldable,
      isTrue,
    );
    model.editDraft('Keep draft');
    model.setProcessTurnExpanded('turn', true);
    await settle();
    expect(steps(model), [for (var i = 0; i < 45; i++) 'step-$i']);
    expect(repo.reads.map((p) => p['after']), [null, 'step-19', 'step-39']);
    expect(model.draftText, 'Keep draft');
    expect(repo.sends, 0);
    model.setProcessTurnExpanded('turn', false);
    model.setProcessTurnExpanded('turn', true);
    await settle();
    expect(repo.reads, hasLength(3));
  });
  test('running starts at latest and fills earlier pages without reversing native order', () async {
    final repo = SyncRepository()
      ..status = 'inProgress'
      ..answer = false;
    final model = await open(repo);
    addTearDown(model.dispose);
    await settle();
    expect(repo.reads.first['after'], 'latest');
    expect(repo.reads.map((p) => p['before']), [null, 'step-25', 'step-5']);
    expect(steps(model), [for (var i = 0; i < 45; i++) 'step-$i']);
    expect(
      TurnCompletion.project(model.transcriptMessages).single.foldable,
      isFalse,
    );
  });
  test(
    'completing a process while reading keeps its new version available',
    () async {
      final repo = SyncRepository()
        ..status = 'inProgress'
        ..answer = false;
      final model = await open(repo);
      addTearDown(model.dispose);
      await settle();
      model.setTranscriptFollowing(false);
      repo.status = 'completed';
      repo.answer = true;
      repo.version = 'v2';
      repo.reads.clear();
      await model.refreshSessionHistory();
      await settle();
      expect(repo.reads.where((p) => p['mode'] == 'process'), isNotEmpty);
      expect(steps(model), hasLength(45));
      expect(model.transcriptFollowing, isFalse);
    },
  );
  test('failed or unproven completion keeps process visible and read failure can retry', () async {
    final repo = SyncRepository()
      ..status = 'failed'
      ..answer = false
      ..fail = true;
    final model = await open(repo);
    addTearDown(model.dispose);
    await settle();
    expect(repo.reads, hasLength(1));
    expect(
      model.transcriptMessages.any(
        (row) => conversationRow(row)['pageError'] == true,
      ),
      isTrue,
    );
    repo.fail = false;
    await model.retryProcess(processKey, 'later');
    await settle();
    expect(steps(model), hasLength(45));
    expect(
      model.transcriptMessages.any(
        (row) => conversationRow(row)['pageError'] == true,
      ),
      isFalse,
    );
  });
  test('closing a completed process ignores its in-flight page and does not continue', () async {
    final repo = SyncRepository()..hold = Completer<String>();
    final model = await open(repo);
    addTearDown(model.dispose);
    model.setProcessTurnExpanded('turn', true);
    await settle();
    model.setProcessTurnExpanded('turn', false);
    repo.hold!.complete(repo.page({}));
    await settle();
    expect(steps(model), isEmpty);
    expect(repo.reads, hasLength(1));
  });
  test('new native account rejects an old process response', () async {
    final repo = SyncRepository()..hold = Completer<String>();
    final model = await open(repo);
    addTearDown(model.dispose);
    model.setProcessTurnExpanded('turn', true);
    await settle();
    repo.account = 'account-b';
    await model.refreshSessionHistory();
    repo.hold!.complete(repo.page({}));
    await settle();
    expect(steps(model), isEmpty);
    expect(model.snapshot!.accountIdentity, 'account-b');
  });
  test(
    'native body cursor works for non-Codex clients without inventing an epoch',
    () async {
      final repo = SyncRepository(), model = await open(repo);
      addTearDown(model.dispose);
      final snapshot = await repo.snapshot(sessionB);
      final message = syncChatMessage({
        ...row('native-body', 'assistant'),
        'truncated': true,
        'detailCursor': 'native-body',
      });
      expect(
        await fullMessageText(
          SessionBusiness(model, snapshot),
          message,
          'sync-v1',
        ),
        'Full native body 😀',
      );
      expect(repo.reads.single, {
        'mode': 'body',
        'key': 'native-body',
        'offset': 0,
        'version': 'v1',
      });
    },
  );
  test('stable identities merge inserted process rows and only explicit deletions disappear', () {
    List<ChatMessage> messages(List<String> keys) =>
        keys.map((key) => syncChatMessage(row(key, 'activity'))).toList();
    expect(
      mergeConversationRows(
        messages(['old', 'a', 'b', 'c']),
        messages(['a', 'new', 'b']),
        deleted: {'c'},
      ).map((r) => r.id),
      ['old', 'a', 'new', 'b'],
    );
    expect(
      mergeConversationRows(
        messages(['a', 'b']),
        messages(['unrelated']),
        range: true,
      ).map((r) => r.id),
      ['a', 'b'],
    );
  });
}
