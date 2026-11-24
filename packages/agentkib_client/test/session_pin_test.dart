import 'package:agentkib_client/agentkib_client.dart';
import 'package:test/test.dart';

import 'support.dart';

JsonMap _access({required bool organize}) => {
  ...fixture('access'),
  'device': {...jsonObject(fixture('access')['device']), 'organize': organize},
};

void main() {
  test('session pinning requires an explicit host capability', () {
    final legacy = SessionSummary.fromJson({'id': 's1'});
    expect(legacy.pinned, isNull);
    expect(legacy.pinningAvailable, isNull);
    final active = SessionSummary.fromJson({
      'id': 's1',
      'pinned': true,
      'pinningAvailable': false,
    });
    expect(active.pinned, isTrue);
    expect(active.pinningAvailable, isFalse);
  });

  test(
    'session pinning uses the shared organize route and desired state',
    () async {
      final host = Harness(
        access: _access(organize: true),
        handler: (request) async {
          expect(endpoint(request), 'session-pin');
          expect(request.method, 'POST');
          expect(request.url.hasQuery, isFalse);
          expect(requestBody(request), {
            'sessionId': 'synthetic-session',
            'pinned': true,
          });
          return response({'pinned': true});
        },
      );
      addTearDown(host.client.closeAndWait);
      await host.client.connect();
      expect(
        await host.client.setSessionPinned('synthetic-session', true),
        isTrue,
      );
      expect(
        host.requests.where((request) => endpoint(request) == 'session-pin'),
        hasLength(1),
      );
    },
  );

  test('session pinning never posts without organize', () async {
    final host = Harness(access: _access(organize: false));
    addTearDown(host.client.closeAndWait);
    await host.client.connect();
    await expectLater(
      host.client.setSessionPinned('synthetic-session', true),
      throwsA(apiError('permission_denied', outcome: 'not-dispatched')),
    );
    expect(
      host.requests.where((request) => endpoint(request) == 'session-pin'),
      isEmpty,
    );
  });

  test(
    'an unconfirmed pin response reports the outcome without replay',
    () async {
      final host = Harness(
        access: _access(organize: true),
        handler: (request) async => response({'pinned': false}),
      );
      addTearDown(host.client.closeAndWait);
      await host.client.connect();
      await expectLater(
        host.client.setSessionPinned('synthetic-session', true),
        throwsA(apiError('outcome_unknown', outcome: 'unknown')),
      );
      expect(
        host.requests.where((request) => endpoint(request) == 'session-pin'),
        hasLength(1),
      );
    },
  );
}
