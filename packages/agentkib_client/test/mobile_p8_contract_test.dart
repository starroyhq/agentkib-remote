import 'dart:convert';
import 'dart:io';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:test/test.dart';

import 'support.dart';

void main() {
  final source = jsonObject(
    jsonDecode(File('fixtures/mobile_p8.json').readAsStringSync()),
  );
  final binding = jsonObject(source['binding']);
  final resolve = jsonObject(source['resolve']);
  final sessionId = jsonObject(binding['request'])['sessionId'] as String;

  test(
    'account binding posts only the login session ID with host CSRF',
    () async {
      var pending = true;
      final h = Harness(
        handler: (request) async {
          expect(endpoint(request), 'account-binding');
          expect(request.method, 'POST');
          expect(requestBody(request), binding['request']);
          expect(request.headers['x-csrf-token'], 'synthetic-csrf');
          expect(request.headers['authorization'], isNull);
          return response(binding[pending ? 'pending' : 'confirmed']);
        },
      );
      addTearDown(h.client.close);
      await h.ready();
      final first = await h.client.bindAccountSession(sessionId);
      expect(first.bound, isFalse);
      expect(first.reason, 'computer_signed_out');
      pending = false;
      expect((await h.client.bindAccountSession(sessionId)).bound, isTrue);
      expect(await h.client.pendingControls(), isEmpty);
    },
  );

  test(
    'optional old-host binding route and revoked pairing preserve error semantics',
    () async {
      for (final status in [404, 401]) {
        final h = Harness(
          handler: (_) async => response({
            'error': status == 404 ? 'not_found' : 'access_ended',
          }, status: status),
        );
        addTearDown(h.client.close);
        await h.ready();
        await expectLater(
          h.client.bindAccountSession(sessionId),
          throwsA(apiError(status == 404 ? 'not_found' : 'access_ended')),
        );
        expect(
          h.requests.where((request) => endpoint(request) == 'account-binding'),
          hasLength(1),
        );
        if (status == 401) expect(h.client.accessState?.status, 'ended');
      }
    },
  );

  test(
    'file reference lookup keeps unicode and location suffix in GET query',
    () async {
      var missing = false;
      final h = Harness(
        handler: (request) async {
          expect(endpoint(request), 'artifacts/resolve');
          expect(request.method, 'GET');
          expect(request.url.queryParameters, resolve['query']);
          expect(request.body, isEmpty);
          expect(request.headers['authorization'], isNull);
          return response(resolve[missing ? 'missing' : 'found']);
        },
      );
      addTearDown(h.client.close);
      await h.ready();
      final query = jsonObject(resolve['query']);
      Future<ArtifactEntry?> lookup() => h.client.resolveArtifact(
        query['workspaceId'] as String,
        query['sessionId'] as String,
        query['reference'] as String,
      );
      final entry = await lookup();
      expect(entry?.id, 'opaque-file');
      expect(entry?.name, '中文 file.py');
      expect(entry?.revision, 'r1');
      missing = true;
      expect(await lookup(), isNull);
    },
  );

  test(
    'denied file references are not retried or treated as missing files',
    () async {
      final h = Harness(
        handler: (_) async =>
            response({'error': 'session_workspace_mismatch'}, status: 403),
      );
      addTearDown(h.client.close);
      await h.ready();
      await expectLater(
        h.client.resolveArtifact('w1', 's1', '../outside.py'),
        throwsA(apiError('session_workspace_mismatch')),
      );
      expect(
        h.requests.where((request) => endpoint(request) == 'artifacts/resolve'),
        hasLength(1),
      );
    },
  );
}
