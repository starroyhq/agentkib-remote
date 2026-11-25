import 'package:agentkib_client/agentkib_client.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

import 'support.dart';

const alias = 'device-00000000-0000-4000-8000-000000000000';
const row = {
  'deviceId': alias,
  'category': 'stream',
  'requests': 32,
  'rejected': 2,
};

void main() {
  test(
    'reads only the optional current pairing diagnostics in one GET',
    () async {
      final h = Harness();
      addTearDown(h.client.close);
      expect(await h.client.readRateDiagnostics(), isEmpty);
      expect(h.requests, isEmpty);
      final access = await h.client.connect();
      final count = h.requests.length;
      h.accessValue = {
        ...h.accessValue,
        'rateDiagnostics': [
          {...row, 'address': 'https://secret.invalid'},
          {...row, 'category': '/api/web/v1/live?private'},
          {...row, 'category': 'api', 'rejected': 33},
          {...row, 'category': 'catalog', 'deviceId': 'private-device-id'},
        ],
      };
      final rates = await h.client.readRateDiagnostics();
      expect(rates, hasLength(1));
      expect(rates.single.deviceId, alias);
      expect(rates.single.category, HostRateCategory.stream);
      expect(rates.single.requests, 32);
      expect(rates.single.rejected, 2);
      expect(h.requests.length, count + 1);
      expect(h.requests.last.method, 'GET');
      expect(endpoint(h.requests.last), 'access');
      expect(h.requests.last.url.queryParameters, {'rateDiagnostics': '1'});
      expect(h.requests.last.followRedirects, isFalse);
      expect(h.client.accessState, same(access));
    },
  );

  test('older hosts and a different pairing have no diagnostic rows', () async {
    final h = Harness();
    addTearDown(h.client.close);
    final access = await h.client.connect();
    expect(await h.client.readRateDiagnostics(), isEmpty);
    h.accessValue = {
      ...h.accessValue,
      'bootId': 'new-boot',
      'rateDiagnostics': [row],
    };
    expect(await h.client.readRateDiagnostics(), isEmpty);
    h.accessValue = {
      ...h.accessValue,
      'bootId': access.bootId,
      'device': {'id': 'other-device'},
    };
    expect(await h.client.readRateDiagnostics(), isEmpty);
    expect(h.client.accessState, same(access));
  });

  test(
    'a failed diagnostic read never retries or starts route recovery',
    () async {
      var diagnostics = 0, accessReads = 0;
      final client = AgentKibClient(
        connection: HostConnection.https(
          Uri.parse('https://host.example.invalid'),
        ),
        enableDirectConnections: true,
        publicHttpClientFactory: () => throw StateError('unexpected recovery'),
        httpClient: MockClient((request) async {
          expect(endpoint(request), 'access');
          if (request.url.queryParameters.containsKey('rateDiagnostics')) {
            diagnostics++;
            throw http.ClientException('offline');
          }
          accessReads++;
          return response(fixture('access'));
        }),
      );
      addTearDown(client.close);
      final access = await client.connect();
      await expectLater(
        client.readRateDiagnostics(),
        throwsA(isA<http.ClientException>()),
      );
      expect(diagnostics, 1);
      expect(accessReads, 1);
      expect(client.accessState, same(access));
      expect(client.routeState, ConnectionRouteState.public);
    },
  );

  test('rejects oversized and mixed-device diagnostic data', () {
    expect(HostRateDiagnostic.parse(List.filled(13, row)), isEmpty);
    expect(
      HostRateDiagnostic.parse([
        row,
        {
          ...row,
          'category': 'probe',
          'deviceId': 'device-00000000-0000-4000-8000-000000000001',
        },
      ]),
      isEmpty,
    );
    expect(HostRateDiagnostic.parse([row, row]), hasLength(1));
  });
}
