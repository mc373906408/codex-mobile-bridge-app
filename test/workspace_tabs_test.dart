import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:bridge_mobile/app.dart';
import 'package:bridge_mobile/data/bridge_repository.dart';
import 'package:bridge_mobile/ui/business/terminal_panel.dart';
import 'package:bridge_mobile/ui/business/workspace_tools.dart';
import 'package:bridge_mobile/viewmodels/bridge_view_model.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xterm/xterm.dart';

import 'support/fake_repository.dart';
import 'support/fake_attachment_picker.dart';

const parent = SessionRef(
  computerId: 'computer-a',
  provider: Provider.codex,
  entry: 'instance-a',
  environment: 'codex:instance-a',
  id: 'workspace-parent',
);

class _WorkspaceRepository extends FakeRepository {
  final terminalChanges = StreamController<String>.broadcast();
  int terminalSubscriptions = 0;

  @override
  Stream<String> watchUpdates(
    Computer computer,
    Map<String, Object?> spec,
  ) async* {
    if (spec['kind'] != 'terminal') {
      yield* super.watchUpdates(computer, spec);
      return;
    }
    terminalSubscriptions++;
    try {
      yield 'changed';
      yield* terminalChanges.stream;
    } finally {
      terminalSubscriptions--;
    }
  }

  final reads = <(SessionRef, SessionResource, Map<String, dynamic>)>[];
  final writes = <(SessionRef, SessionCommand, Map<String, dynamic>)>[];
  Completer<Map<String, Object?>>? pendingCommit;
  Completer<Map<String, Object?>>? terminalCompletion;
  Completer<Map<String, Object?>>? pendingAgent;
  Completer<OutcomeKind>? pendingGit;
  Map<String, Object?> completionResult = {'candidates': []};
  bool rejectTerminalInput = false;

  final workspaceUploads = <(SessionSnapshot, String, Uint8List, bool)>[];
  Map<String, Object?>? Function(SessionResource, Map<String, dynamic>)? onRead;

  @override
  Future<BusinessReply> uploadWorkspace(
    SessionSnapshot snapshot,
    String id,
    String path,
    Uint8List bytes, {
    bool hostScope = false,
  }) async {
    workspaceUploads.add((snapshot, path, bytes, hostScope));
    return BusinessReply(
      outcome: OperationOutcome(
        id: id,
        kind: OutcomeKind.accepted,
        message: '',
      ),
      data: '{}',
    );
  }

  @override
  Future<String> sessionResource(
    SessionRef session,
    SessionResource resource,
    Map<String, dynamic> parameters,
  ) async {
    if (resource != SessionResource.catalog) {
      reads.add((session, resource, parameters));
    }
    if (resource == SessionResource.gitCommit && pendingCommit != null) {
      return jsonEncode(await pendingCommit!.future);
    }
    if (resource == SessionResource.subagents &&
        parameters.containsKey('id') &&
        pendingAgent != null) {
      return jsonEncode(await pendingAgent!.future);
    }
    final override = onRead?.call(resource, parameters);
    if (override != null) return jsonEncode(override);
    return jsonEncode(switch (resource) {
      SessionResource.files => {
        'entries': [
          {'path': 'example.txt', 'name': 'example.txt', 'kind': 'file'},
        ],
      },
      SessionResource.filePreview => {'kind': 'text', 'text': 'Sample source'},
      SessionResource.gitStatus => {
        'available': true,
        'branch': 'workbench-test',
        'scope': '.',
        'version': 'state-a',
        'entries': [
          {'path': 'example.txt', 'index': '.', 'worktree': 'M'},
        ],
      },
      SessionResource.gitHistory => {'commits': [], 'available': true},
      SessionResource.gitBranches => {
        'branches': [
          {'name': 'workbench-test', 'current': true, 'id': 'aaaaaaaa'},
          {'name': 'feature/sample', 'current': false, 'id': 'bbbbbbbb'},
        ],
      },
      SessionResource.gitDiff => {'text': '+Sample change'},
      SessionResource.terminal when parameters.containsKey('id') => {
        'id': parameters['id'],
        'mode': 'pty',
        'running': true,
        'cursor': 1,
        'output': '',
      },
      SessionResource.terminal => {'mode': 'pty', 'shell': 'test-shell'},
      SessionResource.sideChats => {
        'chats': [
          {'id': 'existing-side', 'title': 'Saved side chat'},
        ],
      },
      SessionResource.tasks => {
        'tasks': [
          {'id': 'background', 'title': 'Provider background task'},
        ],
      },
      SessionResource.subagents when parameters.containsKey('id') => {
        'historyComplete': false,
        'turns': [
          {
            'status': 'completed',
            'messages': [
              {'role': 'assistant', 'text': 'Saved agent result'},
            ],
          },
        ],
      },
      SessionResource.subagents => {
        'agents': [
          {'id': 'agent-a', 'parentId': session.id, 'title': 'Research agent'},
          {'id': 'agent-b', 'parentId': 'agent-a', 'title': 'Nested agent'},
        ],
      },
      _ => <String, dynamic>{},
    });
  }

  @override
  Future<BusinessReply> sessionCommand(
    SessionSnapshot snapshot,
    String id,
    SessionCommand command,
    Map<String, dynamic> parameters,
  ) async {
    writes.add((snapshot.session, command, parameters));
    if (command == SessionCommand.git && pendingGit != null) {
      final kind = await pendingGit!.future;
      return BusinessReply(
        outcome: OperationOutcome(
          id: id,
          kind: kind,
          message: kind == OutcomeKind.unknown
              ? 'Synthetic unconfirmed Git operation'
              : '',
        ),
        data: '{}',
      );
    }
    if (command == SessionCommand.terminal &&
        parameters['action'] == 'input' &&
        rejectTerminalInput) {
      throw StateError('Synthetic unconfirmed input');
    }
    if (command == SessionCommand.terminal &&
        parameters['action'] == 'complete') {
      return BusinessReply(
        outcome: OperationOutcome(
          id: id,
          kind: OutcomeKind.accepted,
          message: '',
        ),
        data: jsonEncode(
          terminalCompletion == null
              ? completionResult
              : await terminalCompletion!.future,
        ),
      );
    }
    return BusinessReply(
      outcome: OperationOutcome(
        id: id,
        kind: OutcomeKind.accepted,
        message: '',
      ),
      data: jsonEncode(switch (command) {
        SessionCommand.sideChat => {
          'id': 'created-side',
          'title': 'Created side chat',
        },
        SessionCommand.terminal => {
          'id': 'terminal-a',
          'mode': 'pty',
          'shell': 'test-shell',
          'running': true,
          'output': 'Sample terminal output',
        },
        _ => <String, dynamic>{},
      }),
    );
  }
}

Finder _choice(WorkspaceTool tool) =>
    find.byKey(ValueKey(('new-workspace-tool', tool)));

Future<BridgeViewModel> _mount(
  WidgetTester tester,
  _WorkspaceRepository repository, {
  SessionRef session = parent,
  Size size = const Size(390, 844),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final model = BridgeViewModel(repository);
  await model.initialize();
  await model.selectComputer(computerA);
  await model.openSession(session);
  await tester.pumpWidget(BridgeApp(repository: repository, viewModel: model));
  await tester.pumpAndSettle();
  return model;
}

Future<void> _unmount(WidgetTester tester, BridgeViewModel model) async {
  await tester.pumpWidget(const SizedBox.shrink());
  model.dispose();
  await tester.pump();
}

void _expectRead(
  (SessionRef, SessionResource, Map<String, dynamic>) request,
  SessionResource resource,
  Map<String, dynamic> parameters,
) {
  expect(request.$1, parent);
  expect(request.$2, resource);
  expect(request.$3, parameters);
}

Future<void> _tap(WidgetTester tester, Finder item) async {
  await tester.ensureVisible(item);
  await tester.tap(item);
  await tester.pumpAndSettle();
}

Future<void> _settleSessionChange(WidgetTester tester) async {
  await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  await tester.pumpAndSettle();
}

Future<void> _addTool(WidgetTester tester, WorkspaceTool tool) async {
  await _tap(tester, find.byTooltip('New tab'));
  await tester.ensureVisible(_choice(tool));
  await _tap(tester, _choice(tool));
}

void main() {
  testWidgets(
    'Git detail keeps resize, file selection and parent history inside the tool',
    (tester) async {
      final repository = _WorkspaceRepository()
        ..onRead = (resource, parameters) {
          if (resource == SessionResource.gitHistory) {
            return {
              'available': true,
              'commits': [
                {
                  'id': 'commit-a',
                  'subject': 'Original commit',
                  'parents': ['parent-b'],
                },
              ],
            };
          }
          if (resource == SessionResource.gitCommit) {
            return {
              'id': parameters['revision'],
              'message': parameters['revision'] == 'commit-a'
                  ? 'Original commit'
                  : 'Parent content',
              'parents': parameters['revision'] == 'commit-a'
                  ? ['parent-b']
                  : [],
              'author': 'Fixture',
              'date': '2026-11-27',
              'entries': [
                {'path': 'first.txt', 'change': 'M'},
                {'path': 'second.txt', 'change': 'A'},
              ],
            };
          }
          if (resource == SessionResource.gitHistoryDiff) {
            return {
              'kind': 'text',
              'text':
                  '@@ -0,0 +1 @@\n+${parameters['revision']}:${parameters['path']}\n',
            };
          }
          return null;
        };
      final model = await _mount(tester, repository);
      await _addTool(tester, WorkspaceTool.git);
      await _tap(tester, find.text('Original commit'));
      expect(find.text('+commit-a:first.txt'), findsOneWidget);
      _expectRead(repository.reads.last, SessionResource.gitHistoryDiff, {
        'path': 'first.txt',
        'revision': 'commit-a',
      });
      final window = find.byKey(const Key('workspace-floating-window'));
      final original = tester.getRect(window);
      await _tap(tester, find.byTooltip('Expand to full height'));
      expect(tester.getSize(window).height, greaterThan(original.height));
      expect(
        tester.getTopLeft(window).dy,
        greaterThan(tester.getBottomLeft(find.byTooltip('New tab')).dy),
      );
      await _tap(tester, find.byTooltip('Reset height'));
      expect(tester.getRect(window), original);
      await tester.drag(
        find.byKey(const Key('workspace-window-top')),
        const Offset(0, 48),
      );
      await tester.pumpAndSettle();
      expect(tester.getRect(window).height, closeTo(original.height - 48, 1));
      expect(tester.getRect(window).bottom, closeTo(original.bottom, 1));
      await _tap(tester, find.byTooltip('Reset height'));
      await _tap(tester, find.byKey(const Key('git-commit-file')));
      await _tap(tester, find.text('A · second.txt').last);
      expect(find.text('+commit-a:second.txt'), findsOneWidget);
      await _tap(tester, find.text('Original commit').last);
      await _tap(tester, find.text('Parent commit parent-b'));
      expect(find.text('+parent-b:first.txt'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(window, findsNothing);
      expect(find.text('Original commit'), findsOneWidget);
      expect(find.byTooltip('Close Git tab'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('chat-transcript')).hitTestable(),
        findsOneWidget,
      );
      expect(repository.writes, isEmpty);
      await _unmount(tester, model);
    },
  );

  testWidgets('closing pending Git detail cannot reopen it on a late reply', (
    tester,
  ) async {
    final repository = _WorkspaceRepository()
      ..pendingCommit = Completer<Map<String, Object?>>()
      ..onRead = (resource, parameters) =>
          resource == SessionResource.gitHistory
          ? {
              'available': true,
              'commits': [
                {'id': 'commit-a', 'subject': 'Pending commit'},
              ],
            }
          : null;
    final model = await _mount(tester, repository);
    await _addTool(tester, WorkspaceTool.git);
    await _tap(tester, find.text('Pending commit'));
    expect(find.text('Loading commit…'), findsOneWidget);
    await _tap(tester, find.byTooltip('Close details'));
    repository.pendingCommit!.complete({
      'id': 'commit-a',
      'message': 'Late private content',
      'entries': [
        {'path': 'private.txt', 'change': 'A'},
      ],
    });
    await tester.pumpAndSettle();
    expect(find.textContaining('Late private content'), findsNothing);
    expect(
      repository.reads.where((r) => r.$2 == SessionResource.gitHistoryDiff),
      isEmpty,
    );
    expect(find.byKey(const Key('workspace-floating-window')), findsNothing);
    await _unmount(tester, model);
  });

  for (final changed in [false, true]) {
    testWidgets(
      'automatic full reply checks each page and does not replay reads (changed: $changed)',
      (tester) async {
        const answer = ChatMessage(
          id: 'reply',
          role: 'assistant',
          title: '',
          text: 'Short preview',
          output: '',
          truncated: true,
          attachments: [],
          metadata: '{"key":"reply","version":"v1"}',
        );
        final repository = _WorkspaceRepository()
          ..onSnapshot = ((session) async =>
              snapshotFor(session, messages: [answer]))
          ..onRead = (resource, parameters) {
            if (resource != SessionResource.messageDetail) return null;
            final start = parameters['offset'] == 0;
            return {
              'key': 'reply',
              'version': changed && !start ? 'v2' : 'v1',
              'offset': parameters['offset'],
              'text': start ? 'Full ' : 'reply',
              'next': start ? 5 : null,
            };
          };
        final model = await _mount(tester, repository);
        model.editDraft('Keep this');
        await tester.pumpAndSettle();
        expect(
          find.text(
            changed ? 'Short preview' : 'Full reply',
            findRichText: true,
          ),
          findsOneWidget,
        );
        expect(
          find.text('Show full content'),
          changed ? findsOneWidget : findsNothing,
        );
        expect(
          repository.reads
              .where((read) => read.$2 == SessionResource.messageDetail)
              .map((read) => read.$3['offset']),
          [0, 5],
        );
        expect(model.draftText, 'Keep this');
        expect(repository.writes, isEmpty);
        await _unmount(tester, model);
      },
    );
  }

  testWidgets('pasted file paths are checked before adding to the draft', (
    tester,
  ) async {
    final repository = _WorkspaceRepository()
      ..onRead = (resource, parameters) => switch (resource) {
        SessionResource.files => {
          'path': '/work',
          'parentPath': '/',
          'projectPath': '',
          'entries': [],
          'hostReferences': true,
        },
        SessionResource.fileInfo => {
          'path': '/other/file.txt',
          'absolutePath': '/other/file.txt',
          'kind': 'file',
          'projectPath': null,
          'hostReferences': true,
        },
        _ => null,
      };
    final model = await _mount(tester, repository);
    await _tap(tester, find.byTooltip('Add attachment'));
    await _tap(tester, find.byKey(const Key('pick-reference')));
    await tester.enterText(find.byType(TextField).first, '/other/file.txt');
    await _tap(tester, find.byTooltip('Go'));
    expect(model.fileReferences.single, {
      'path': '/other/file.txt',
      'absolutePath': '/other/file.txt',
      'scope': 'host',
    });
    expect(repository.writes, isEmpty);
    await _unmount(tester, model);
  });

  testWidgets('composer references a verified host folder without sending', (
    tester,
  ) async {
    final repository = _WorkspaceRepository()
      ..onRead = (resource, parameters) => switch (resource) {
        SessionResource.files => {
          'path': '/home',
          'parentPath': '/',
          'projectPath': null,
          'entries': [],
          'hostReferences': true,
        },
        SessionResource.fileInfo => {
          'path': '/home',
          'absolutePath': '/home',
          'kind': 'directory',
          'projectPath': null,
          'hostReferences': true,
        },
        _ => null,
      };
    final model = await _mount(tester, repository);
    await _tap(tester, find.byTooltip('Add attachment'));
    await _tap(tester, find.byKey(const Key('pick-reference')));
    await _tap(tester, find.byTooltip('Reference this folder'));
    expect(model.fileReferences, [
      {'scope': 'host', 'path': '/home', 'absolutePath': '/home'},
    ]);
    expect(repository.writes, isEmpty);
    expect(repository.workspaceUploads, isEmpty);
    expect(
      repository.reads
          .where((read) => read.$2 == SessionResource.fileInfo)
          .single
          .$3,
      {'path': '/home', 'scope': 'host'},
    );
    await _unmount(tester, model);
  });

  testWidgets('file references reject stale picks and missing host support', (
    tester,
  ) async {
    final repository = _WorkspaceRepository()
      ..onRead = (resource, parameters) => {
        'path': parameters['path'],
        'absolutePath': '/home/doc',
        'kind': 'file',
        'projectPath': null,
      };
    final model = await _mount(tester, repository);
    await expectLater(
      model.addFileReference('/home/doc', 1, host: true),
      throwsStateError,
    );
    var valid = true;
    final pending = model.addFileReference('doc', 1, active: () => valid);
    valid = false;
    expect(await pending, isFalse);
    expect(model.fileReferences, isEmpty);
    expect(await model.addFileReference('doc', 7), isTrue);
    expect(await model.addFileReference('doc', 1), isTrue);
    expect(model.fileReferences, [
      {'path': 'doc', 'absolutePath': '/home/doc'},
    ]);
    expect(model.draftText, 'doc:7');
    await _unmount(tester, model);
  });

  testWidgets('file upload is confirmed against the current host directory', (
    tester,
  ) async {
    final picked = MemoryPickedFile(
      name: 'selected.txt',
      bytes: Uint8List.fromList([1, 2, 3]),
    );
    final originalPicker = FilePickerPlatform.instance;
    FilePickerPlatform.instance = FakeAttachmentPicker()
      ..onPick = () async => picked;
    addTearDown(() => FilePickerPlatform.instance = originalPicker);
    final repository = _WorkspaceRepository()
      ..onRead = (resource, parameters) {
        if (resource != SessionResource.files) return null;
        final inProject = parameters['path'] == '';
        return {
          'project': '/work/bridge',
          'path': inProject ? '/work/bridge' : '/work',
          'parentPath': inProject ? '/work' : '/',
          'projectPath': inProject ? '' : null,
          'sort': parameters['sort'],
          'entries': [],
        };
      };
    final model = await _mount(tester, repository);
    await _addTool(tester, WorkspaceTool.files);
    await _tap(tester, find.byTooltip('Parent directory'));
    expect(repository.reads.last.$3['path'], '/work');
    expect(repository.reads.last.$3['scope'], 'host');
    await _tap(tester, find.byTooltip('Upload file'));
    expect(find.textContaining('Save to: /work\n'), findsOneWidget);
    expect(picked.reads, 0);
    expect(repository.workspaceUploads, isEmpty);
    final filename = find.descendant(
      of: find.byType(AlertDialog),
      matching: find.byType(TextField),
    );
    await tester.enterText(filename, 'renamed.txt');
    await _tap(tester, find.text('Confirm'));
    final upload = repository.workspaceUploads.single;
    expect(upload.$1.session, parent);
    expect(upload.$1.accountIdentity, 'account-a');
    expect(upload.$2, '/work/renamed.txt');
    expect(upload.$3, [1, 2, 3]);
    expect(upload.$4, isTrue);
    expect(repository.reads.last.$3['path'], '/work');
    await tester.pump(const Duration(milliseconds: 500));
    await _unmount(tester, model);
  });

  testWidgets(
    'Git pages and staged review stay tied to the displayed version',
    (tester) async {
      final repository = _WorkspaceRepository()
        ..onRead = (resource, parameters) {
          if (resource != SessionResource.gitStatus) return null;
          final section = parameters['section'], offset = parameters['offset'];
          return {
            'available': true,
            'branch': 'fixture',
            'scope': '.',
            'version': 'state-a',
            'section': section,
            'offset': offset,
            'total': section == 'staged' ? 1 : 201,
            'nextOffset': section == 'all' && offset == 0 ? 200 : null,
            'counts': {'staged': 1, 'untracked': 200, 'conflict': 0},
            'entries': [
              if (section == 'staged')
                {'path': 'staged-only.txt', 'index': 'M', 'worktree': '.'}
              else
                {
                  'path': offset == 0 ? 'first.txt' : 'last.txt',
                  'untracked': true,
                },
            ],
          };
        };
      final model = await _mount(tester, repository);
      await _addTool(tester, WorkspaceTool.git);
      await _tap(tester, find.text('Changes'));
      await _tap(tester, find.byKey(const Key('git-next-page')));
      expect(find.text('last.txt'), findsOneWidget);
      expect(repository.reads.last.$3, containsPair('offset', 200));
      expect(repository.reads.last.$3, containsPair('version', 'state-a'));
      await _tap(tester, find.text('Commit · 1'));
      expect(find.text('staged-only.txt'), findsOneWidget);
      expect(repository.reads.last.$3, containsPair('section', 'staged'));
      expect(repository.reads.last.$3, containsPair('version', 'state-a'));
      await _tap(tester, find.byTooltip('Close'));
      expect(find.text('last.txt'), findsOneWidget);
      expect(repository.writes, isEmpty);
      await _unmount(tester, model);
    },
  );

  for (final action in ['create', 'switch', 'merge']) {
    testWidgets(
      'Git $action confirms the reviewed version and waits for a receipt',
      (tester) async {
        final repository = _WorkspaceRepository()
          ..pendingGit = Completer<OutcomeKind>();
        final model = await _mount(tester, repository);
        await _addTool(tester, WorkspaceTool.git);
        await _tap(tester, find.text('Branches'));
        final entry = {
          'create': 'Create branch',
          'switch': 'Switch',
          'merge': 'Merge into current branch',
        }[action]!;
        final confirm = {
          'create': 'Create and switch',
          'switch': 'Confirm switch',
          'merge': 'Start merge',
        }[action]!;
        await _tap(tester, find.text(entry));
        if (action == 'create') {
          await tester.enterText(
            find.descendant(
              of: find.byType(Dialog),
              matching: find.byType(TextField),
            ),
            'feature/draft',
          );
        }
        expect(repository.writes, isEmpty);
        await _tap(tester, find.byTooltip('Close'));
        expect(repository.writes, isEmpty);
        await _tap(tester, find.text(entry));
        if (action == 'create') {
          await tester.enterText(
            find.descendant(
              of: find.byType(Dialog),
              matching: find.byType(TextField),
            ),
            ' feature/draft ',
          );
        }
        await tester.tap(find.text(confirm));
        await tester.pump();
        final write = repository.writes.single;
        expect(write.$1, parent);
        expect(write.$2, SessionCommand.git);
        expect(write.$3, {
          'action': {
            'create': 'create-branch',
            'switch': 'switch-branch',
            'merge': 'merge',
          }[action],
          'branch': action == 'create' ? 'feature/draft' : 'feature/sample',
          'version': 'state-a',
          'limit': 200,
        });
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(
          find.byType(Dialog),
          findsNothing,
          reason: 'return takes precedence over a pending write',
        );
        final context = tester.element(find.byType(Scaffold).first);
        unawaited(
          showDialog<void>(
            context: context,
            builder: (_) => const AlertDialog(title: Text('New dialog')),
          ),
        );
        await tester.pumpAndSettle();
        repository.pendingGit!.complete(
          action == 'create' ? OutcomeKind.accepted : OutcomeKind.unknown,
        );
        await tester.pumpAndSettle();
        expect(
          find.text('New dialog'),
          findsOneWidget,
          reason: 'late completion cannot close a newer route',
        );
        await tester.pump(const Duration(seconds: 1));
        expect(repository.writes.length, 1);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        await _unmount(tester, model);
      },
    );
  }

  testWidgets('Git commit retains explanation on an unknown receipt', (
    tester,
  ) async {
    final repository = _WorkspaceRepository()
      ..pendingGit = Completer<OutcomeKind>()
      ..onRead = (resource, parameters) => resource == SessionResource.gitStatus
          ? {
              'available': true,
              'branch': 'workbench-test',
              'scope': '.',
              'version': 'reviewed-v1',
              'section': parameters['section'],
              'offset': parameters['offset'],
              'total': 1,
              'nextOffset': null,
              'counts': {'staged': 1},
              'entries': [
                {'path': 'reviewed.txt', 'index': 'M', 'worktree': '.'},
              ],
            }
          : null;
    final model = await _mount(tester, repository);
    await _addTool(tester, WorkspaceTool.git);
    await _tap(tester, find.text('Changes'));
    await _tap(tester, find.text('Commit · 1'));
    final field = find.descendant(
      of: find.byType(Dialog),
      matching: find.byType(TextField),
    );
    await tester.enterText(field, 'Keep this exact explanation');
    expect(repository.writes, isEmpty);
    await tester.tap(find.text('Confirm commit'));
    await tester.pump();
    expect(find.byType(Dialog), findsOneWidget);
    expect(repository.writes.single.$3, {
      'action': 'commit',
      'message': 'Keep this exact explanation',
      'version': 'reviewed-v1',
      'limit': 200,
    });
    repository.pendingGit!.complete(OutcomeKind.unknown);
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextField>(field).controller!.text,
      'Keep this exact explanation',
    );
    expect(
      tester
          .widget<FilledButton>(
            find.widgetWithText(FilledButton, 'Confirm commit'),
          )
          .onPressed,
      isNull,
    );
    await _tap(tester, find.byTooltip('Close'));
    expect(repository.writes.length, 1);
    await _unmount(tester, model);
  });

  testWidgets('Git commit refuses a changed staged view', (tester) async {
    final repository = _WorkspaceRepository()
      ..onRead = (resource, parameters) => resource == SessionResource.gitStatus
          ? {
              'available': true,
              'branch': 'workbench-test',
              'scope': '.',
              'version': parameters['section'] == 'staged'
                  ? 'changed-v2'
                  : 'reviewed-v1',
              'section': parameters['section'],
              'offset': parameters['offset'],
              'total': 1,
              'nextOffset': null,
              'counts': {'staged': 1},
              'entries': [
                {'path': 'changed.txt', 'index': 'M', 'worktree': '.'},
              ],
            }
          : null;
    final model = await _mount(tester, repository);
    await _addTool(tester, WorkspaceTool.git);
    await _tap(tester, find.text('Changes'));
    await _tap(tester, find.text('Commit · 1'));
    await tester.enterText(
      find.descendant(
        of: find.byType(Dialog),
        matching: find.byType(TextField),
      ),
      'Do not submit stale review',
    );
    expect(
      tester
          .widget<FilledButton>(
            find.widgetWithText(FilledButton, 'Confirm commit'),
          )
          .onPressed,
      isNull,
    );
    expect(repository.writes, isEmpty);
    await _unmount(tester, model);
  });

  testWidgets(
    'dismissing one chat notice preserves the draft and shows new notices',
    (tester) async {
      const initial = 'The desktop gateway is offline. Waiting to reconnect.';
      const replacement = 'History changed; refresh the latest view';
      final repository = _WorkspaceRepository()
        ..onSnapshot = (session) async => snapshotFor(session, notice: initial);
      final model = await _mount(tester, repository);
      final notice = find.byKey(const Key('chat-status-notice'));
      expect(notice, findsOneWidget);
      await tester.enterText(
        find.byKey(const Key('composer')),
        'Keep my draft',
      );
      await _tap(tester, find.byTooltip('Dismiss notice'));
      expect(notice, findsNothing);
      repository.emit(snapshotFor(parent, notice: initial));
      await tester.pumpAndSettle();
      expect(notice, findsNothing);
      repository.emit(snapshotFor(parent, notice: replacement));
      await tester.pumpAndSettle();
      expect(notice, findsOneWidget);
      expect(find.text(replacement), findsOneWidget);
      expect(model.draftText, 'Keep my draft');
      expect(repository.writes, isEmpty);
      await _unmount(tester, model);
    },
  );

  testWidgets('new tab picker uses the reference backdrop and tool order', (
    tester,
  ) async {
    final repository = _WorkspaceRepository();
    final model = await _mount(tester, repository);
    await tester.enterText(find.byType(TextField), 'Keep my draft');
    await _tap(tester, find.byTooltip('New tab'));
    final title = find.text('New tab');
    expect(title, findsOneWidget);
    expect(
      ModalRoute.of(tester.element(title))?.barrierColor,
      const Color(0x660c1626),
    );
    var previousTop = 0.0;
    for (final tool in WorkspaceTool.values) {
      final choice = _choice(tool);
      expect(tester.widget<OutlinedButton>(choice).onPressed, isNotNull);
      final top = tester.getTopLeft(choice).dy;
      expect(top, greaterThan(previousTop));
      previousTop = top;
    }
    expect(repository.reads, isEmpty);
    expect(repository.writes, isEmpty);
    await tester.tapAt(const Offset(1, 1));
    await tester.pumpAndSettle();
    expect(title, findsNothing);
    await _tap(tester, find.byTooltip('New tab'));
    await _tap(tester, find.byTooltip('Close'));
    expect(title, findsNothing);
    expect(find.text('Keep my draft'), findsOneWidget);
    expect(model.draftText, 'Keep my draft');
    await _unmount(tester, model);
  });

  testWidgets('Files and Git open their own tabs and retain panel state', (
    tester,
  ) async {
    final repository = _WorkspaceRepository();
    final model = await _mount(tester, repository);
    await _addTool(tester, WorkspaceTool.files);
    expect(repository.reads.map((request) => request.$2), [
      SessionResource.files,
    ]);
    expect(find.byTooltip('Upload file'), findsOneWidget);
    await _tap(tester, find.text('example.txt'));
    _expectRead(repository.reads.last, SessionResource.filePreview, {
      'path': 'example.txt',
    });
    await _tap(tester, find.byTooltip('Close example.txt tab'));
    await _addTool(tester, WorkspaceTool.git);
    expect(repository.reads.last.$2, SessionResource.gitHistory);
    await _tap(tester, find.text('Changes'));
    expect(find.textContaining('workbench-test'), findsOneWidget);
    expect(find.text('History'), findsOneWidget);
    expect(find.text('Branches'), findsOneWidget);
    await _tap(tester, find.text('example.txt'));
    _expectRead(repository.reads.last, SessionResource.gitDiff, {
      'path': 'example.txt',
      'section': 'unstaged',
    });
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await _addTool(tester, WorkspaceTool.files);
    expect(find.byTooltip('Close Files tab'), findsOneWidget);
    expect(
      repository.reads.where((request) => request.$2 == SessionResource.files),
      hasLength(1),
    );
    await _tap(tester, find.byTooltip('Close Files tab'));
    expect(find.byTooltip('Close Files tab'), findsNothing);
    expect(
      find.byKey(const Key('chat-transcript')).hitTestable(),
      findsOneWidget,
    );
    final beforeReopen = repository.reads.length;
    final watchCount = repository.watched.length;
    unawaited(model.openSession(parent));
    await _settleSessionChange(tester);
    expect(model.loadingHistory, isFalse);
    expect(repository.watched, hasLength(watchCount + 1));
    expect(find.byTooltip('Close Git tab'), findsOneWidget);
    expect(repository.reads, hasLength(beforeReopen));
    expect(repository.writes, isEmpty);
    await _unmount(tester, model);
  });

  testWidgets(
    'Terminal opens after inspection and closing its tab keeps the shell',
    (tester) async {
      final repository = _WorkspaceRepository();
      final model = await _mount(tester, repository);
      await _addTool(tester, WorkspaceTool.terminal);
      _expectRead(repository.reads.first, SessionResource.terminal, {
        'mode': 'pty',
      });
      expect(
        find.descendant(
          of: find.byType(TerminalPanel),
          matching: find.text(
            'Persistent session · Closing the tab keeps the terminal',
          ),
        ),
        findsOneWidget,
      );

      final opens = repository.writes
          .where((item) => item.$3['action'] == 'open')
          .toList();
      expect(opens.single.$2, SessionCommand.terminal);
      expect(repository.terminalSubscriptions, 1);
      await _tap(tester, find.byTooltip('Close Terminal tab'));
      expect(find.byType(TerminalPanel, skipOffstage: false), findsNothing);
      await _settleSessionChange(tester);
      expect(repository.terminalSubscriptions, 0);
      expect(
        repository.writes.where((item) => item.$3['action'] == 'close'),
        isEmpty,
      );
      await _unmount(tester, model);
    },
  );

  testWidgets(
    'Terminal modes preserve drafts; shortcuts separate editing from PTY input',
    (tester) async {
      final repository = _WorkspaceRepository();
      final model = await _mount(tester, repository);
      await _addTool(tester, WorkspaceTool.terminal);
      List<(SessionRef, SessionCommand, Map<String, dynamic>)>
      inputRequests() =>
          repository.writes.where((r) => r.$3['action'] == 'input').toList();
      expect(find.byKey(const Key('terminal-draft-field')), findsNothing);
      final term = tester
          .widget<TerminalView>(find.byType(TerminalView))
          .terminal;
      await _tap(tester, find.byKey(const Key('terminal-input-mode')));
      final field = find.byKey(const Key('terminal-draft-field'));
      await tester.enterText(field, 'a😀b\n下一行');
      final editor = tester.widget<TextField>(field).controller!;
      editor.selection = const TextSelection.collapsed(offset: 3);
      await _tap(tester, find.byKey(const Key('terminal-key-←')));
      expect(editor.selection.baseOffset, 1);
      await _tap(tester, find.byKey(const Key('terminal-key-→')));
      expect(editor.selection.baseOffset, 3);
      await _tap(tester, find.byKey(const Key('terminal-key-Enter')));
      expect(inputRequests().single.$3['data'], '\r');
      expect(editor.text, 'a😀b\n下一行');
      await _tap(tester, find.byKey(const Key('terminal-input-mode')));
      await _tap(tester, find.byKey(const Key('terminal-font-increase')));
      expect(model.presentation['terminalFontSize'], 15);
      expect(
        tester.widget<TerminalView>(find.byType(TerminalView)).terminal,
        same(term),
      );
      await _tap(tester, find.byKey(const Key('terminal-input-mode')));
      expect(editor.text, 'a😀b\n下一行');
      expect(editor.selection.baseOffset, 3);
      await _tap(tester, find.byKey(const Key('terminal-key-Esc')));
      expect(editor.text, isEmpty);
      expect(inputRequests(), hasLength(1));
      term.write('\r\nold output\r\n\x1b[32mfixture> \x1b[0m');
      final prompt = term.buffer.lines[term.buffer.absoluteCursorY].getText();
      final column = term.buffer.cursorX;
      final inputCount = inputRequests().length;
      await _tap(tester, find.text('Clear').last);
      expect(term.buffer.cursorY, 0);
      expect(term.buffer.cursorX, column);
      expect(term.buffer.lines[0].getText(), prompt);
      expect(term.buffer.scrollBack, 0);
      expect(inputRequests(), hasLength(inputCount));
      await _unmount(tester, model);
    },
  );

  testWidgets(
    'Terminal draft submission uses bracketed paste and does not replay unknown input',
    (tester) async {
      final repository = _WorkspaceRepository();
      final model = await _mount(tester, repository);
      await _addTool(tester, WorkspaceTool.terminal);
      await _tap(tester, find.byKey(const Key('terminal-input-mode')));
      final term = tester
          .widget<TerminalView>(find.byType(TerminalView))
          .terminal;
      term.write('\x1b[?2004h');
      final field = find.byKey(const Key('terminal-draft-field'));
      await tester.enterText(field, 'first\n第二行');
      expect(
        repository.writes.where((r) => r.$3['action'] == 'input'),
        isEmpty,
      );
      await _tap(tester, find.byKey(const Key('terminal-submit')));
      final sent = repository.writes
          .where((r) => r.$3['action'] == 'input')
          .toList();
      expect(sent.map((r) => r.$3['data']), [
        '\x1b[200~first\r第二行\x1b[201~',
        '\r',
      ]);
      repository.writes.clear();
      repository.rejectTerminalInput = true;
      await tester.enterText(field, '😀' * 3500);
      await _tap(tester, find.byKey(const Key('terminal-submit')));
      final failed = repository.writes
          .where((r) => r.$3['action'] == 'input')
          .toList();
      expect(failed, hasLength(1));
      final payload = failed.single.$3['data'] as String;
      expect(payload.length, lessThanOrEqualTo(3000));
      expect(payload.runes, isNot(contains(0xfffd)));
      await tester.pump(const Duration(seconds: 2));
      expect(
        repository.writes.where((r) => r.$3['action'] == 'input'),
        hasLength(1),
      );
      expect(find.textContaining('Input is unconfirmed'), findsOneWidget);
      expect(tester.widget<TextField>(field).controller!.text, '😀' * 3500);
      expect(
        tester.widget<TerminalView>(find.byType(TerminalView)).readOnly,
        isTrue,
      );
      await _unmount(tester, model);
    },
  );

  testWidgets(
    'Terminal completion is inline, auto-applies single result, and rejects edited drafts',
    (tester) async {
      final repository = _WorkspaceRepository();
      final model = await _mount(tester, repository);
      await _addTool(tester, WorkspaceTool.terminal);
      await _tap(tester, find.byKey(const Key('terminal-input-mode')));
      final field = find.byKey(const Key('terminal-draft-field'));
      repository.completionResult = {
        'replaceStart': 3,
        'replaceEnd': 5,
        'candidates': [
          {'label': 'notes/', 'insertText': 'notes/'},
        ],
      };
      await tester.enterText(field, 'cd no');
      await _tap(tester, find.byKey(const Key('terminal-key-Tab')));
      expect(tester.widget<TextField>(field).controller!.text, 'cd notes/');
      repository.terminalCompletion = Completer<Map<String, Object?>>();
      await tester.enterText(field, 'cd no');
      await tester.tap(find.byKey(const Key('terminal-key-Tab')));
      await tester.pump();
      await tester.enterText(field, 'keep this draft');
      repository.terminalCompletion!.complete(repository.completionResult);
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(field).controller!.text,
        'keep this draft',
      );
      expect(find.text('notes/'), findsNothing);
      expect(
        repository.writes.where((r) => r.$3['action'] == 'input'),
        isEmpty,
      );
      await _unmount(tester, model);
    },
  );

  for (final create in [false, true]) {
    testWidgets(
      'Side chat ${create ? 'creates' : 'opens'} in the original instance',
      (tester) async {
        final repository = _WorkspaceRepository();
        final model = await _mount(tester, repository);
        await _addTool(tester, WorkspaceTool.sideChat);
        _expectRead(repository.reads.single, SessionResource.sideChats, {
          'view': 'native',
        });
        expect(repository.writes, isEmpty);
        await _tap(
          tester,
          find.text(create ? 'New side chat' : 'Saved side chat'),
        );
        await _settleSessionChange(tester);
        expect(model.selected?.id, create ? 'created-side' : 'existing-side');
        expect(model.selected?.entry, parent.entry);
        expect(model.selected?.environment, parent.environment);
        if (create) {
          final (session, command, parameters) = repository.writes.single;
          expect(session, parent);
          expect(command, SessionCommand.sideChat);
          expect(parameters['action'], 'create');
          expect(parameters['creationId'], isNotEmpty);
        } else {
          expect(repository.writes, isEmpty);
        }
        expect(find.byTooltip('Close Side chat tab'), findsOneWidget);
        await _tap(
          tester,
          find
              .byTooltip(
                create
                    ? 'Close Created side chat tab'
                    : 'Close Saved side chat tab',
              )
              .last,
        );
        await _settleSessionChange(tester);
        expect(model.selected, parent);
        expect(
          repository.writes.where(
            (request) => request.$3['action'] == 'delete',
          ),
          isEmpty,
        );
        await _unmount(tester, model);
      },
    );
  }

  testWidgets(
    'Subagents reads saved records and pauses when the tab is hidden',
    (tester) async {
      final repository = _WorkspaceRepository();
      final model = await _mount(tester, repository);
      await _addTool(tester, WorkspaceTool.subagents);
      _expectRead(repository.reads.single, SessionResource.subagents, {});
      expect(find.text('Nested agent'), findsNWidgets(2));
      await _tap(tester, find.text('Nested agent').first);
      expect(repository.reads.last.$3, {'id': 'agent-b'});
      expect(find.text('Last recorded: completed'), findsOneWidget);
      expect(find.text('Showing the latest 10 turns only.'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('workspace-floating-window')), findsNothing);
      await _tap(tester, find.widgetWithText(TextButton, 'Chats'));
      await tester.pump(const Duration(seconds: 11));
      expect(repository.reads, hasLength(2));
      expect(repository.writes, isEmpty);
      await _unmount(tester, model);
    },
  );

  testWidgets(
    'Subagent detail closes before the tool and rejects a late result',
    (tester) async {
      final repository = _WorkspaceRepository()
        ..pendingAgent = Completer<Map<String, Object?>>();
      final model = await _mount(tester, repository);
      await _addTool(tester, WorkspaceTool.subagents);
      await _tap(tester, find.text('Nested agent').first);
      expect(
        find.byKey(const Key('workspace-floating-window')),
        findsOneWidget,
      );
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      repository.pendingAgent!.complete({
        'turns': [
          {
            'status': 'completed',
            'messages': [
              {'role': 'assistant', 'text': 'Late private record'},
            ],
          },
        ],
      });
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('workspace-floating-window')), findsNothing);
      expect(find.text('Late private record'), findsNothing);
      expect(find.text('Nested agent'), findsNWidgets(2));
      expect(repository.writes, isEmpty);
      await _unmount(tester, model);
    },
  );

  testWidgets(
    'Subagent quotes only the selected message without replacing a draft',
    (tester) async {
      final repository = _WorkspaceRepository();
      final model = await _mount(tester, repository);
      model.editDraft('Keep my draft');
      await _addTool(tester, WorkspaceTool.subagents);
      await _tap(tester, find.text('Nested agent').first);
      await _tap(tester, find.text('Quote'));
      expect(model.draftText, 'Keep my draft');
      expect(model.draftOptions['quotes'], isNotEmpty);
      expect(repository.writes, isEmpty);
      expect(
        find.byKey(const Key('chat-transcript')).hitTestable(),
        findsOneWidget,
      );
      await _unmount(tester, model);
    },
  );

  testWidgets(
    'Web capability rules disable unavailable tools but allow provider tasks',
    (tester) async {
      final repository = _WorkspaceRepository()
        ..onSnapshot = (session) async => snapshotFor(
          session,
          metadata:
              '{"session":{},"capabilities":{"terminal":false,"tasks":true}}',
        );
      final model = await _mount(tester, repository, session: sessionB);
      await _tap(tester, find.byTooltip('New tab'));
      for (final tool in [WorkspaceTool.terminal, WorkspaceTool.sideChat]) {
        expect(tester.widget<OutlinedButton>(_choice(tool)).onPressed, isNull);
      }
      expect(
        find.text('This client does not provide this capability yet'),
        findsNWidgets(2),
      );
      expect(repository.reads, isEmpty);
      await _tap(tester, _choice(WorkspaceTool.subagents));
      expect(find.text('Provider background task'), findsOneWidget);
      expect(repository.reads.single.$2, SessionResource.tasks);
      expect(repository.writes, isEmpty);
      await _unmount(tester, model);
    },
  );

  testWidgets('account changes discard stale picker results and tools', (
    tester,
  ) async {
    var account = 'account-a';
    final repository = _WorkspaceRepository()
      ..onSnapshot = (session) async => snapshotFor(session, account: account);
    final model = await _mount(tester, repository);
    await _addTool(tester, WorkspaceTool.files);
    await _tap(tester, find.byTooltip('New tab'));
    account = 'account-b';
    repository.emit(snapshotFor(parent, account: account));
    await tester.pumpAndSettle();
    await _tap(tester, _choice(WorkspaceTool.git));
    expect(find.byTooltip('Close Files tab'), findsNothing);
    expect(find.byTooltip('Close Git tab'), findsNothing);
    expect(repository.reads.map((request) => request.$2), [
      SessionResource.files,
    ]);
    await _unmount(tester, model);
  });

  for (final locale in ['zh', 'en']) {
    testWidgets('picker scrolls with large $locale text on a narrow screen', (
      tester,
    ) async {
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final repository = _WorkspaceRepository()
        ..savedPreferences = UiPreferences(
          theme: 'dark',
          locale: locale,
          readInbox: const [],
        );
      final model = await _mount(
        tester,
        repository,
        size: const Size(320, 640),
      );
      await _tap(tester, find.byTooltip(locale == 'zh' ? '新标签页' : 'New tab'));
      await tester.ensureVisible(_choice(WorkspaceTool.subagents));
      await tester.pumpAndSettle();
      expect(_choice(WorkspaceTool.subagents).hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
      await _unmount(tester, model);
    });
  }
}
