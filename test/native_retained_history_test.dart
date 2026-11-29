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
    'real FFI distinguishes expired, revoked and unknown HTTP authentication',
    () async {
      await RustLib.init(externalLibrary: ExternalLibrary.open(library));
      final directory = await Directory.systemTemp.createTemp(
        'retained-history-',
      );
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      const sid = '11111111-1111-4111-8111-111111111111';
      String? rejected;
      var code = 401;
      final requests = <String>[];
      final handler = server.listen((request) async {
        requests.add(request.uri.path);
        await request.drain<void>();
        Object body;
        if (request.uri.path == '/api/auth') {
          if (rejected == null) {
            body = {
              'authenticated': true,
              'csrf': 'fixture-only',
              'draftIdentity': 'a' * 64,
              'sessionSync': {
                'version': 1,
                'gatewayId': 'b' * 32,
                'identity': 'c' * 64,
              },
              'computer': {'name': 'Saved computer'},
            };
          } else {
            request.response.statusCode = code;
            body = {
              'authenticated': false,
              if (rejected != 'missing') 'authStatus': rejected,
            };
          }
        } else if (request.uri.path.endsWith('/sync')) {
          request.response.statusCode = 404;
          body = {'error': 'Legacy fixture has no sync endpoint'};
        } else if (request.uri.path.endsWith('/timeline')) {
          body = {
            'epoch': 'fixture-epoch',
            'sequence': 1,
            'hasMore': false,
            'rows': [
              {
                'key': 'saved-row',
                'version': 'v1',
                'role': 'user',
                'text': 'Retained private record',
                'turnId': 'turn-one',
                'timestamp': 1795478400,
              },
            ],
            'meta': {
              'id': sid,
              'host': 'local',
              'title': 'Retained chat',
              'draftAccountIdentity': 'd' * 64,
              'connected': true,
              'status': 'idle',
              'access': {'canSend': true},
            },
          };
        } else {
          body = {};
        }
        request.response.headers.contentType = ContentType.json;
        request.response.write(jsonEncode(body));
        await request.response.close();
      });
      final computer = Computer(
        id: newId(),
        name: 'Saved computer',
        baseUrl: 'http://127.0.0.1:${server.port}',
      );
      final path = '${directory.path}/state.sqlite';
      final database = await LocalDatabase.open(path: path);
      final client = await BridgeClient.open(
        computer: computer,
        databasePath: path,
        platform: 'iOS',
      );
      final session = SessionRef(
        computerId: computer.id,
        provider: Provider.codex,
        id: sid,
        environment: 'local',
      );
      try {
        await client.authenticate();
        await client.snapshot(session: session);
        for (
          var attempt = 0;
          attempt < 100 &&
              (await database.archiveAccounts(includePartial: false)).isEmpty;
          attempt++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        expect(
          (await database.archiveAccounts(includePartial: false)).single.status,
          'valid',
        );
        for (final rejection in ['expired', 'revoked', 'missing']) {
          final account = (await database.archiveAccounts(
            includePartial: false,
          )).single;
          final oldReader = await database.openArchiveReader(
            account: account,
            deviceAuthenticated: false,
          );
          expect(
            (await database.retainedQuestionTimes(account: account))
                .map((value) => value.toInt()),
            [1795478400000],
          );
          rejected = rejection;
          code = rejection == 'revoked' ? 200 : 401;
          if (code == 200) {
            expect((await client.authenticate()).authenticated, isFalse);
          } else {
            await expectLater(client.authenticate(), throwsA(anything));
          }
          await expectLater(oldReader.chats(), throwsA(anything));
          await expectLater(
            database.retainedQuestionTimes(account: account),
            throwsA(anything),
          );
          oldReader.dispose();
          final retained = (await database.archiveAccounts(
            includePartial: false,
          )).single;
          expect(
            retained.status,
            rejection == 'missing' ? 'unknownRejected' : rejection,
          );
          await expectLater(
            database.openArchiveReader(
              account: retained,
              deviceAuthenticated: false,
            ),
            throwsA(anything),
          );
          if (rejection == 'expired') {
            final before = requests.length;
            final reader = await database.openArchiveReader(
              account: retained,
              deviceAuthenticated: true,
            );
            expect(
              (await reader.history(
                session: session,
                offset: 0,
              )).messages.single.text,
              'Retained private record',
            );
            expect(
              requests.length,
              before,
              reason: 'Local authorization never authenticates a gateway',
            );
            await reader.close();
            await expectLater(reader.chats(), throwsA(anything));
            reader.dispose();
          } else {
            await database.suspendArchive(
              computer: computer.id,
              status: 'loggedOut',
            );
            expect(
              (await database.archiveAccounts(includePartial: false))
                  .single
                  .status,
              retained.status,
            );
            await expectLater(
              database.openArchiveReader(
                account: retained,
                deviceAuthenticated: true,
              ),
              throwsA(anything),
            );
          }
          rejected = null;
          expect((await client.authenticate()).authenticated, isTrue);
          await expectLater(
            database.openArchiveReader(
              account: retained,
              deviceAuthenticated: true,
            ),
            throwsA(anything),
          );
        }
        final account = (await database.archiveAccounts(includePartial: false))
            .single;
        final requestsBeforeCleanup = requests.length;
        final cleaned = await database.clearRetainedDates(
          account: account,
          ranges: [
            const ArchiveDateRange(start: 1795478400000, end: 1795564800000),
          ],
        );
        expect(cleaned.turns, 1);
        expect(requests.length, requestsBeforeCleanup);
        await expectLater(
          database.retainedQuestionTimes(account: account),
          throwsA(anything),
        );
      } finally {
        await client.pause();
        client.dispose();
        database.dispose();
        await handler.cancel();
        await server.close(force: true);
        RustLib.dispose();
        await directory.delete(recursive: true);
      }
    },
    skip: library.isEmpty
        ? 'Run scripts/test_native.py with the real Rust library'
        : false,
  );
}
