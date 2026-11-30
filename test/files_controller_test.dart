import 'dart:async';
import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/files/artifact_preview_controller.dart';
import 'package:agentkib_remote/files/artifact_transport.dart';
import 'package:agentkib_remote/files/files_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'files_test_support.dart';

void main() {
  final downloadFailures = <String, http.Client Function()>{
    '404': () => MockClient((_) async => http.Response('', 404)),
    '403': () => MockClient((_) async => http.Response('', 403)),
    'oversized': () => MockClient.streaming(
      (_, _) async => http.StreamedResponse(
        const Stream.empty(),
        200,
        contentLength: artifactByteLimit + 1,
      ),
    ),
    'network': () => MockClient(
      (_) async => throw http.ClientException('private ticket URL'),
    ),
    'timeout': () => MockClient((_) => Completer<http.Response>().future),
  };
  for (final failure in downloadFailures.entries) {
    for (final export in [false, true]) {
      test(
        '${failure.key} ${export ? 'export' : 'preview'} failure stays visible and can retry',
        () async {
          final client = ContentClient();
          final host = contentHost(client);
          final failing = failure.value();
          var recovered = false;
          final transport = ArtifactTransport(
            downloadTimeout: const Duration(milliseconds: 20),
            client: MockClient.streaming((request, body) async {
              if (recovered) {
                return http.StreamedResponse(Stream.value([1, 2, 3]), 200);
              }
              // A fresh request avoids finalizing the MockClient request twice.
              return failing.send(http.Request(request.method, request.url));
            }),
          );
          final model = ArtifactPreviewController(
            host,
            workspaceId: 'workspace-a',
            entry: contentEntry('image', 'image'),
            transport: transport,
          );
          addTearDown(() {
            model.dispose();
            host.dispose();
            failing.close();
          });
          if (export) {
            await model.load();
            // The first failed preview must not prevent a fresh export attempt.
            expect(await model.download(), isNull);
          } else {
            await model.load();
          }
          expect(model.error, isA<ArtifactDownloadException>());
          expect(model.error.toString(), isNot(contains('private ticket URL')));
          expect(model.current, isTrue);
          expect(model.ended, isFalse);
          expect(model.busy, isFalse);
          expect(model.exporting, isFalse);
          recovered = true;
          if (export) {
            expect(await model.download(), [1, 2, 3]);
          } else {
            await model.load();
            expect(model.bytes, [1, 2, 3]);
            expect(model.ticket, isNotNull);
          }
          expect(model.error, isNull);
        },
      );
    }
  }
  test(
    'preview ticket denial verifies actual control permission before clearing',
    () async {
      final client = ContentClient();
      final host = contentHost(client);
      var checks = 0;
      client.readAccess = () async {
        checks++;
        return contentAccess(files: false);
      };
      final model = ArtifactPreviewController(
        host,
        workspaceId: 'workspace-a',
        entry: contentEntry('image', 'image'),
        transport: ArtifactTransport(
          client: MockClient((_) async => http.Response('', 403)),
        ),
      );
      await model.load();
      expect(checks, 1);
      expect(model.ended, isTrue);
      expect(model.ticket, isNull);
      expect(model.bytes, isNull);
      model.dispose();
      host.dispose();
    },
  );
  test('control-origin ticket denial ends the private view', () async {
    final client = ContentClient();
    final host = contentHost(client);
    client.readTicket = (_) async =>
        throw const ApiException('files_not_permitted', statusCode: 403);
    final model = ArtifactPreviewController(
      host,
      workspaceId: 'workspace-a',
      entry: contentEntry('image', 'image'),
    );
    await model.load();
    expect(model.ended, isTrue);
    expect(model.ticket, isNull);
    expect(model.bytes, isNull);
    model.dispose();
    host.dispose();
  });
  test(
    'export does not release bytes if its ticket expired during verification',
    () async {
      final client = ContentClient();
      final host = contentHost(client);
      final expires = DateTime.now().add(const Duration(milliseconds: 100));
      client.readTicket = (_) async =>
          contentTicket(expires: expires.millisecondsSinceEpoch);
      client.readAccess = () async {
        final wait = expires.difference(DateTime.now());
        if (wait > Duration.zero) await Future<void>.delayed(wait);
        return contentAccess();
      };
      final model = ArtifactPreviewController(
        host,
        workspaceId: 'workspace-a',
        entry: contentEntry('image', 'image'),
        transport: ArtifactTransport(
          client: MockClient((_) async => http.Response('data', 200)),
        ),
      );
      expect(await model.download(), isNull);
      expect((model.error as ApiException).code, 'artifact_expired');
      expect(model.current, isTrue);
      model.dispose();
      host.dispose();
    },
  );
  test(
    'transport failures do not mutate caller cancellation and abort the HTTP request',
    () async {
      final aborted = Completer<void>();
      final bodyCancelled = Completer<void>();
      final body = StreamController<List<int>>(
        onCancel: () => bodyCancelled.complete(),
      );
      final transport = ArtifactTransport(
        client: MockClient.streaming((request, _) async {
          (request as http.AbortableRequest).abortTrigger!.then(
            (_) => aborted.complete(),
          );
          return http.StreamedResponse(body.stream, 404);
        }),
      );
      final cancel = CancellationToken();
      await expectLater(
        transport.download(contentTicket().url, cancellation: cancel),
        throwsA(
          isA<ArtifactDownloadException>().having(
            (e) => e.statusCode,
            'status',
            404,
          ),
        ),
      );
      await aborted.future;
      await bodyCancelled.future;
      expect(cancel.isCancelled, isFalse);
      transport.close();
      await body.close();
    },
  );
  test(
    'explicit cancellation finishes immediately without waiting for response headers',
    () async {
      final started = Completer<void>(), headers = Completer<http.Response>();
      final transport = ArtifactTransport(
        client: MockClient((_) {
          started.complete();
          return headers.future;
        }),
      );
      final cancel = CancellationToken();
      final result = transport.download(
        contentTicket().url,
        cancellation: cancel,
      );
      final expectation = expectLater(
        result,
        throwsA(
          isA<ApiException>().having(
            (e) => e.code,
            'code',
            'request_cancelled',
          ),
        ),
      );
      await started.future;
      cancel.cancel();
      await expectation;
      headers.complete(http.Response('late content', 200));
      transport.close();
    },
  );
  testWidgets(
    'preview tickets renew without dropping bytes and changed revisions clear the preview',
    (tester) async {
      final client = ContentClient();
      final host = contentHost(client);
      var tickets = 0;
      client.readTicket = (_) async {
        tickets++;
        return contentTicket(
          kind: 'image',
          revision: tickets < 3 ? 'revision-a' : 'revision-b',
          expires: DateTime.now().millisecondsSinceEpoch + 31000,
        );
      };
      final model = ArtifactPreviewController(
        host,
        workspaceId: 'workspace-a',
        entry: contentEntry('image', 'image'),
        transport: ArtifactTransport(
          client: MockClient((_) async => http.Response('data', 200)),
        ),
      );
      await model.load();
      expect(model.ticket, isNotNull);
      final retained = model.bytes;
      await tester.pump(const Duration(milliseconds: 1100));
      expect(tickets, 2);
      expect(model.ticket, isNotNull);
      expect(identical(model.bytes, retained), true);
      await tester.pump(const Duration(milliseconds: 1100));
      expect(tickets, 3);
      expect(model.ticket, isNull);
      expect((model.error as ApiException).code, 'artifact_changed');
      model.dispose();
      host.dispose();
    },
  );
  test(
    'directory refresh retains only the current directory listing',
    () async {
      final client = ContentClient();
      final host = contentHost(client);
      final model = FilesController(host, workspaceId: 'workspace-a');
      final initial = ArtifactListing.fromJson({
        'directoryId': 'root',
        'entries': [contentEntry().json],
      });
      client.readFiles = (_) async => initial;
      await model.list();

      final response = Completer<ArtifactListing>();
      client.readFiles = (_) => response.future;
      final refresh = model.list();
      expect(model.busy, isTrue);
      expect(model.listing, same(initial));

      final child = ArtifactListing.fromJson({
        'directoryId': 'child',
        'parentId': 'root',
        'entries': [],
      });
      client.readFiles = (_) async => child;
      final navigation = model.list(directoryId: 'child');
      expect(model.listing, isNull);
      await navigation;
      response.complete(initial);
      await refresh;
      expect(model.listing, same(child));
      model.dispose();
      host.dispose();
    },
  );
  test('late directory response is discarded after host replacement', () async {
    final client = ContentClient(), response = Completer<ArtifactListing>();
    client.readFiles = (_) => response.future;
    final host = contentHost(client);
    final model = FilesController(host, workspaceId: 'workspace-a');
    final read = model.list();
    model.host.disconnect();
    response.complete(
      ArtifactListing.fromJson({
        'directoryId': 'old',
        'entries': [contentEntry().json],
      }),
    );
    await read;
    expect(model.ended, true);
    expect(model.listing, isNull);
    model.dispose();
    host.dispose();
  });
  test(
    'artifact pagination deduplicates IDs and directory parent is preserved',
    () async {
      final client = ContentClient();
      final host = contentHost(client);
      final model = FilesController(
        host,
        workspaceId: 'workspace-a',
        sessionId: 'session-a',
      );
      client.readArtifacts = (cursor) async => ArtifactPage.fromJson({
        'artifacts': [
          contentEntry().json,
          if (cursor != null) contentEntry('file-b').json,
        ],
        if (cursor == null) 'next_cursor': 'page-2',
      });
      await model.loadArtifacts();
      await model.loadArtifacts(more: true);
      expect(model.artifacts.map((e) => e.id), ['file-a', 'file-b']);
      expect(model.cursor, isNull);
      client.readFiles = (_) async => ArtifactListing.fromJson({
        'directoryId': 'child',
        'parentId': 'root',
        'entries': [],
      });
      await model.list(directoryId: 'child');
      expect(model.listing!.parentId, 'root');
      model.dispose();
      host.dispose();
    },
  );
  test(
    'authorization verification is shared and revocation clears an existing preview',
    () async {
      final client = ContentClient();
      final host = contentHost(client);
      final model = ArtifactPreviewController(
        host,
        workspaceId: 'workspace-a',
        entry: contentEntry(),
      );
      await model.load();
      expect(model.text, 'Synthetic file content');
      final gate = Completer<Access>();
      var checks = 0;
      client.readAccess = () {
        checks++;
        return gate.future;
      };
      final first = model.verifyAccess(), second = model.verifyAccess();
      expect(checks, 1);
      gate.complete(contentAccess(approved: false));
      expect(await first, false);
      expect(await second, false);
      expect(model.text, isNull);
      expect(model.ended, true);
      model.dispose();
      host.dispose();
    },
  );
  test('late artifact bytes are never kept after access revocation', () async {
    final client = ContentClient();
    final host = contentHost(client);
    final received = Completer<void>(), bytes = Completer<http.Response>();
    final transport = ArtifactTransport(
      client: MockClient((request) {
        received.complete();
        return bytes.future;
      }),
    );
    final model = ArtifactPreviewController(
      host,
      workspaceId: 'workspace-a',
      entry: contentEntry('image', 'image'),
      transport: transport,
    );
    final load = model.load();
    await received.future;
    client.identity = contentAccess(files: false);
    host.synchronizeAccess();
    bytes.complete(http.Response('data', 200));
    await load;
    expect(model.bytes, isNull);
    expect(model.ticket, isNull);
    expect(model.ended, true);
    model.dispose();
    host.dispose();
  });
  test(
    'anonymous downloads carry no control credentials and never follow redirects',
    () async {
      final transport = ArtifactTransport(
        client: MockClient((request) async {
          expect(request.headers, isEmpty);
          expect(request.followRedirects, false);
          return http.Response('data', 200);
        }),
      );
      expect(
        await transport.download(
          contentTicket().url,
          cancellation: CancellationToken(),
        ),
        [100, 97, 116, 97],
      );
      transport.close();
      final redirect = ArtifactTransport(
        client: MockClient(
          (_) async => http.Response(
            '',
            302,
            headers: {'location': 'https://control.example.test/api/access'},
          ),
        ),
      );
      await expectLater(
        redirect.download(
          contentTicket().url,
          cancellation: CancellationToken(),
        ),
        throwsA(isA<ApiException>()),
      );
      redirect.close();
    },
  );
  test(
    'oversized or cancelled downloads fail without exporting bytes',
    () async {
      final large = ArtifactTransport(
        client: MockClient.streaming(
          (request, body) async => http.StreamedResponse(
            const Stream.empty(),
            200,
            contentLength: artifactByteLimit + 1,
          ),
        ),
      );
      await expectLater(
        large.download(contentTicket().url, cancellation: CancellationToken()),
        throwsA(
          isA<ApiException>().having(
            (e) => e.code,
            'code',
            'artifact_too_large',
          ),
        ),
      );
      large.close();
      final cancelled = ArtifactTransport(
        client: MockClient((_) async => http.Response('data', 200)),
      );
      final token = CancellationToken()..cancel();
      await expectLater(
        cancelled.download(contentTicket().url, cancellation: token),
        throwsA(isA<ApiException>()),
      );
      cancelled.close();
    },
  );
  test(
    'tickets require isolated HTTPS, matching revision and unexpired lifetime',
    () {
      final origin = Uri.parse('https://control.example.test');
      for (final ticket in [
        contentTicket(url: 'https://control.example.test/p/t/file'),
        contentTicket(url: 'http://preview.example/p/t/file'),
        contentTicket(url: 'https://user:pass@preview.example/p/t/file'),
        contentTicket(revision: 'changed'),
        contentTicket(expires: 0),
      ]) {
        expect(
          () => validateArtifactTicket(ticket, origin, 'revision-a'),
          throwsA(isA<ApiException>()),
        );
      }
      validateArtifactTicket(contentTicket(), origin, 'revision-a');
      final html = isolatedArtifactHtml(contentTicket().url);
      expect(html, contains('sandbox="allow-scripts"'));
      expect(html, isNot(contains('allow-same-origin')));
      expect(html, contains('no-referrer'));
      expect(
        safeArtifactName('../../private/key\u0000.txt'),
        '_.._private_key_.txt',
      );
    },
  );
}
