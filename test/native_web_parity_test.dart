import 'dart:convert';
import 'dart:io';

import 'package:bridge_mobile/data/bridge_types.dart';
import 'package:bridge_mobile/src/rust/api/client.dart';
import 'package:bridge_mobile/src/rust/frb_generated.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const library = String.fromEnvironment('BRIDGE_NATIVE_LIB');
  test(
    'production desktop HTTP handler accepts native business and bounded file requests',
    () async {
      final root = await Directory('.tmp').absolute.create(recursive: true);
      final directory = await root.createTemp('web-parity-');
      final desktop = Directory(
        const String.fromEnvironment(
          'BRIDGE_DESKTOP_ROOT',
          defaultValue: '../codex-mobile-bridge',
        ),
      ).absolute;
      expect(
        File('${desktop.path}/bridge/api/httpd.py').existsSync(),
        isTrue,
        reason: 'Desktop checkout is required for the real HTTP fixture',
      );
      final process = await Process.start(
        Platform.isWindows ? 'python' : 'python3',
        [
          '-B',
          'scripts/web_parity_fixture.py',
          '--desktop',
          desktop.path,
          '--directory',
          directory.path,
        ],
      );
      final errors = StringBuffer();
      final stderr = process.stderr
          .transform(utf8.decoder)
          .listen(errors.write);
      BridgeClient? clientToClose;
      var nativeInitialized = false;
      addTearDown(() async {
        try {
          await clientToClose?.pause();
          clientToClose?.dispose();
          if (nativeInitialized) RustLib.dispose();
        } finally {
          try {
            process.stdin.writeln('stop');
            await process.stdin.flush();
            await process.stdin.close();
            await process.exitCode.timeout(const Duration(seconds: 10));
          } catch (_) {
            process.kill();
            await process.exitCode;
          }
          await stderr.cancel();
          if (!directory.path.startsWith(
            '${root.path}${Platform.pathSeparator}web-parity-',
          )) {
            throw StateError('Invalid cleanup path');
          }
          await directory.delete(recursive: true);
        }
        expect(
          errors.toString().contains('Traceback'),
          isFalse,
          reason: errors.toString(),
        );
      });
      final first = await process.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .first
          .timeout(const Duration(seconds: 30));
      final info = jsonDecode(first) as Map<String, dynamic>;
      await RustLib.init(externalLibrary: ExternalLibrary.open(library));
      nativeInitialized = true;
      final computer = Computer(
        id: newId(),
        name: 'Synthetic desktop',
        baseUrl: info['origin'],
      );
      final client = await BridgeClient.open(
        computer: computer,
        databasePath: '${directory.path}/state.sqlite',
        platform: 'iOS',
        credentials: null,
      );
      clientToClose = client;
      await client.login(username: 'fixture', password: 'fixture-only');
      final session = SessionRef(
        computerId: computer.id,
        provider: Provider.codex,
        entry: '',
        environment: 'local',
        id: info['session'],
      );
      final snapshot = await client.snapshot(session: session);
      await _verifyInspections(directory, computer, session);
      await _verifyAutomaticHistory(directory, computer, session);
      await _verifyReadPages(directory, computer, session);
      await _verifyConversationSync(directory, computer, session);
      await _verifyOfflineDelivery(client, directory, snapshot);
      await _verifyOfflineHistory(client, directory, computer, session);
      await _verifyApprovals(client, directory, session);
      await _verifyMessageManagement(client, directory, session);
      final activity = await client.gatewayResource(
        provider: Provider.codex,
        entry: '',
        resource: GatewayResource.sessionActivity,
        parameters: jsonEncode({
          'hosts': {
            'local': [session.id],
          },
        }),
      );
      expect(
        (jsonDecode(activity.data)['sessions'] as List).single['turnStatus'],
        'inProgress',
      );
      Future<Map<String, dynamic>> read(
        SessionResource resource,
        Map<String, Object?> args,
      ) async => jsonDecode(
        await client.sessionResource(
          session: session,
          resource: resource,
          parameters: jsonEncode(args),
        ),
      ) as Map<String, dynamic>;
      Future<BusinessReply> write(
        SessionCommand command,
        Map<String, Object?> args,
      ) => client.sessionCommand(
        session: session,
        account: snapshot.accountIdentity,
        token: snapshot.controlToken,
        id: newId(),
        command: command,
        parameters: jsonEncode(args),
      );
      final organization = await read(SessionResource.organization, {});
      expect(organization['projectId'], isNull);
      final membershipRequest = newId();
      final membership = await write(SessionCommand.organization, {
        'id': membershipRequest,
        'kind': 'project',
        'targetId': 'fixture-choice',
        'expectedId': null,
      });
      expect(membership.outcome.kind, OutcomeKind.accepted);
      expect(jsonDecode(membership.data)['projectId'], 'fixture-choice');
      final duplicateMembership = await write(SessionCommand.organization, {
        'id': membershipRequest,
        'kind': 'project',
        'targetId': 'fixture-choice',
        'expectedId': null,
      });
      expect(duplicateMembership.outcome.kind, OutcomeKind.accepted);
      final sidebarCalls = File('${directory.path}/organization-calls.jsonl');
      expect(await sidebarCalls.readAsLines(), hasLength(1));
      final unconfirmedSidebar = File(
        '${directory.path}/organization-unconfirmed',
      );
      await unconfirmedSidebar.writeAsString('1');
      final uncertainMembership = await write(SessionCommand.organization, {
        'id': newId(),
        'kind': 'section',
        'targetId': 'fixture-choice',
        'expectedId': null,
      });
      expect(uncertainMembership.outcome.kind, OutcomeKind.unknown);
      await unconfirmedSidebar.delete();
      expect(
        (await read(SessionResource.organization, {}))['sectionId'],
        'fixture-choice',
      );
      expect(await sidebarCalls.readAsLines(), hasLength(2));
      final listing = await read(SessionResource.files, {});
      final cachedQuota = await read(SessionResource.accountQuota, {});
      expect(cachedQuota['fixtureRefresh'], isFalse);
      expect(
        cachedQuota['limits'].single['windows'].single['remainingPercent'],
        0,
      );
      expect(
        (await read(SessionResource.accountQuota, {
          'refresh': true,
        }))['fixtureRefresh'],
        isTrue,
      );
      await expectLater(
        read(SessionResource.accountQuota, {'entry': 'another'}),
        throwsA(anything),
      );
      expect(listing['sort'], 'name-asc');
      expect(
        (listing['entries'] as List).map((e) => e['name']),
        contains('hello.txt'),
      );
      final bySize = await read(SessionResource.files, {'sort': 'size-desc'});
      expect(bySize['sort'], 'size-desc');
      final bySizeEntries = (bySize['entries'] as List).where(
        (e) => e['kind'] == 'file',
      );
      expect(bySizeEntries.first['name'], 'large.bin');
      await expectLater(
        read(SessionResource.files, {'sort': 'ordinary'}),
        throwsA(anything),
      );
      final preview = await read(SessionResource.filePreview, {
        'path': 'hello.txt',
      });
      expect(preview['text'], 'Hello 世界\nline two\n');
      final hostListing = await read(SessionResource.files, {
        'scope': 'host',
        'path': directory.path,
      });
      expect(
        (hostListing['entries'] as List).map((e) => e['path']),
        contains(info['hostFile']),
      );
      expect(hostListing['projectPath'], isNull);
      final hostPreview = await read(SessionResource.filePreview, {
        'scope': 'host',
        'path': info['hostFile'],
      });
      expect(hostPreview['text'], 'Authorized host file\n');
      final hostDownload = await client.downloadHostChunk(
        session: session,
        account: snapshot.accountIdentity,
        path: info['hostFile'],
        archive: false,
        offset: 0,
        etag: '',
      );
      expect(utf8.decode(hostDownload.data), hostPreview['text']);
      final downloadInfo = await read(SessionResource.downloadInfo, {
        'scope': 'host',
        'path': info['hostFile'],
      });
      expect(downloadInfo['size'], hostDownload.total);
      expect(downloadInfo['clickDownloadMiB'], isA<int>());
      final previewChunk = await client.previewFileChunk(
        session: session,
        account: snapshot.accountIdentity,
        path: info['hostFile'],
        hostScope: true,
        offset: 0,
        etag: '',
      );
      expect(previewChunk.data, hostDownload.data);
      await expectLater(
        read(SessionResource.downloadInfo, {
          'path': 'hello.txt',
          'explicit': true,
        }),
        throwsA(anything),
      );
      final oversizedPreview = File('${info['project']}/oversized-preview.pdf');
      final oversizedHandle = await oversizedPreview.open(mode: FileMode.write);
      await oversizedHandle.truncate(21 * 1024 * 1024);
      await oversizedHandle.close();
      expect(
        (await read(SessionResource.downloadInfo, {
          'path': 'oversized-preview.pdf',
        }))['size'],
        21 * 1024 * 1024,
      );
      await expectLater(
        client.previewFileChunk(
          session: session,
          account: snapshot.accountIdentity,
          path: 'oversized-preview.pdf',
          hostScope: false,
          offset: 0,
          etag: '',
        ),
        throwsA(anything),
      );
      await oversizedPreview.delete();
      final uploaded = File('${directory.path}/host-upload.txt');
      final uploadId = newId();
      Future<BusinessReply> upload(String id, String path, {String? account}) =>
          client.uploadWorkspace(
            session: session,
            account: account ?? snapshot.accountIdentity,
            id: id,
            path: path,
            bytes: utf8.encode('Selected host destination'),
            hostScope: true,
          );
      final uploadReply = await upload(uploadId, uploaded.path);
      expect(uploadReply.outcome.kind, OutcomeKind.accepted);
      expect(jsonDecode(uploadReply.data)['path'], uploaded.path);
      expect(await uploaded.readAsString(), 'Selected host destination');
      expect(
        (await upload(uploadId, uploaded.path)).outcome.kind,
        OutcomeKind.accepted,
      );
      await expectLater(upload(newId(), 'relative.txt'), throwsA(anything));
      final staleUpload = File('${directory.path}/wrong-account.txt');
      await expectLater(
        upload(newId(), staleUpload.path, account: 'previous-account'),
        throwsA(anything),
      );
      expect(await staleUpload.exists(), isFalse);
      await expectLater(
        read(SessionResource.gitStatus, {'scope': 'host'}),
        throwsA(anything),
      );
      await expectLater(
        read(SessionResource.files, {'scope': 'host', 'path': '/'}),
        throwsA(anything),
      );
      final chart = await read(SessionResource.visualization, {
        'id': info['visualization'],
      });
      expect(chart['text'], '<button>Contract chart</button>');
      expect(chart['revision'], matches(RegExp(r'^[a-f0-9]{64}$')));
      await expectLater(
        read(SessionResource.visualization, {'id': '../chart.html'}),
        throwsA(anything),
      );

      final clients = await client.clients();
      expect(
        clients.any((c) => c.provider == Provider.antigravity && c.readable),
        isTrue,
      );
      final antigravity = (await client.sessions(
        provider: Provider.antigravity,
        query: '',
        offset: 0,
      )).sessions.single.session;
      final agSnapshot = await client.snapshot(session: antigravity);
      expect(agSnapshot.history.messages.single.text, 'Native AG answer');
      expect(agSnapshot.capabilities.send, isTrue);
      expect(agSnapshot.capabilities.approve, isFalse);
      final agId = newId();
      final agSend = await client.send(
        session: antigravity,
        token: agSnapshot.controlToken,
        id: agId,
        text: 'Synthetic follow-up',
        attachments: [],
        steer: false,
      );
      expect(agSend.kind, OutcomeKind.accepted);
      final agCalls = (jsonDecode(
        await File('${directory.path}/antigravity-calls.json').readAsString(),
      ) as List).where((row) => row['provider'] == 'antigravity').toList();
      expect(agCalls.single['sessionId'], 'ag-fixture');
      expect(agCalls.single['body']['id'], agId);
      expect(agCalls.single['body']['text'], 'Synthetic follow-up');
      expect(agCalls.single['body']['mode'], 'send');
      Future<BusinessReply> revert(
        String id, {
        bool conversationOnly = true,
        String? token,
      }) => client.sessionCommand(
        session: antigravity,
        account: agSnapshot.accountIdentity,
        token: token ?? agSnapshot.controlToken,
        id: id,
        command: SessionCommand.revert,
        parameters: jsonEncode({
          'stepIndex': 2,
          'messageId': 'a' * 64,
          'conversationOnly': conversationOnly,
        }),
      );
      await expectLater(revert(newId(), token: 'old-token'), throwsA(anything));
      final unavailable = await File('${directory.path}/antigravity-no-revert')
          .create();
      await expectLater(revert(newId()), throwsA(anything));
      await unavailable.delete();
      expect((await revert(newId())).outcome.kind, OutcomeKind.accepted);
      expect(
        (await revert(newId(), conversationOnly: false)).outcome.kind,
        OutcomeKind.accepted,
      );
      await File('${directory.path}/antigravity-revert-drop').create();
      final uncertainRevert = newId();
      expect((await revert(uncertainRevert)).outcome.kind, OutcomeKind.unknown);
      expect((await revert(uncertainRevert)).outcome.kind, OutcomeKind.unknown);
      await expectLater(revert(newId()), throwsA(anything));
      final revertCalls = (jsonDecode(
        await File('${directory.path}/antigravity-calls.json').readAsString(),
      ) as List).where((row) => row['action'] == 'revert').toList();
      final reverts = revertCalls.map((row) => row['body']).toList();
      expect(reverts.map((body) => body['conversationOnly']), [
        true,
        false,
        true,
      ]);
      expect(revertCalls.map((row) => row['sessionId']).toSet(), {
        'ag-fixture',
      });
      expect(reverts.last['id'], uncertainRevert);
      await File('${directory.path}/antigravity-readonly').create();
      final readOnlyAg = await client.snapshot(session: antigravity);
      expect(readOnlyAg.capabilities.send, isFalse);
      await expectLater(
        client.send(
          session: antigravity,
          token: agSnapshot.controlToken,
          id: newId(),
          text: 'Stale write',
          attachments: [],
          steer: false,
        ),
        throwsA(anything),
      );
      expect(
        (jsonDecode(
          await File('${directory.path}/antigravity-calls.json').readAsString(),
        ) as List).where((row) => row['action'] == 'send'),
        hasLength(1),
      );
      var offset = 0;
      final complete = StringBuffer();
      while (true) {
        final detail = await read(SessionResource.messageDetail, {
          'key': 'native-fixture.row',
          'version': 'v1',
          'offset': offset,
        });
        expect(detail['key'], 'row');
        expect(detail['offset'], offset);
        expect(detail['version'], 'v1');
        complete.write(detail['text']);
        if (detail['next'] == null) break;
        offset = detail['next'];
      }
      expect(complete.toString(), List.filled(12000, '完整内容 ').join());
      final gitFolder = await Directory('${info['project']}/untracked')
          .create();
      for (var index = 0; index < 201; index++) {
        await File('${gitFolder.path}/file-$index.txt').create();
      }
      final paged = await read(SessionResource.gitStatus, {
        'limit': 200,
        'offset': 0,
        'collapseUntracked': true,
        'section': 'all',
      });
      expect(paged['counts']['untracked'], 201);
      expect((paged['entries'] as List).single['directory'], isTrue);
      final pageArgs = {
        'limit': 200,
        'section': 'untracked',
        'untrackedPath': 'untracked/',
        'version': paged['version'],
      };
      final firstPage = await read(SessionResource.gitStatus, {
        ...pageArgs,
        'offset': 0,
      });
      expect(firstPage['entries'], hasLength(200));
      final secondOffset = firstPage['nextOffset'];
      expect(secondOffset, 200);
      final secondPage = await read(SessionResource.gitStatus, {
        ...pageArgs,
        'offset': secondOffset,
      });
      expect(secondPage['entries'], hasLength(1));
      expect(secondPage['nextOffset'], isNull);
      await File('${gitFolder.path}/later.txt').create();
      await expectLater(
        read(SessionResource.gitStatus, {...pageArgs, 'offset': secondOffset}),
        throwsA(anything),
      );
      await gitFolder.delete(recursive: true);
      await File('${info['project']}/hello.txt')
          .writeAsString('Hello changed\n');
      final staleGit = await read(SessionResource.gitStatus, {});
      Future<Map<String, dynamic>> git(
        String action, [
        Map<String, Object?> fields = const {},
      ]) async {
        final status = await read(SessionResource.gitStatus, {});
        final result = await write(SessionCommand.git, {
          'action': action,
          'version': status['version'],
          ...fields,
        });
        expect(result.outcome.kind, OutcomeKind.accepted, reason: result.data);
        return jsonDecode(result.data);
      }

      await git('stage', {'path': 'hello.txt'});
      expect(
        (await read(SessionResource.gitDiff, {
          'path': 'hello.txt',
          'section': 'staged',
        }))['text'],
        contains('Hello changed'),
      );
      final denied = await write(SessionCommand.git, {
        'action': 'unstage',
        'path': 'hello.txt',
        'version': staleGit['version'],
      });
      expect(denied.outcome.kind, OutcomeKind.unknown);
      final database = await LocalDatabase.open(
        path: '${directory.path}/state.sqlite',
      );
      await database.markReviewed(
        session: session,
        account: snapshot.accountIdentity,
        id: denied.outcome.id,
        confirmed: true,
      );
      await git('unstage', {'path': 'hello.txt'});
      await git('stage', {'path': 'hello.txt'});
      await git('commit', {'message': 'Native FFI commit'});
      final history = await read(SessionResource.gitHistory, {
        'limit': 40,
        'ref': 'current',
      });
      expect(
        (history['commits'] as List).first['subject'],
        'Native FFI commit',
      );
      await git('create-branch', {'branch': 'fixture-feature'});
      await File('${info['project']}/hello.txt')
          .writeAsString('feature branch\n');
      await git('stage', {'path': 'hello.txt'});
      await git('commit', {'message': 'Feature'});
      await git('switch-branch', {'branch': 'fixture-main'});
      await File('${info['project']}/hello.txt').writeAsString('main branch\n');
      await git('stage', {'path': 'hello.txt'});
      await git('commit', {'message': 'Main'});
      expect(
        (await git('merge', {'branch': 'fixture-feature'}))['outcome'],
        'conflict',
      );
      await git('abort-merge');
      expect((await read(SessionResource.gitStatus, {}))['operation'], isNull);
      database.dispose();
      final firstChunk = await client.downloadChunk(
        session: session,
        account: snapshot.accountIdentity,
        path: 'large.bin',
        archive: false,
        offset: 0,
        etag: '',
      );
      expect(firstChunk.data.length, 4194304);
      expect(firstChunk.etag, isNotEmpty);
      final last = await client.downloadChunk(
        session: session,
        account: snapshot.accountIdentity,
        path: 'large.bin',
        archive: false,
        offset: firstChunk.data.length,
        etag: firstChunk.etag,
      );
      expect(firstChunk.data.length + last.data.length, 5120000);
      final archive = await client.downloadChunk(
        session: session,
        account: snapshot.accountIdentity,
        path: 'folder',
        archive: true,
        offset: 0,
        etag: '',
      );
      expect(archive.data.take(2), [80, 75]);
      await File('${info['project']}/large.bin').writeAsBytes([1, 2, 3]);
      await expectLater(
        client.downloadChunk(
          session: session,
          account: snapshot.accountIdentity,
          path: 'large.bin',
          archive: false,
          offset: firstChunk.data.length,
          etag: firstChunk.etag,
        ),
        throwsA(anything),
      );
      expect(
        (await read(SessionResource.sideChats, {'view': 'native'}))['chats'],
        isEmpty,
      );
      expect(
        (await write(SessionCommand.sideChat, {
          'action': 'create',
          'creationId': newId(),
        })).outcome.kind,
        OutcomeKind.accepted,
      );
      final terminal = newId();
      final terminalInfo = await read(SessionResource.terminal, {
        'mode': 'pty',
      });
      expect(terminalInfo['mode'], 'pty');
      expect(terminalInfo['cwd'], info['project']);
      final opened = await write(SessionCommand.terminal, {
        'action': 'open',
        'id': terminal,
        'cols': 80,
        'rows': 24,
      });
      expect(opened.outcome.kind, OutcomeKind.accepted);
      expect(jsonDecode(opened.data)['running'], isTrue);
      expect(
        (await write(SessionCommand.terminal, {
          'action': 'resize',
          'id': terminal,
          'cols': 120,
          'rows': 40,
        })).outcome.kind,
        OutcomeKind.accepted,
      );
      final input = {
        'action': 'input',
        'id': terminal,
        'inputId': newId(),
        'data': "printf 'PTY-%s\\n' '已读'; /bin/stty size\r",
      };
      expect(
        (await write(SessionCommand.terminal, input)).outcome.kind,
        OutcomeKind.accepted,
      );
      expect(
        (await write(SessionCommand.terminal, input)).outcome.kind,
        OutcomeKind.accepted,
      );
      Future<Map<String, dynamic>> readTerminal(int after) => read(
        SessionResource.terminal,
        {'id': terminal, 'mode': 'pty', 'after': after, 'waitMs': 250},
      );
      if (info['localPty'] == true) {
        final output = StringBuffer();
        var cursor = 0;
        for (var attempt = 0; attempt < 16; attempt++) {
          final reply = await readTerminal(cursor);
          expect(reply['reset'], isFalse);
          expect(reply['running'], isTrue);
          output.write(reply['output']);
          cursor = reply['cursor'] as int;
          if (RegExp(
            r'40 120\r?\n.*fixture> ',
            dotAll: true,
          ).hasMatch(output.toString())) {
            break;
          }
        }
        expect('PTY-已读'.allMatches(output.toString()), hasLength(1));
        expect(output.toString(), matches(RegExp(r'40 120\r?\n')));
        expect((await readTerminal(cursor))['cursor'], cursor);
      }
      final completion = await write(SessionCommand.terminal, {
        'action': 'complete',
        'id': terminal,
        'text': 'cat fo',
        'selectionStart': 6,
      });
      expect(
        jsonDecode(completion.data)['candidates'][0]['insertText'],
        'folder/',
      );
      expect(
        (await write(SessionCommand.terminal, {
          'action': 'close',
          'id': terminal,
        })).outcome.kind,
        OutcomeKind.accepted,
      );
      if (info['localPty'] == true) {
        var closed = false;
        for (var attempt = 0; attempt < 12; attempt++) {
          closed = (await readTerminal(0))['running'] == false;
          if (closed) break;
          await Future<void>.delayed(const Duration(milliseconds: 120));
        }
        expect(closed, isTrue);
      }
      final gateway = await client.gatewayResource(
        provider: Provider.codex,
        entry: '',
        resource: GatewayResource.projects,
        parameters: '{}',
      );
      final registered = await client.gatewayCommand(
        provider: Provider.codex,
        entry: '',
        identity: gateway.identity,
        id: newId(),
        command: GatewayCommand.registerProject,
        parameters: jsonEncode({
          'path': info['project'],
          'host': 'local',
          'kind': 'cli',
          'createDirectory': false,
        }),
      );
      expect(
        registered.outcome.kind,
        OutcomeKind.accepted,
        reason: registered.data,
      );
      await File('${directory.path}/account-state.txt')
          .writeAsString('account-two');
      await expectLater(
        client.gatewayCommand(
          provider: Provider.codex,
          entry: '',
          identity: gateway.identity,
          id: newId(),
          command: GatewayCommand.registerProject,
          parameters: jsonEncode({
            'path': info['project'],
            'host': 'local',
            'kind': 'cli',
            'createDirectory': false,
          }),
        ),
        throwsA(anything),
      );
      expect(
        await File('${directory.path}/registered').readAsString(),
        '1',
        reason: 'Stale account writes must never reach the HTTP handler',
      );
      await File('${directory.path}/delay-projects').create();
      final lateRead = expectLater(
        client.gatewayResource(
          provider: Provider.codex,
          entry: '',
          resource: GatewayResource.projects,
          parameters: '{}',
        ),
        throwsA(anything),
      );
      for (
        var i = 0;
        !await File('${directory.path}/reading-projects').exists();
        i++
      ) {
        if (i > 200) {
          fail('The real HTTP handler did not start the delayed read');
        }
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      await File('${directory.path}/account-state.txt')
          .writeAsString('account-three');
      await lateRead;
    },
    skip: library.isEmpty
        ? 'Requires built Rust library and sibling desktop checkout'
        : false,
    timeout: const Timeout(Duration(minutes: 2)),
  );
}

Future<void> _verifyConversationSync(
  Directory directory,
  Computer computer,
  SessionRef session,
) async {
  final fixture = File('${directory.path}/conversation-sync.json');
  await fixture.writeAsString('{}');
  final path = '${directory.path}/conversation-sync.sqlite';
  final client = await BridgeClient.open(
    computer: computer,
    databasePath: path,
    platform: 'iOS',
  );
  BridgeClient? reopened;
  try {
    await client.login(username: 'fixture', password: 'fixture-only');
    final recent = await client.snapshot(session: session);
    expect(recent.history.epoch, 'sync-v1');
    final watchId = newId();
    final snapshots = <String>[];
    final watchErrors = <String>[];
    Future<void> until(bool Function() ready, String reason) async {
      for (var n = 0; n < 500 && !ready(); n++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(ready(), isTrue, reason: reason);
    }

    final trace = File('${directory.path}/event-subscriptions.json');
    Map<String, dynamic> subscriptions() => trace.existsSync()
        ? jsonDecode(trace.readAsStringSync()) as Map<String, dynamic>
        : {};
    final subscription = client
        .watchSession(session: session, subscriptionId: watchId)
        .listen((event) {
          if (event.snapshot case final snapshot?) {
            snapshots.add(
              snapshot.history.messages.map((row) => row.text).join('\n'),
            );
          } else {
            watchErrors.add(event.message);
          }
        });
    try {
      await until(() => snapshots.isNotEmpty, 'Initial SSE snapshot arrives');
      expect(watchErrors, isEmpty);
      expect(subscriptions(), {
        'acquired': 1,
        'released': 0,
        'active': 1,
        'sources': 1,
        'specs': [
          [
            {
              'kind': 'session',
              'provider': 'codex',
              'entry': '',
              'host': 'local',
              'id': session.id,
            },
          ],
        ],
      });
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(
        snapshots,
        hasLength(1),
        reason: 'An idle source does not reread history',
      );
      final pending = File('${fixture.path}.pending');
      await pending.writeAsString(
        jsonEncode({'sequence': 2, 'answer': 'Event-refreshed answer'}),
      );
      await pending.rename(fixture.path);
      await until(
        () => snapshots.any((text) => text.contains('Event-refreshed answer')),
        'A source change refreshes history over the existing SSE subscription',
      );
      expect(subscriptions()['acquired'], 1);
      expect(watchErrors, isEmpty);
    } finally {
      await client
          .cancelWatch(subscriptionId: watchId)
          .timeout(const Duration(seconds: 1));
      await subscription.cancel();
    }
    await until(
      () => subscriptions()['released'] == 1,
      'Cancellation releases the server subscription',
    );
    expect(subscriptions()['active'], 0);
    expect(subscriptions()['sources'], 0);
    final snapshotCount = snapshots.length;
    await fixture.writeAsString('{}');
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(snapshots.length, snapshotCount);
    expect(subscriptions()['acquired'], 1);
    expect(
      recent.history.messages.where((r) => r.role == 'user'),
      hasLength(10),
    );
    expect(recent.history.hasMore, isTrue);
    final descriptor = recent.history.messages.singleWhere(
      (r) => jsonDecode(r.metadata)['kind'] == 'processPage',
    );
    final group = jsonDecode(descriptor.metadata) as Map;
    final older = await client.history(
      session: session,
      before: recent.history.before!,
    );
    expect(older.messages.first.text, 'Question 10');
    Future<Map<String, dynamic>> read(Map<String, Object?> parameters) async =>
        jsonDecode(
          await client.sessionResource(
            session: session,
            resource: SessionResource.historySync,
            parameters: jsonEncode(parameters),
          ),
        ) as Map<String, dynamic>;
    final processRows = <Map<String, dynamic>>[];
    String? next;
    do {
      final page = await read({
        'mode': 'process',
        'key': descriptor.id,
        'groupVersion': group['version'],
        'after': ?next,
      });
      processRows.addAll(
        (page['rows'] as List).map((r) => Map<String, dynamic>.from(r)),
      );
      next = page['next'] as String?;
    } while (next != null);
    expect(processRows, hasLength(45));
    expect(processRows.last['text'], 'Native process 44\n\nok');
    final body = StringBuffer();
    var offset = 0;
    for (;;) {
      final page = await read({
        'mode': 'body',
        'key': processRows.first['detailCursor'],
        'version': processRows.first['version'],
        'offset': offset,
      });
      body.write(page['text']);
      if (page['next'] == null) break;
      offset = page['next'] as int;
    }
    expect(body.toString(), 'Native process 0\n\n${'完整😀内容 ' * 1200}');
    List<ChatMessage> cached = [];
    for (var attempt = 0; attempt < 200; attempt++) {
      cached = [];
      var offset = 0;
      for (;;) {
        final page = await client.offlineHistory(
          session: session,
          offset: offset,
        );
        cached.addAll(page.messages);
        if (!page.hasMore) break;
        offset += 40;
      }
      if (cached
          .where((r) => r.id == processRows.first['key'])
          .any((r) => r.text == body.toString())) {
        break;
      }
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(
      cached.where(
        (r) =>
            r.role == 'activity' &&
            jsonDecode(r.metadata)['kind'] != 'offlineProcessPage',
      ),
      hasLength(45),
    );
    expect(
      cached.singleWhere((r) => r.id == processRows.first['key']).text,
      body.toString(),
    );
    final credentials = await client.credentials();
    await client.pause();
    reopened = await BridgeClient.open(
      computer: computer,
      databasePath: path,
      platform: 'iOS',
      credentials: credentials,
    );
    expect(
      (await reopened.offlineHistory(
        session: session,
        offset: 0,
      )).messages.any((r) => r.text == 'Native process 44\n\nok'),
      isTrue,
    );
    await reopened.authenticate();
    final scope = await reopened.verifyArchiveRead(
      session: session,
      account: recent.accountIdentity,
    );
    expect(scope, isNotNull);
    final start = DateTime.utc(2026, 11, 24).millisecondsSinceEpoch;
    await reopened.clearOfflineHistory(
      start: start,
      end: DateTime.utc(2026, 11, 25).millisecondsSinceEpoch,
    );
    expect(
      (await reopened.offlineHistory(session: session, offset: 0)).messages,
      isEmpty,
    );
    final calls = (await File(
      '${directory.path}/sync-calls.jsonl',
    ).readAsLines()).map((s) => jsonDecode(s)['mode']).toSet();
    expect(calls, containsAll(['recent', 'older', 'process', 'body', 'range']));
    expect(calls, isNot(contains('watch')));
  } finally {
    await client.pause();
    client.dispose();
    await reopened?.pause();
    reopened?.dispose();
    await fixture.delete();
  }
}

Future<void> _verifyReadPages(
  Directory directory,
  Computer computer,
  SessionRef session,
) async {
  final fixture = File('${directory.path}/read-pages-fixture.json');
  final accountFile = File('${directory.path}/account-state.txt');
  final waiting = File('${directory.path}/read-page-wait');
  final arrived = File('${directory.path}/read-page-arrived');
  await fixture.writeAsString('{}');
  final path = '${directory.path}/read-pages.sqlite';
  final client = await BridgeClient.open(
    computer: computer,
    databasePath: path,
    platform: 'iOS',
  );
  BridgeClient? reopened;
  Future<void> eventually(Future<bool> Function() check) async {
    Object? last;
    for (var n = 0; n < 200; n++) {
      try {
        if (await check()) return;
      } catch (e) {
        last = e;
      }
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    throw StateError('Read cache did not settle: $last');
  }

  try {
    await client.login(username: 'fixture', password: 'fixture-only');
    final recent = await client.snapshot(session: session);
    expect(recent.history.messages.first.id, 'read-50');
    await client.history(session: session, before: 'read-pages.read-10');
    await eventually(
      () async =>
          (await client.offlineHistory(
            session: session,
            offset: 0,
          )).messages.length ==
          40,
    );
    expect(
      (await client.offlineHistory(session: session, offset: 0)).hasMore,
      isFalse,
    );
    await client.history(session: session, before: recent.history.before!);
    await eventually(
      () async =>
          (await client.offlineHistory(
            session: session,
            offset: 40,
          )).messages.length ==
          40,
    );
    expect(
      (await client.offlineHistory(
        session: session,
        offset: 80,
      )).messages.first.id,
      'read-0',
    );
    final access = await client.verifyArchiveRead(
      session: session,
      account: recent.accountIdentity,
    );
    expect(access?.cacheEpoch, 'read-pages');
    expect(
      access!.storedAt,
      lessThan(DateTime.now().millisecondsSinceEpoch + 5000),
    );
    expect(
      (await client.archivedHistoryBefore(
        session: session,
        access: access,
        key: 'read-50',
        version: 'v1',
      ))!.messages.first.id,
      'read-10',
    );
    // Ordinary page refreshes must not revoke a valid same-epoch read permit.
    await client.snapshot(session: session);
    var offset = 0;
    while (true) {
      final part = jsonDecode(
        await client.sessionResource(
          session: session,
          resource: SessionResource.messageDetail,
          parameters: jsonEncode({
            'key': 'read-pages.read-89',
            'version': 'v1',
            'offset': offset,
          }),
        ),
      );
      if (part['next'] == null) break;
      offset = part['next'] as int;
    }
    await eventually(
      () async => !(await client.offlineHistory(
        session: session,
        offset: 0,
      )).messages.last.truncated,
    );
    expect(
      (await client.offlineHistory(
        session: session,
        offset: 0,
      )).messages.last.text,
      '完整😀内容 ' * 12000,
    );
    expect(
      await client.archivedHistoryBefore(
        session: session,
        access: access,
        key: 'read-50',
        version: 'v1',
      ),
      isNotNull,
    );
    reopened = await BridgeClient.open(
      computer: computer,
      databasePath: path,
      platform: 'iOS',
      credentials: await client.credentials(),
    );
    expect(
      (await reopened.offlineHistory(
        session: session,
        offset: 80,
      )).messages.length,
      10,
    );
    expect(
      (await reopened.offlineHistory(
        session: session,
        offset: 0,
      )).messages.last.truncated,
      isFalse,
    );
    await fixture.writeAsString('{"version":"v2"}');
    await client.snapshot(session: session);
    await eventually(
      () async => (await client.offlineHistory(
        session: session,
        offset: 0,
      )).messages.last.truncated,
    );
    expect(
      await client.archivedHistoryBefore(
        session: session,
        access: access,
        key: 'read-50',
        version: 'v1',
      ),
      isNull,
    );
    await accountFile.writeAsString('read-pages-account-two');
    final other = await client.snapshot(session: session);
    expect(other.accountIdentity, isNot(recent.accountIdentity));
    await eventually(
      () async =>
          !(await client.offlineHistory(session: session, offset: 0)).hasMore,
    );
    expect(
      await client.verifyArchiveRead(
        session: session,
        account: recent.accountIdentity,
      ),
      isNull,
    );
    await accountFile.writeAsString('account-one');
    await client.snapshot(session: session);
    await waiting.create();
    final pending = client.history(
      session: session,
      before: 'read-pages.read-50',
    );
    await eventually(() => arrived.exists());
    await client.clearOfflineHistory(start: 0, end: 8640000000000000);
    await waiting.delete();
    expect(
      (await pending).messages,
      isNotEmpty,
      reason: 'The online page is unchanged by local cleanup',
    );
    // A subsequent read queues behind the late page and provides a deterministic cache barrier.
    await client.snapshot(session: session);
    await eventually(
      () async => (await client.offlineHistory(
        session: session,
        offset: 0,
      )).messages.isEmpty,
    );
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(
      (await client.offlineHistory(session: session, offset: 0)).messages,
      isEmpty,
    );
  } finally {
    if (await waiting.exists()) await waiting.delete();
    await reopened?.pause();
    reopened?.dispose();
    await client.pause();
    client.dispose();
    await accountFile.writeAsString('account-one');
    await fixture.delete();
  }
}

Future<void> _verifyAutomaticHistory(
  Directory directory,
  Computer computer,
  SessionRef session,
) async {
  final fixture = await File('${directory.path}/automatic-cache-fixture')
      .create();
  final db = '${directory.path}/automatic-cache.sqlite';
  Future<BridgeClient> open([String? credentials]) => BridgeClient.open(
    computer: computer,
    databasePath: db,
    platform: 'iOS',
    credentials: credentials,
  );
  final original = await open();
  BridgeClient? restored;
  try {
    await original.login(username: 'fixture', password: 'fixture-only');
    final snapshot = await original.snapshot(session: session);
    final account = snapshot.accountIdentity;
    Future<CachedChatPreview> awaitCache(BridgeClient client) async {
      for (var attempt = 0; attempt < 100; attempt++) {
        final preview = await client.cachedChatPreview(
          session: session,
          account: account,
        );
        if (preview != null) return preview;
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      throw StateError('Ordinary reading did not persist a display window');
    }

    final saved = await awaitCache(original);
    expect(saved.history.messages.map((row) => row.id), [
      'cache-user',
      'cache-answer',
      'cache-keep',
      'cache-undated',
    ]);
    final reply = saved.history.messages[1];
    expect(reply.attachments, isEmpty);
    expect(jsonDecode(reply.metadata)['phase'], 'final_answer');
    expect(jsonDecode(reply.metadata)['forkable'], isNull);
    expect(saved.history.before, isNull);
    expect(
      await original.cachedChatPreview(session: session, account: 'a' * 64),
      isNull,
    );
    final credentials = await original.credentials();
    restored = await open(credentials);
    expect(
      await restored.cachedChatPreview(session: session, account: account),
      isNull,
    );
    expect((await restored.offlineChats()).single.session, session);
    expect((await restored.offlineChats()).single.complete, isFalse);
    final first = await restored.offlineHistory(session: session, offset: 0);
    expect(first.messages.first.text, 'Saved by ordinary reading');
    expect((await restored.authenticate()).authenticated, isTrue);
    expect((await awaitCache(restored)).history.messages.length, 4);

    final start = DateTime.utc(2026, 11, 24).millisecondsSinceEpoch;
    final end = DateTime.utc(2026, 11, 25).millisecondsSinceEpoch;
    final cleared = await restored.clearOfflineHistory(start: start, end: end);
    expect(cleared.turns, 1);
    expect(
      (await restored.snapshot(session: session)).history.messages.length,
      4,
    );
    final offline = await restored.offlineHistory(session: session, offset: 0);
    expect(offline.epoch, isNot(first.epoch));
    expect(offline.messages.map((row) => row.id), [
      'cache-keep',
      'cache-undated',
    ]);
    expect((await awaitCache(restored)).history.messages.map((row) => row.id), [
      'cache-keep',
      'cache-undated',
    ]);

    final database = await LocalDatabase.open(path: db);
    await database.saveComputer(computer: computer);
    final onlineAccount = (await database.archiveAccounts(
      includePartial: false,
    )).single;
    expect(onlineAccount.name, computer.name);
    final onlineReader = await database.openArchiveReader(
      account: onlineAccount,
      deviceAuthenticated: false,
    );
    expect((await onlineReader.chats()).single.session, session);
    await restored.logout();
    await expectLater(onlineReader.chats(), throwsA(anything));
    await onlineReader.close();
    onlineReader.dispose();
    expect(await restored.offlineChats(), isEmpty);
    expect(
      await restored.cachedChatPreview(session: session, account: account),
      isNull,
    );
    final loggedOut = (await database.archiveAccounts(includePartial: false))
        .single;
    expect(loggedOut.status, 'loggedOut');
    await expectLater(
      database.openArchiveReader(
        account: loggedOut,
        deviceAuthenticated: false,
      ),
      throwsA(anything),
    );
    final localReader = await database.openArchiveReader(
      account: loggedOut,
      deviceAuthenticated: true,
    );
    expect(
      (await localReader.history(
        session: session,
        offset: 0,
      )).messages.map((row) => row.id),
      ['cache-keep', 'cache-undated'],
    );
    await database.unlinkComputer(id: computer.id, eraseArchive: false);
    expect(await database.computers(), isEmpty);
    await expectLater(localReader.chats(), throwsA(anything));
    await localReader.close();
    localReader.dispose();
    database.dispose();
    final reopened = await LocalDatabase.open(path: db);
    final retained = (await reopened.archiveAccounts(includePartial: false))
        .single;
    expect(retained.status, 'unlinked');
    final retainedReader = await reopened.openArchiveReader(
      account: retained,
      deviceAuthenticated: true,
    );
    expect(
      (await retainedReader.history(
        session: session,
        offset: 0,
      )).messages.length,
      2,
    );
    await reopened.unlinkComputer(id: computer.id, eraseArchive: true);
    expect(await reopened.archiveAccounts(includePartial: true), isEmpty);
    await expectLater(retainedReader.chats(), throwsA(anything));
    await retainedReader.close();
    retainedReader.dispose();
    reopened.dispose();
  } finally {
    await restored?.pause();
    restored?.dispose();
    await original.pause();
    original.dispose();
    await fixture.delete();
  }
}

Future<void> _verifyApprovals(
  BridgeClient client,
  Directory directory,
  SessionRef session,
) async {
  final fixture = File('${directory.path}/approval-kind');
  final calls = File('${directory.path}/approval-calls.json');
  final database = await LocalDatabase.open(
    path: '${directory.path}/state.sqlite',
  );
  Future<BusinessReply> respond(
    SessionSnapshot snapshot,
    String id,
    String fingerprint,
    Map<String, Object?> response,
  ) => client.sessionCommand(
    session: session,
    account: snapshot.accountIdentity,
    token: snapshot.controlToken,
    id: id,
    command: SessionCommand.respond,
    parameters: jsonEncode({
      'requestId': jsonDecode(snapshot.approvals.single.wireId),
      'expectedRequestFingerprint': fingerprint,
      'response': response,
    }),
  );
  try {
    await fixture.writeAsString('plan');
    final plan = await client.snapshot(session: session);
    expect(plan.approvals.single.supported, isTrue);
    final planResponse = {'action': 'revise', 'text': 'Check the example only'};
    await expectLater(
      respond(plan, newId(), 'outdated', planResponse),
      throwsA(anything),
    );
    expect(await calls.exists(), isFalse);
    final submitted = await respond(
      plan,
      newId(),
      plan.approvals.single.fingerprint,
      planResponse,
    );
    expect(submitted.outcome.kind, OutcomeKind.accepted);

    await fixture.writeAsString('questions');
    final questions = await client.snapshot(session: session);
    final operation = newId();
    final skip = {'action': 'skip', 'questionId': 'scope'};
    final noConfirmation = await respond(
      questions,
      operation,
      questions.approvals.single.fingerprint,
      skip,
    );
    expect(noConfirmation.outcome.kind, OutcomeKind.unknown);
    expect(
      (await respond(
        questions,
        operation,
        questions.approvals.single.fingerprint,
        skip,
      )).outcome.kind,
      OutcomeKind.unknown,
    );
    expect(
      (await database.pending(
        session: session,
        account: questions.accountIdentity,
      )).any((item) => item.id == operation && item.action == 'respond'),
      isTrue,
    );
    expect(jsonDecode(await calls.readAsString()), [
      {'requestId': 17, 'response': planResponse},
      {'requestId': 18, 'response': skip},
    ]);
  } finally {
    database.dispose();
    await fixture.delete();
  }
}

Future<void> _verifyOfflineDelivery(
  BridgeClient client,
  Directory directory,
  SessionSnapshot scope,
) async {
  final session = scope.session, account = scope.accountIdentity;
  LocalDatabase? database;
  final path = '${directory.path}/state.sqlite';
  database = await LocalDatabase.open(path: path);
  try {
    Future<List<OfflineMessage>> rows() =>
        database!.offlineMessages(session: session, account: account);
    final callsFile = File('${directory.path}/delivery-calls.json');
    Future<List<dynamic>> calls() async => await callsFile.exists()
        ? jsonDecode(await callsFile.readAsString()) as List
        : [];
    Future<void> enqueue(String text, int revision) async {
      final draft = Draft(
        text: text,
        attachments: const [],
        revision: revision,
        options: '{"quotes":[{"text":"quoted line"}],"workMode":"plan"}',
      );
      await database!.saveDraft(
        session: session,
        account: account,
        draft: draft,
      );
      expect(
        await database!.enqueueOffline(
          session: session,
          account: account,
          draft: draft,
          locale: 'en-US',
        ),
        revision + 1,
      );
      final cleared = await database!.draft(session: session, account: account);
      expect(cleared.revision, revision + 1);
      expect(cleared.text, isEmpty);
      expect(cleared.options, '{}');
    }

    expect(
      await client.verifyOfflineDelivery(session: session, account: 'previous'),
      isFalse,
    );
    expect(
      await client.verifyOfflineDelivery(session: session, account: account),
      isTrue,
    );
    await enqueue('first offline message', 1);
    await enqueue('second offline message', 3);
    final identifiers = (await rows()).map((row) => row.id).toList();
    expect(identifiers, hasLength(2));
    expect(
      await calls(),
      isEmpty,
      reason: 'Saving to the outbox is local only',
    );
    database.dispose();
    database = null;
    database = await LocalDatabase.open(path: path);
    expect((await rows()).map((row) => row.id), identifiers);

    final owner = File('${directory.path}/account-state.txt');
    await owner.writeAsString('account-two');
    final changed = await client.snapshot(session: session);
    expect(changed.accountIdentity, isNot(account));
    expect(
      await database.offlineMessages(
        session: session,
        account: changed.accountIdentity,
      ),
      isEmpty,
    );
    expect(await client.flushOfflineDelivery(), isTrue);
    expect(await calls(), isEmpty);
    await owner.writeAsString('account-one');
    final busy = await File('${directory.path}/offline-busy').create();
    expect(await client.flushOfflineDelivery(), isTrue);
    expect(await calls(), isEmpty);
    await busy.delete();

    final wait = await File('${directory.path}/delivery-wait').create();
    expect(await client.flushOfflineDelivery(), isTrue);
    expect((await rows()).first.state, 'pending');
    await wait.delete();
    final lost = await File('${directory.path}/delivery-drop').create();
    final hidden = await File('${directory.path}/delivery-hide-receipt')
        .create();
    expect(await client.flushOfflineDelivery(), isTrue);
    expect((await rows()).first.state, 'checking');
    await expectLater(
      database.changeOffline(
        session: session,
        account: account,
        id: identifiers.first,
        text: 'No replay',
      ),
      throwsA(anything),
    );
    expect(await client.flushOfflineDelivery(), isTrue);
    expect((await calls()).map((row) => row['id']), [
      identifiers.first,
      identifiers.first,
    ]);
    expect(
      (await rows()).last.state,
      'pending',
      reason: 'Do not overtake an unresolved head',
    );
    await lost.delete();
    await hidden.delete();
    final rejected = await File('${directory.path}/delivery-reject').create();
    expect(await client.flushOfflineDelivery(), isFalse);
    final failed = (await rows()).single;
    expect(failed.id, identifiers.last);
    expect(failed.state, 'failed');
    expect(failed.error, 'Attachment no longer exists');
    await rejected.delete();
    await database.changeOffline(
      session: session,
      account: account,
      id: failed.id,
      text: 'Edited offline message',
    );
    final retry = (await rows()).single;
    expect(retry.id, isNot(failed.id));
    expect(retry.state, 'pending');
    expect(await client.flushOfflineDelivery(), isFalse);
    expect(await rows(), isEmpty);
    final deliveries = await calls();
    expect(deliveries.map((row) => row['id']), [
      ...identifiers.take(1),
      ...identifiers,
      retry.id,
    ]);
    expect(deliveries.first['body'], {
      'id': identifiers.first,
      'sessionId': session.id,
      'text': '> quoted line\n\nfirst offline message',
      'attachments': [],
      'references': [],
      'skills': [],
      'mode': 'send',
      'workMode': 'plan',
      'uiLocale': 'en-US',
    });
    expect(deliveries.last['body']['text'], 'Edited offline message');
    await enqueue('withdraw without sending', 5);
    await database.changeOffline(
      session: session,
      account: account,
      id: (await rows()).single.id,
    );
    expect(await rows(), isEmpty);
    expect(await client.flushOfflineDelivery(), isFalse);
    expect(await calls(), hasLength(4));
  } finally {
    database?.dispose();
  }
}

Future<void> _verifyOfflineHistory(
  BridgeClient client,
  Directory directory,
  Computer computer,
  SessionRef session,
) async {
  final raw = jsonDecode((await client.historyCatalog(cursor: ''))!) as Map;
  final selection = raw['sessions'].single['id'] as String;
  final requests = File('${directory.path}/history-content-count');
  Future<int> count() async =>
      await requests.exists() ? int.parse(await requests.readAsString()) : 0;

  Future<HistoryTransferProgress> advanceTo(
    BridgeClient client,
    String goal,
  ) async {
    HistoryTransferProgress? progress;
    for (var step = 0; step < 50; step++) {
      progress = await client.advanceHistory();
      if (progress?.state == goal) return progress!;
      if (progress?.state == 'prepare-error' || progress?.state == 'paused') {
        break;
      }
      if (progress?.state == 'preparing') {
        await Future<void>.delayed(const Duration(milliseconds: 30));
      }
    }
    fail('Expected $goal, found ${progress?.state}: ${progress?.error}');
  }

  final syncedAccount = (await client.snapshot(session: session))
      .accountIdentity;
  Future<HistoryTransferProgress> prepare(
    BridgeClient client,
    String account,
  ) => client.prepareHistory(
    ids: [selection],
    priority: session.id,
    readTarget: ArchiveReadTarget(session: session, account: account),
  );
  expect((await prepare(client, syncedAccount)).state, 'preparing');
  final ready = await advanceTo(client, 'ready');
  expect(ready.selection, [selection]);
  expect(ready.expectedBytes, greaterThan(512 * 1024));
  expect(await count(), 0);
  await client.controlHistory(control: HistoryTransferControl.adjust);
  expect((await client.historyProgress())!.state, 'selecting');
  expect((await client.historyProgress())!.selection, [selection]);
  await expectLater(
    client.controlHistory(control: HistoryTransferControl.start),
    throwsA(anything),
  );
  expect((await client.advanceHistory())!.state, 'selecting');
  expect(await count(), 0);
  expect((await prepare(client, syncedAccount)).state, 'preparing');
  await advanceTo(client, 'ready');
  Future<void> expectNoPublishedTransfer() async {
    expect(
      (await client.offlineChats()).every((chat) => !chat.complete),
      isTrue,
    );
    expect(
      (await client.offlineHistory(
        session: session,
        offset: 0,
      )).messages.map((message) => message.id),
      everyElement('row'),
    );
  }

  await expectNoPublishedTransfer();
  await client.controlHistory(control: HistoryTransferControl.start);
  final space = await client.advanceHistory(freeBytes: 0);
  expect(space?.state, 'paused');
  expect(space?.pauseReason, 'space');
  expect(space?.error, contains('Not enough space'));
  expect(await count(), 0);
  await client.controlHistory(control: HistoryTransferControl.resume);
  final corruption = await File('${directory.path}/bad-history-chunk').create();
  final bad = await advanceTo(client, 'paused');
  expect(bad.pauseReason, 'error');
  expect(bad.error, contains('Invalid history transfer response'));
  await expectNoPublishedTransfer();
  await corruption.delete();
  await client.controlHistory(control: HistoryTransferControl.resume);
  expect((await client.advanceHistory())!.state, 'running');
  expect((await client.advanceHistory())!.processedBytes, greaterThan(0));
  await client.controlHistory(control: HistoryTransferControl.pause);
  final restored = await BridgeClient.open(
    computer: computer,
    databasePath: '${directory.path}/state.sqlite',
    platform: 'iOS',
    credentials: await client.credentials(),
  );
  try {
    expect((await restored.historyProgress())!.state, 'paused');
    expect((await restored.historyProgress())!.selection, [selection]);
    expect(
      (await restored.offlineChats()).single.title,
      'Saved synthetic history',
    );
    expect(
      (await restored.offlineHistory(
        session: session,
        offset: 0,
      )).messages.last.text,
      List.filled(800, '完整 🧪 记录\n').join(),
    );
    expect((await restored.authenticate()).authenticated, isTrue);
    await restored.controlHistory(control: HistoryTransferControl.resume);
    expect(
      (await advanceTo(restored, 'completed')).processedBytes,
      ready.expectedBytes,
    );
    final rows = (await restored.offlineHistory(
      session: session,
      offset: 0,
    )).messages;
    expect(rows.map((row) => row.id), [
      'archive-first',
      'archive-answer',
      'recent-archive-message',
    ]);
    expect((await restored.offlineChats()).single.complete, isTrue);
    final boundaryFlag = await File('${directory.path}/archive-live-boundary')
        .create();
    final online = await restored.snapshot(session: session);
    final account = online.accountIdentity;
    expect(online.history.before, 'native-fixture.recent-archive-message');
    final boundary = online.history.messages.single;
    var access = (await restored.verifyArchiveRead(
      session: session,
      account: account,
    ))!;
    Future<HistoryPage?> archivedBefore(String version) =>
        restored.archivedHistoryBefore(
          session: session,
          access: access,
          key: boundary.id,
          version: version,
        );
    expect(await archivedBefore('wrong-row-version'), isNull);
    final hotPage = (await archivedBefore(
      jsonDecode(boundary.metadata)['version'] as String,
    ))!;
    expect(hotPage.epoch, access.scope);
    expect(hotPage.messages.map((row) => row.id), [
      'archive-first',
      'archive-answer',
    ]);
    expect(hotPage.hasMore, isFalse);
    final denied = await File('${directory.path}/deny-history').create();
    await expectLater(
      restored.verifyArchiveRead(session: session, account: account),
      throwsA(anything),
    );
    await denied.delete();
    final codingAccount = File('${directory.path}/account-state.txt');
    final priorAccount = await codingAccount.readAsString();
    await codingAccount.writeAsString('different-history-account');
    final secondAccount = (await restored.snapshot(session: session))
        .accountIdentity;
    expect(
      await restored.verifyArchiveRead(session: session, account: account),
      isNull,
    );
    final readAccessForOtherAccount = await restored.verifyArchiveRead(
      session: session,
      account: secondAccount,
    );
    if (readAccessForOtherAccount != null) {
      expect(readAccessForOtherAccount.cacheEpoch, isNotEmpty);
      final otherHistory = await restored.archivedHistoryBefore(
        session: session,
        access: readAccessForOtherAccount,
        key: boundary.id,
        version: jsonDecode(boundary.metadata)['version'] as String,
      );
      expect(
        otherHistory?.messages,
        isEmpty,
        reason: 'The new account may retain its own read page, never the old account download',
      );
    }
    await codingAccount.writeAsString(priorAccount);
    await boundaryFlag.delete();
    final version =
        (jsonDecode(rows[1].metadata)['attachments'] as List)
                .single['offlineVersion']
            as String;
    final attachment = await restored.offlineAttachment(
      session: session,
      version: version,
      offset: 0,
      access: access,
      recordKey: 'archive-answer',
    );
    expect(attachment.total, 5120000);
    expect(attachment.data, hasLength(524288));
    expect(attachment.data.take(4), [0, 1, 2, 3]);
    final priorCount = await count();
    final omit = await File('${directory.path}/omit-earlier-archive-turn')
        .create();
    await codingAccount.writeAsString('different-history-account');
    await prepare(restored, secondAccount);
    await advanceTo(restored, 'ready');
    await restored.controlHistory(control: HistoryTransferControl.start);
    await advanceTo(restored, 'completed');
    expect(await archivedBefore('third-v1'), isNull);
    final secondAccess = (await restored.verifyArchiveRead(
      session: session,
      account: secondAccount,
    ))!;
    final secondPage = (await restored.archivedHistoryBefore(
      session: session,
      access: secondAccess,
      key: 'recent-archive-message',
      version: 'third-v1',
    ))!;
    expect(secondPage.messages, isEmpty);
    await expectLater(
      restored.offlineAttachment(
        session: session,
        version: version,
        offset: 0,
        access: secondAccess,
        recordKey: 'archive-answer',
      ),
      throwsA(anything),
    );
    await omit.delete();
    await codingAccount.writeAsString(priorAccount);

    await prepare(restored, account);
    await advanceTo(restored, 'ready');
    await restored.controlHistory(control: HistoryTransferControl.start);
    await advanceTo(restored, 'completed');
    expect(
      await count(),
      priorCount,
      reason: 'Verified records and attachments are reused',
    );
    access = (await restored.verifyArchiveRead(
      session: session,
      account: account,
    ))!;
    expect((await archivedBefore('third-v1'))?.messages, hasLength(2));

    await prepare(restored, account);
    await advanceTo(restored, 'ready');
    final cleanup = await restored.clearOfflineHistory(
      start: 1764036000000,
      end: 1764036000001,
    );
    expect(cleanup.turns, 1);
    expect(cleanup.freedBytes, greaterThanOrEqualTo(524288));
    expect(await archivedBefore('third-v1'), isNull);
    await expectLater(
      restored.offlineAttachment(
        session: session,
        version: version,
        offset: 0,
        access: access,
        recordKey: 'archive-answer',
      ),
      throwsA(anything),
    );
    await restored.controlHistory(control: HistoryTransferControl.start);
    expect((await advanceTo(restored, 'completed')).clearedItems, 2);
    expect(
      await count(),
      priorCount,
      reason: 'A late manifest cannot repopulate cleared dates',
    );
    expect(
      (await restored.offlineHistory(
        session: session,
        offset: 0,
      )).messages.single.text,
      'Keep this turn',
    );
    await expectLater(
      restored.offlineAttachment(session: session, version: version, offset: 0),
      throwsA(anything),
    );
  } finally {
    await restored.pause();
    restored.dispose();
  }
}

Future<void> _verifyInspections(
  Directory directory,
  Computer computer,
  SessionRef session,
) async {
  final path = '${directory.path}/inspection-cache.sqlite';
  Future<BridgeClient> open([String? credentials]) => BridgeClient.open(
    computer: computer,
    databasePath: path,
    platform: 'iOS',
    credentials: credentials,
  );
  final client = await open();
  BridgeClient? restored;
  try {
    await client.login(username: 'fixture', password: 'fixture-only');
    final snapshot = await client.snapshot(session: session);
    await client.sessionResource(
      session: session,
      resource: SessionResource.catalog,
      parameters: '{"kind":"models"}',
    );
    await client.sessionResource(
      session: session,
      resource: SessionResource.accountQuota,
      parameters: '{}',
    );
    Map<String, dynamic> saved = {};
    for (var attempt = 0; attempt < 100; attempt++) {
      saved = jsonDecode(
        await client.offlineInspections(
          session: session,
          account: snapshot.accountIdentity,
        ),
      );
      if (saved['models'] != null && saved['quota'] != null) break;
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(saved['models']['rows'].single['name'], 'Saved fixture model');
    expect(
      saved['quota']['value']['groups']
          .single['windows']
          .single['remainingPercent'],
      0,
    );
    expect(
      jsonDecode(
        await client.offlineInspections(session: session, account: 'f' * 64),
      ),
      isEmpty,
    );
    restored = await open(await client.credentials());
    expect(
      jsonDecode(
        await restored.offlineInspections(
          session: session,
          account: snapshot.accountIdentity,
        ),
      ),
      saved,
    );
    final database = await LocalDatabase.open(path: path);
    await database.saveComputer(computer: computer);
    final account = (await database.archiveAccounts(includePartial: true))
        .single;
    final reader = await database.openArchiveReader(
      account: account,
      deviceAuthenticated: false,
    );
    expect(jsonDecode(await reader.inspections(session: session)), saved);
    await restored.clearOfflineHistory(start: 0, end: 8640000000000000);
    expect(jsonDecode(await reader.inspections(session: session)), isEmpty);
    final waiting = File('${directory.path}/inspection-wait');
    final arrived = File('${directory.path}/inspection-arrived');
    Future<void> prepareWait() async {
      if (await arrived.exists()) await arrived.delete();
      await waiting.writeAsString('wait');
    }

    Future<String> delayed() => restored!.sessionResource(
      session: session,
      resource: SessionResource.catalog,
      parameters: '{"kind":"models"}',
    );

    Future<void> awaitArrival() async {
      for (var n = 0; n < 200 && !await arrived.exists(); n++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(await arrived.exists(), isTrue);
    }

    await prepareWait();
    final late = delayed();
    await awaitArrival();
    await restored.clearOfflineHistory(start: 0, end: 8640000000000000);
    await waiting.delete();
    expect(jsonDecode(await late)['models'], isNotEmpty);
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(jsonDecode(await reader.inspections(session: session)), isEmpty);
    await prepareWait();
    final changed = delayed();
    final rejected = expectLater(changed, throwsA(anything));
    await awaitArrival();
    final codingAccount = File('${directory.path}/account-state.txt');
    final originalAccount = await codingAccount.readAsString();
    try {
      await codingAccount.writeAsString('inspection-account-two');
      await waiting.delete();
      await rejected;
      expect(jsonDecode(await reader.inspections(session: session)), isEmpty);
    } finally {
      await codingAccount.writeAsString(originalAccount);
      if (await waiting.exists()) await waiting.delete();
      if (await arrived.exists()) await arrived.delete();
    }
    await restored.logout();
    await expectLater(reader.inspections(session: session), throwsA(anything));
    await reader.close();
    reader.dispose();
    database.dispose();
  } finally {
    await restored?.pause();
    restored?.dispose();
    await client.pause();
    client.dispose();
  }
}

Future<void> _verifyMessageManagement(
  BridgeClient client,
  Directory directory,
  SessionRef session,
) async {
  final authority = await client.snapshot(session: session);
  final database = await LocalDatabase.open(
    path: '${directory.path}/state.sqlite',
  );
  Future<Map<String, dynamic>> read([List<String> ids = const []]) async =>
      jsonDecode(
        await client.sessionResource(
          session: session,
          resource: SessionResource.messageManagement,
          parameters: jsonEncode({'id': ids}),
        ),
      ) as Map<String, dynamic>;
  Future<BusinessReply> write(
    Map<String, dynamic> fields, {
    String? operation,
  }) => client.sessionCommand(
    session: session,
    account: authority.accountIdentity,
    token: authority.controlToken,
    id: operation ?? newId(),
    command: SessionCommand.messageManagement,
    parameters: jsonEncode(fields),
  );
  try {
    final initial = await read();
    final rows = initial['queue'] as List;
    expect(rows, hasLength(2));
    final first = rows.first['id'] as String,
        second = rows.last['id'] as String;
    final native = (initial['nativeQueue'] as List).single['id'];
    final account = initial['draftAccountIdentity'];
    final attempt = newId();
    final edit = await write({
      'action': 'edit',
      'id': first,
      'text': 'Updated native contract',
      'editId': attempt,
      'version': initial['version'],
      'expectedAccount': account,
    });
    expect(edit.outcome.kind, OutcomeKind.accepted);
    final edited = jsonDecode(edit.data) as Map<String, dynamic>;
    expect(edited['queue'].first['editId'], attempt);
    final proof = await read([first]);
    expect(proof['receipts'].single['edit'], {
      'id': attempt,
      'text': 'Updated native contract',
      'status': 'applied',
    });
    final ledger = jsonDecode(
      await File('${directory.path}/queue-submissions.json').readAsString(),
    );
    expect(ledger['${session.id}:$first']['attachments'], [
      {'uploadId': session.id},
    ]);
    expect(
      ledger['${session.id}:$first']['skills'].single['name'],
      'fixture-skill',
    );
    expect(ledger['${session.id}:$first']['workMode'], 'plan');
    final stale = await write({
      'action': 'edit',
      'id': first,
      'text': 'Must not apply',
      'editId': newId(),
      'version': initial['version'],
      'expectedAccount': account,
    });
    expect(stale.outcome.kind, OutcomeKind.notSubmitted);
    expect((await read())['queue'].first['text'], 'Updated native contract');
    final sorted = await write({
      'action': 'reorder',
      'ids': [second, first],
      'version': edited['version'],
      'expectedAccount': account,
    });
    expect(sorted.outcome.kind, OutcomeKind.accepted);
    final afterSort = jsonDecode(sorted.data);
    expect((afterSort['queue'] as List).map((row) => row['id']), [
      second,
      first,
    ]);
    final readonly = await write({
      'action': 'withdraw',
      'id': native,
      'version': afterSort['version'],
      'expectedAccount': account,
    });
    expect(readonly.outcome.kind, OutcomeKind.notSubmitted);
    final withdrawn = await write({
      'action': 'withdraw',
      'id': second,
      'version': afterSort['version'],
      'expectedAccount': account,
    });
    expect(withdrawn.outcome.kind, OutcomeKind.accepted);
    final beforeUnknown = await read();
    final drop = File('${directory.path}/queue-drop-reply');
    await drop.create();
    final lostId = newId(), editId = newId();
    final lost = await write({
      'action': 'edit',
      'id': first,
      'text': 'Applied before lost reply',
      'editId': editId,
      'version': beforeUnknown['version'],
      'expectedAccount': account,
    }, operation: lostId);
    expect(lost.outcome.kind, OutcomeKind.unknown);
    expect(
      (await database.pending(
        session: session,
        account: authority.accountIdentity,
      )).any((row) => row.id == lostId),
      isTrue,
    );
    await drop.delete();
    final receipt = await read([first]);
    expect(receipt['receipts'].single['edit']['id'], editId);
    expect(
      (await database.pending(
        session: session,
        account: authority.accountIdentity,
      )).any((row) => row.id == lostId),
      isFalse,
    );
    final next = await write({
      'action': 'edit',
      'id': first,
      'text': 'Next explicit edit',
      'editId': newId(),
      'version': receipt['version'],
      'expectedAccount': account,
    });
    expect(next.outcome.kind, OutcomeKind.accepted);
    final sendDrop = File('${directory.path}/queue-send-drop');
    await sendDrop.create();
    final sentId = newId();
    final sent = await client.send(
      session: session,
      token: authority.controlToken,
      id: sentId,
      text: 'Original pending send',
      attachments: [],
      steer: false,
    );
    expect(sent.kind, OutcomeKind.unknown);
    await sendDrop.delete();
    final pendingSend = (await database.pending(
      session: session,
      account: authority.accountIdentity,
    )).singleWhere((row) => row.id == sentId);
    expect(jsonDecode(pendingSend.display)['text'], 'Original pending send');
    final confirmedSend = await read([sentId]);
    expect(confirmedSend['receipts'].single['status'], 'queued');
    expect(
      (await database.pending(
        session: session,
        account: authority.accountIdentity,
      )).any((row) => row.id == sentId),
      isFalse,
    );
    final calls = jsonDecode(
      await File('${directory.path}/queue-calls.json').readAsString(),
    ) as List;
    expect(calls.where((row) => row['editId'] == editId), hasLength(1));
    await expectLater(
      read(List.generate(17, (_) => newId())),
      throwsA(anything),
    );
    expect(
      (await read(List.generate(16, (_) => newId())))['receipts'],
      hasLength(16),
    );
  } finally {
    database.dispose();
  }
}
