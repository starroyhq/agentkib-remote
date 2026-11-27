import 'package:agentkib_client/agentkib_client.dart';
import 'package:test/test.dart';

import 'support.dart';

Matcher _failure(
  String code,
  int status,
  SessionHistoryReadReason? reason, {
  String? outcome,
}) => isA<ApiException>()
    .having((error) => error.code, 'code', code)
    .having((error) => error.statusCode, 'status', status)
    .having((error) => error.reason, 'history reason', reason)
    .having((error) => error.controlOutcome, 'write outcome', outcome);

void main() {
  test(
    'keeps the optional registered history reason and legacy error code',
    () async {
      final h = Harness(
        handler: (request) async {
          expect(request.method, 'GET');
          expect(endpoint(request), 'events');
          return response({
            'error': 'request_failed',
            'reason': 'TRANSCRIPT_SCAN_STATE_LIMIT',
          }, status: 500);
        },
      );
      addTearDown(h.client.close);
      await h.ready();

      await expectLater(
        h.client.events('s1'),
        throwsA(
          _failure(
            'request_failed',
            500,
            SessionHistoryReadReason.transcriptScanStateLimit,
          ),
        ),
      );
    },
  );

  for (final reason in [
    'Native error: synthetic private detail',
    'session-image-unavailable',
    {'unexpected': 'reason shape'},
  ]) {
    test(
      'ignores history details outside the history allowlist ($reason)',
      () async {
        final h = Harness(
          handler: (_) async => response({
            'error': 'request_failed',
            'reason': reason,
          }, status: 500),
        );
        addTearDown(h.client.close);
        await h.ready();

        await expectLater(
          h.client.events('s1'),
          throwsA(_failure('request_failed', 500, null)),
        );
      },
    );
  }

  test('an older host can still return just the stale cursor error', () async {
    final h = Harness(
      handler: (_) async => response({'error': 'stale_cursor'}, status: 409),
    );
    addTearDown(h.client.close);
    await h.ready();

    await expectLater(
      h.client.events('s1', cursor: 'old'),
      throwsA(_failure('stale_cursor', 409, null)),
    );
  });

  test('a history detail cannot override an explicit access error', () async {
    final h = Harness(
      handler: (_) async => response({
        'error': 'access_changed',
        'reason': 'history-read-missing',
      }, status: 403),
    );
    addTearDown(h.client.close);
    await h.ready();

    await expectLater(
      h.client.events('s1'),
      throwsA(_failure('access_changed', 403, null)),
    );
  });

  test('ignores history reason fields from other routes', () async {
    final h = Harness(
      handler: (request) async {
        expect(endpoint(request), 'catalog');
        return response({
          'error': 'request_failed',
          'reason': 'history-read-missing',
        }, status: 500);
      },
    );
    addTearDown(h.client.close);
    await h.ready();

    await expectLater(
      h.client.catalog(),
      throwsA(_failure('request_failed', 500, null)),
    );
  });

  test('a 504 history read retains its timeout detail', () async {
    final h = Harness(
      handler: (request) async {
        expect(request.method, 'GET');
        expect(endpoint(request), 'events');
        return response({
          'error': 'outcome_unknown',
          'reason': 'runtime_read_timeout',
        }, status: 504);
      },
    );
    addTearDown(h.client.close);
    await h.ready();

    await expectLater(
      h.client.events('s1'),
      throwsA(
        _failure(
          'outcome_unknown',
          504,
          SessionHistoryReadReason.runtimeReadTimeout,
        ),
      ),
    );
  });

  for (final (code, status, reason) in [
    ('outcome_unknown', 500, 'runtime_read_timeout'),
    ('request_failed', 504, 'runtime_read_timeout'),
    ('outcome_unknown', 504, 'history-read-missing'),
    ('request_failed', 504, 'history-read-missing'),
  ]) {
    test(
      'does not decode a mismatched read timeout ($code, $status, $reason)',
      () async {
        final h = Harness(
          handler: (_) async =>
              response({'error': code, 'reason': reason}, status: status),
        );
        addTearDown(h.client.close);
        await h.ready();

        await expectLater(
          h.client.events('s1'),
          throwsA(_failure(code, status, null)),
        );
      },
    );
  }

  test(
    'a write timeout still returns an unknown outcome without history detail',
    () async {
      final access = fixture('access');
      final h = Harness(
        access: {
          ...access,
          'device': {...jsonObject(access['device']), 'organize': true},
        },
        handler: (request) async {
          expect(request.method, 'POST');
          expect(endpoint(request), 'session-pin');
          return response({
            'error': 'outcome_unknown',
            'reason': 'runtime_read_timeout',
          }, status: 504);
        },
      );
      addTearDown(h.client.close);
      await h.ready();
      await expectLater(
        h.client.setSessionPinned('s1', true),
        throwsA(_failure('outcome_unknown', 504, null, outcome: 'unknown')),
      );
      expect(
        h.requests.where((request) => endpoint(request) == 'session-pin'),
        hasLength(1),
      );
    },
  );
}
