import 'dart:io';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

import 'support.dart';

enum _Mode { defaultHttps, disabledHttps, legacyLan, routedHttps }

final _control = Uri.parse('https://control.synthetic.test');
final _preview = Uri.parse('https://preview.synthetic.test/p/file');

HostConnection _connection(_Mode mode) => mode == _Mode.legacyLan
    ? HostConnection.lan(Uri.parse('http://192.168.1.10:7443'))
    : HostConnection.https(_control);

AgentKibClient _client(
  _Mode mode, {
  http.Client? control,
  SecurityContext? trust,
  http.Client Function()? publicFactory,
  CredentialStore? credentials,
}) {
  final connection = _connection(mode);
  // Keep a separate constructor call to exercise the public API's default.
  if (mode == _Mode.defaultHttps) {
    return AgentKibClient(
      connection: connection,
      httpClient: control,
      directSecurityContext: trust,
      publicHttpClientFactory: publicFactory,
      credentialStore: credentials,
    );
  }
  return AgentKibClient(
    connection: connection,
    httpClient: control,
    directSecurityContext: trust,
    publicHttpClientFactory: publicFactory,
    credentialStore: credentials,
    enableDirectConnections: mode != _Mode.disabledHttps,
  );
}

class _RecordingClient extends http.BaseClient {
  final requests = <http.BaseRequest>[];
  var closeCount = 0;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (closeCount > 0) throw http.ClientException('Closed fixture');
    requests.add(request);
    await request.finalize().drain<void>();
    return http.StreamedResponse(Stream.value([1, 2, 3]), 200);
  }

  @override
  void close() => closeCount++;
}

void main() {
  for (final mode in _Mode.values) {
    group(mode.name, () {
      test(
        'invalid anonymous requests never reach a connection pool',
        () async {
          var pools = 0;
          final client = _client(
            mode,
            publicFactory: () {
              pools++;
              return _RecordingClient();
            },
          );
          addTearDown(client.close);
          final content = client.createPreviewHttpClient();
          for (final uri in [
            _preview.replace(scheme: 'http'),
            _preview.replace(userInfo: 'user:synthetic'),
            client.connection.baseUri,
          ]) {
            await expectLater(
              content.get(uri),
              throwsA(isA<http.ClientException>()),
            );
          }
          for (final name in [
            'Cookie',
            'cOoKiE',
            'Authorization',
            'aUtHoRiZaTiOn',
            'X-CSRF-Token',
            'x-cSrF-tOkEn',
          ]) {
            await expectLater(
              content.get(_preview, headers: {name: 'synthetic'}),
              throwsA(isA<http.ClientException>()),
            );
          }
          expect(pools, 0);
        },
      );

      test('preview pools are isolated and released with their host', () async {
        final control = _RecordingClient();
        final pools = <_RecordingClient>[];
        final client = _client(
          mode,
          control: control,
          publicFactory: () {
            final pool = _RecordingClient();
            pools.add(pool);
            return pool;
          },
        );
        addTearDown(client.close);
        final first = client.createPreviewHttpClient();
        final second = client.createPreviewHttpClient();
        await first.get(_preview);
        await first.get(_preview.replace(path: '/p/another'));
        await second.get(_preview);
        expect(pools, hasLength(2));
        expect(pools[0].requests, hasLength(2));
        expect(pools[1].requests, hasLength(1));
        expect(control.requests, isEmpty);
        first.close();
        expect(pools[0].closeCount, 1);
        expect(pools[1].closeCount, 0);
        expect(control.closeCount, 0);
        await second.get(_preview);
        client.close();
        expect(control.closeCount, 1);
        expect(pools.map((p) => p.closeCount), everyElement(1));
        await expectLater(
          second.get(_preview),
          throwsA(isA<http.ClientException>()),
        );
        expect(
          client.createPreviewHttpClient,
          throwsA(isA<http.ClientException>()),
        );
        first.close();
        second.close();
        expect(pools.map((p) => p.closeCount), everyElement(1));
      });
    });
  }

  test(
    'all modes return real HTTPS redirects without following them',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'agentkib-anonymous-tls-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final key = '${directory.path}/key.pem';
      final cert = '${directory.path}/cert.pem';
      final generated = await Process.run('openssl', [
        'req',
        '-x509',
        '-newkey',
        'rsa:2048',
        '-nodes',
        '-days',
        '1',
        '-subj',
        '/CN=127.0.0.1',
        '-addext',
        'subjectAltName=IP:127.0.0.1',
        '-addext',
        'basicConstraints=critical,CA:TRUE',
        '-addext',
        'keyUsage=critical,digitalSignature,keyEncipherment,keyCertSign',
        '-addext',
        'extendedKeyUsage=serverAuth',
        '-keyout',
        key,
        '-out',
        cert,
      ]);
      expect(generated.exitCode, 0, reason: 'Synthetic TLS fixture generation');
      final server = await HttpServer.bindSecure(
        InternetAddress.loopbackIPv4,
        0,
        SecurityContext()
          ..usePrivateKey(key)
          ..useCertificateChain(cert),
      );
      addTearDown(() => server.close(force: true));
      final received = <HttpRequest>[];
      server.listen((request) async {
        received.add(request);
        if (request.uri.path == '/redirect') {
          request.response.statusCode = HttpStatus.found;
          request.response.headers.set(HttpHeaders.locationHeader, '/target');
          request.response.headers.add(
            HttpHeaders.setCookieHeader,
            'preview_untrusted=synthetic; Secure; Path=/',
          );
        } else {
          request.response.write('preview');
        }
        await request.response.close();
      });
      final trust = SecurityContext(withTrustedRoots: false)
        ..setTrustedCertificates(cert);
      final origin = Uri.parse('https://127.0.0.1:${server.port}');
      for (final mode in _Mode.values) {
        final connection = _connection(mode);
        final credentials = MemoryCredentialStore();
        await credentials.write(
          connection.storageKey,
          HostCredentials(
            bearerToken: 'synthetic-bearer',
            cookies: [
              StoredCookie(
                name: 'ak_web_secure',
                value: 'synthetic-cookie',
                host: connection.baseUri.host,
              ),
            ],
          ),
        );
        final authenticatedRequests = <http.Request>[];
        final client = _client(
          mode,
          trust: trust,
          credentials: credentials,
          control: MockClient((request) async {
            authenticatedRequests.add(request);
            return response(
              endpoint(request) == 'info' ? fixture('info') : fixture('access'),
            );
          }),
        );
        addTearDown(client.close);
        await client.connect();
        expect(
          authenticatedRequests.last.headers[connection.isLan
              ? 'authorization'
              : 'cookie'],
          connection.isLan
              ? 'Bearer synthetic-bearer'
              : 'ak_web_secure=synthetic-cookie',
        );
        final content = client.createPreviewHttpClient();
        final redirect = await content.get(origin.resolve('/redirect'));
        expect(redirect.statusCode, HttpStatus.found);
        expect(redirect.headers[HttpHeaders.locationHeader], '/target');
        expect(await content.read(origin.resolve('/file')), 'preview');
      }
      expect(received.map((r) => r.uri.path), [
        for (final _ in _Mode.values) ...['/redirect', '/file'],
      ]);
      for (final request in received) {
        expect(request.headers.value(HttpHeaders.cookieHeader), isNull);
        expect(request.headers.value(HttpHeaders.authorizationHeader), isNull);
        expect(request.headers.value('x-csrf-token'), isNull);
      }
    },
  );
}
