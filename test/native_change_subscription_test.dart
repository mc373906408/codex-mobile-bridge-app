import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bridge_mobile/src/rust/api/client.dart';
import 'package:bridge_mobile/src/rust/api/cloud.dart';
import 'package:bridge_mobile/data/bridge_types.dart';
import 'package:bridge_mobile/src/rust/frb_generated.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const library = String.fromEnvironment('BRIDGE_NATIVE_LIB');
  if (library.isEmpty) {
    test(
      'native change subscriptions',
      () {},
      skip: 'Requires built Rust library',
    );
    return;
  }
  setUpAll(() => RustLib.init(externalLibrary: ExternalLibrary.open(library)));
  tearDownAll(RustLib.dispose);

  test(
    'native stream stays idle, handles changes and cancels without writes',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final directory = await Directory.systemTemp.createTemp('bridge-events-');
      HttpResponse? eventResponse;
      final release = Completer<void>();
      final paths = <String>[];
      final handler = server.listen((request) async {
        paths.add('${request.method} ${request.uri.path}');
        if (request.uri.path == '/api/auth') {
          request.response.headers.contentType = ContentType.json;
          request.response.write(
            jsonEncode({
              'authenticated': true,
              'csrf': 'fixture',
              'draftIdentity': 'fixture-account',
            }),
          );
          await request.response.close();
        } else if (request.uri.path == '/api/cloud/events') {
          eventResponse = request.response;
          request.response.bufferOutput = false;
          request.response.headers.contentType = ContentType(
            'text',
            'event-stream',
          );
          request.response.write('data: {"changed":[0],"unavailable":[]}\n\n');
          await request.response.flush();
          await release.future;
          await request.response.close();
        } else {
          request.response.statusCode = 404;
          await request.response.close();
        }
      });
      final client = await BridgeClient.open(
        computer: Computer(
          id: 'fixture',
          name: 'Fixture',
          baseUrl: 'http://127.0.0.1:${server.port}',
        ),
        databasePath: '${directory.path}/events.sqlite',
        platform: 'iOS',
        credentials: null,
      );
      final events = <String>[];
      final subscription = client
          .watchUpdates(
            spec: jsonEncode({'kind': 'notifications'}),
            subscriptionId: 'events',
          )
          .listen(events.add);
      try {
        for (var i = 0; i < 100 && events.isEmpty; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        expect(events, ['changed']);
        eventResponse!.write(': heartbeat\n\n');
        await eventResponse!.flush();
        await Future<void>.delayed(const Duration(milliseconds: 100));
        expect(events, ['changed']);
        eventResponse!.write('data: {"changed":[0],"unavailable":[]}\n\n');
        await eventResponse!.flush();
        for (var i = 0; i < 100 && events.length < 2; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        expect(events.length, 2);
        await client
            .cancelWatch(subscriptionId: 'events')
            .timeout(const Duration(seconds: 1));
        await subscription.cancel();
        expect(paths.where((p) => p.endsWith('/api/cloud/events')).length, 1);
        expect(paths, ['GET /api/auth', 'POST /api/cloud/events']);
      } finally {
        await client.pause();
        await subscription.cancel();
        client.dispose();
        release.complete();
        await handler.cancel();
        await server.close(force: true);
        await directory.delete(recursive: true);
      }
    },
  );

  test('directory websocket handshake and native cancellation use account identity', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final origin = 'http://127.0.0.1:${server.port}';
    const account = '11111111-1111-4111-8111-111111111111';
    WebSocket? socket;
    final disconnected = Completer<void>();
    final handler = server.listen((request) async {
      expect(request.uri.path, '/v1/ws/directory');
      expect(request.headers.value('Authorization'), 'Bearer ${'d' * 43}');
      socket = await WebSocketTransformer.upgrade(
        request,
        protocolSelector: (values) => values.contains('bridge-directory-v1')
            ? 'bridge-directory-v1'
            : null,
      );
      socket!.listen((_) {}, onDone: disconnected.complete);
      socket!.add('{"kind":"changed"}');
    });
    final client = await CloudDiscoveryClient.open(
      credentials: jsonEncode({
        'origin': origin,
        'account_id': account,
        'login': 'fixture',
        'access_token': 'a' * 43,
        'refresh_token': 'r' * 43,
        'access_deadline': 4102444800,
        'installation_id': '22222222-2222-4222-8222-222222222222',
        'control_private': base64Encode(List.filled(32, 7)),
        'device_token': 'd' * 43,
      }),
      origin: origin,
      accountId: account,
    );
    final iterator = StreamIterator(client.watchChanges());
    try {
      expect(
        await iterator.moveNext().timeout(const Duration(seconds: 2)),
        isTrue,
      );
      expect(iterator.current, 'changed');
      await client.cancel();
      expect(
        await iterator.moveNext().timeout(const Duration(seconds: 1)),
        isFalse,
      );
      await disconnected.future.timeout(const Duration(seconds: 1));
    } finally {
      await client.cancel();
      await iterator.cancel();
      client.dispose();
      await socket?.close();
      await handler.cancel();
      await server.close(force: true);
    }
  });
}
