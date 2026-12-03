import 'dart:convert';
import 'dart:io';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:test/test.dart';

import 'support.dart';

const _firstId = '00000000-0000-4000-8000-000000000090';

JsonMap _live(int revision, {Object? version = 1, String status = 'idle'}) => {
  ...fixture('live'),
  'executionMode': 'claude-managed',
  'revision': revision,
  'status': status,
  'sendEnabled': status == 'idle',
  'sendAdmissionVersion': ?version,
};

JsonMap _refusal(String reason, {String outcome = 'not-dispatched'}) => {
  'error': 'stale_state',
  'reason': reason,
  'controlOutcome': outcome,
};

bool _isSend(String endpoint) => endpoint == 'send';

void main() {
  final source = jsonObject(
    jsonDecode(
      File('fixtures/send-admission-scenarios.json').readAsStringSync(),
    ),
  );
  final mobile = (source['scenarios']! as List)
      .map(jsonObject)
      .where((row) => row['client'] == 'mobile');
  for (final scenario in mobile) {
    test('shared mobile case ${scenario['id']}', () async {
      final shown = jsonObject(scenario['shown']);
      final revision = shown['revision']! as int;
      final expected = jsonObject(scenario['expected']);
      final timeline = (scenario['timeline']! as List).map(jsonObject);
      final initialStatus = timeline.first['atMs'] == 0
          ? timeline.first['status'] as String? ?? 'idle'
          : 'idle';
      final version = scenario['hostSendAdmissionVersion'];
      final snapshot = _live(revision, version: version, status: initialStatus);
      final firstAttempt = expected['firstAttempt'];
      final legacy = scenario['clientBuild'] == '11-12' || version == null;

      late Harness h;
      var posts = 0, actualInputs = 0;
      h = Harness(
        access: {...fixture('access'), 'sendAdmissionVersion': ?version},
        live: snapshot,
        handler: (request) async {
          expect(_isSend(endpoint(request)), isTrue);
          posts++;
          final body = requestBody(request);
          expect(body['expectedRevision'], revision);
          if (posts == 1) expect(body['requestId'], _firstId);
          if (firstAttempt != null && posts == 1) {
            final frame = timeline.lastWhere(
              (row) =>
                  (row['atMs']! as int) <= (scenario['refreshAtMs']! as int),
            );
            h.liveValue = _live(
              frame['revision']! as int,
              status: frame['status']! as String,
              version: version,
            );
            return response(
              _refusal(jsonObject(firstAttempt)['reason']! as String),
              status: 409,
            );
          }
          if (expected['outcome'] == 'not-dispatched') {
            return response(
              _refusal(expected['reason']! as String),
              status: 409,
            );
          }
          actualInputs++;
          return response({'accepted': true});
        },
      );
      addTearDown(h.client.close);
      final original = (await h.ready()).withRequestId(_firstId);
      final shownState = LiveState.fromJson(snapshot);
      h.requests.clear();
      if (legacy) {
        // A released client's exact gate rejects projected revision progress.
        // W1 has no such progress yet and is blocked by its running UI gate,
        // exercised in the Flutter replay.
        if (initialStatus == 'running') {
          await expectLater(
            () => h.client.send(original, text: 'next'),
            throwsA(apiError('send_unavailable', outcome: 'not-dispatched')),
          );
          expect(posts, 0);
          return;
        }
        final last = timeline.last['revision'];
        h.liveValue = _live(
          last is int && last != revision ? last : revision + 1,
          version: version,
        );
        await h.client.live('s1');
        await expectLater(
          () => h.client.send(original, text: 'next'),
          throwsA(apiError('revision_conflict', outcome: 'not-dispatched')),
        );
        expect(posts, 0);
        return;
      }

      if (initialStatus == 'idle') {
        final last = timeline.last['revision']! as int;
        h.liveValue = _live(last, version: version);
        await h.client.live('s1');
        h.requests.clear();
      }
      final retryIds = <String>[];
      final freshReads = <LiveState>[];
      final operation = h.client.sendWithAdmission(
        original,
        shown: shownState,
        text: 'next',
        isCurrent: () => true,
        onRefresh: freshReads.add,
        onRetry: retryIds.add,
      );
      if (expected['outcome'] == 'accepted') {
        expect((await operation).accepted, isTrue);
      } else {
        await expectLater(
          operation,
          throwsA(
            allOf(
              apiError('stale_state', outcome: 'not-dispatched'),
              isA<ApiException>().having(
                (e) => e.reason,
                'reason',
                expected['reason'],
              ),
            ),
          ),
        );
      }
      final retries = expected['automaticRetries']! as int;
      expect(posts, retries + 1);
      expect(freshReads, hasLength(retries));
      expect(actualInputs, expected['nativeInputs']);
      expect(retryIds, hasLength(retries));
      expect(h.requests.map(endpoint), [
        'send',
        if (retries == 1) ...['access', 'live', 'send'],
      ]);
      if (retries == 1) {
        expect(retryIds.single, isNot(_firstId));
        expect(requestBody(h.requests.last)['requestId'], retryIds.single);
      }
    });
  }

  for (final version in [null, 0, '1']) {
    test('session version $version cannot opt in despite v1 access', () async {
      final h = Harness(
        access: {...fixture('access'), 'sendAdmissionVersion': 1},
        live: _live(7, version: version),
      );
      addTearDown(h.client.close);
      final ctx = (await h.ready()).withRequestId(_firstId);
      await expectLater(
        h.client.sendWithAdmission(
          ctx,
          shown: LiveState.fromJson(h.liveValue),
          text: 'next',
          isCurrent: () => true,
          onRefresh: (_) {},
          onRetry: (_) {},
        ),
        throwsA(apiError('control_not_ready', outcome: 'not-dispatched')),
      );
      expect(h.requests.map(endpoint), isNot(contains('send')));
    });
  }

  for (final scenario in [
    'still running',
    'revoked',
    'v1 disappeared',
    'second uncertain',
    'second refused',
    'first uncertain',
    'wrong reason',
  ]) {
    test('retry boundary: $scenario', () async {
      late Harness h;
      var posts = 0;
      h = Harness(
        access: {...fixture('access'), 'sendAdmissionVersion': 1},
        live: _live(10),
        handler: (request) async {
          expect(endpoint(request), 'send');
          posts++;
          if (posts == 1) {
            if (scenario == 'revoked') {
              h.accessValue = {
                ...h.accessValue,
                'device': {
                  ...jsonObject(h.accessValue['device']),
                  'send': false,
                },
              };
            }
            h.liveValue = _live(
              11,
              version: scenario == 'v1 disappeared' ? null : 1,
              status: scenario == 'still running' ? 'running' : 'idle',
            );
            return response(
              _refusal(
                scenario == 'wrong reason'
                    ? 'binding-changed'
                    : 'send-admission-unsettled',
                outcome: scenario == 'first uncertain'
                    ? 'unknown'
                    : 'not-dispatched',
              ),
              status: 409,
            );
          }
          return response(
            _refusal(
              'send-admission-unsettled',
              outcome: scenario == 'second uncertain'
                  ? 'unknown'
                  : 'not-dispatched',
            ),
            status: 409,
          );
        },
      );
      addTearDown(h.client.close);
      final ctx = (await h.ready()).withRequestId(_firstId);
      h.requests.clear();
      final retryIds = <String>[];
      final uncertain = scenario.endsWith('uncertain');
      final retried = scenario.startsWith('second');
      await expectLater(
        h.client.sendWithAdmission(
          ctx,
          shown: LiveState.fromJson(h.liveValue),
          text: 'next',
          isCurrent: () => true,
          onRefresh: (_) {},
          onRetry: retryIds.add,
        ),
        throwsA(
          apiError(
            'stale_state',
            outcome: uncertain ? 'unknown' : 'not-dispatched',
          ),
        ),
      );
      expect(posts, retried ? 2 : 1);
      final endpoints = h.requests.map(endpoint);
      expect(
        endpoints.where((path) => path == 'access'),
        hasLength(
          scenario == 'first uncertain' || scenario == 'wrong reason' ? 0 : 1,
        ),
      );
      expect(
        endpoints.where((path) => path == 'live').length,
        lessThanOrEqualTo(1),
      );
      expect(
        (await h.client.pendingControls()).map((row) => row.requestId),
        uncertain ? [retried ? retryIds.single : _firstId] : isEmpty,
      );
    });
  }
}
