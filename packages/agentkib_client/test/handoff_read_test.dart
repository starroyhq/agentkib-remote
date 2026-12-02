import 'dart:async';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:test/test.dart';

import 'support.dart';

void main() {
  for (final cancelBeforeReply in [false, true]) {
    test(
      'handoff 429 leaves the next send available (cancelled: $cancelBeforeReply)',
      () async {
        final readReached = Completer<void>();
        final reply = Completer<void>();
        final harness = Harness(
          handler: (request) async {
            if (endpoint(request).startsWith('requests/')) {
              readReached.complete();
              await reply.future;
              return response(
                {'error': 'rate_limited'},
                status: 429,
                headers: {'retry-after': '30'},
              );
            }
            return response({'accepted': true});
          },
        );
        addTearDown(harness.client.close);
        final context = await harness.ready();
        final a = await harness.client.send(context, text: 'A');
        final cancellation = CancellationToken();
        final reading = expectLater(
          harness.client.handoffReceipt(a.requestId!, cancellation),
          throwsA(
            apiError(cancelBeforeReply ? 'request_cancelled' : 'rate_limited'),
          ),
        );
        await readReached.future;
        if (cancelBeforeReply) cancellation.cancel();
        reply.complete();
        await reading;
        expect(harness.client.requestBackoffRemaining, Duration.zero);
        expect(
          (await harness.client.send(context, text: 'B')).accepted,
          isTrue,
        );
        expect(
          harness.requests.where((r) => r.method == 'POST').map(endpoint),
          ['send', 'send'],
        );
      },
    );
  }

  test('a regular receipt 429 still sets the host request budget', () async {
    final harness = Harness(
      handler: (_) async => response(
        {'error': 'rate_limited'},
        status: 429,
        headers: {'retry-after': '30'},
      ),
    );
    addTearDown(harness.client.close);
    final context = await harness.ready();
    await expectLater(
      harness.client.receipt('request-a'),
      throwsA(apiError('rate_limited')),
    );
    expect(harness.client.requestBackoffRemaining, greaterThan(Duration.zero));
    await expectLater(
      harness.client.send(context, text: 'B'),
      throwsA(apiError('request_budget_paused', outcome: 'not-dispatched')),
    );
    expect(harness.requests.where((r) => r.method == 'POST'), isEmpty);
  });
}
