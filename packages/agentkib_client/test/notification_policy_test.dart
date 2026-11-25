import 'dart:convert';
import 'dart:io';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:test/test.dart';

import 'support.dart';

final _policyFixture = jsonObject(
  jsonDecode(File('fixtures/notification_policy.json').readAsStringSync()),
);
final _offered = jsonObject(_policyFixture['capabilities']);
final _response = jsonObject(_policyFixture['response']);
final _policy = jsonObject(_response['policy']);

JsonMap _access({
  Object? version = 1,
  bool settings = true,
  String accessMode = 'full',
  bool experimentalEnabled = true,
}) => {
  ...fixture('access'),
  ..._offered,
  'pushPolicyVersion': ?version,
  'experimentalEnabled': experimentalEnabled,
  'device': {
    ...jsonObject(fixture('access')['device']),
    'accessMode': accessMode,
    'settings': settings,
  },
}..removeWhere((name, _) => version == null && name == 'pushPolicyVersion');

void main() {
  test(
    'older and unknown hosts are never asked for notification policy',
    () async {
      for (final version in [null, 2, '1']) {
        final h = Harness(
          access: _access(version: version),
          handler: (_) async => throw StateError('Unexpected request'),
        );
        addTearDown(h.client.closeAndWait);
        await h.client.connect();
        expect(h.client.canReadNotificationPolicy, isFalse);
        expect(h.client.canUpdateNotificationPolicy, isFalse);
        final unsupported = throwsA(
          apiError('capability_unavailable', outcome: 'not-dispatched'),
        );
        await expectLater(h.client.notificationPolicy(), unsupported);
        await expectLater(
          h.client.updateNotificationPolicy(
            NotificationPolicyPatch(enabled: false),
          ),
          unsupported,
        );
        expect(h.requests.map(endpoint), ['access']);
      }
    },
  );

  test(
    'per-computer policy is readable without APNs or settings permission',
    () async {
      for (final (address, access) in [
        (null, _access(settings: false)),
        (null, _access(accessMode: 'scoped')),
        (null, _access(experimentalEnabled: false)),
        (
          HostConnection.lan(Uri.parse('http://192.168.1.42:8123')),
          {..._access(), 'bearerToken': 'synthetic-lan-token'},
        ),
      ]) {
        final h = Harness(
          connection: address,
          access: access,
          handler: (request) async {
            expect(request.method, 'GET');
            expect(endpoint(request), 'push/policy');
            return response(_response);
          },
        );
        addTearDown(h.client.closeAndWait);
        final result = await h.client.connect();
        expect(result.push, isNull);
        expect(result.pushPolicyVersion, 1);
        expect(h.client.canReadNotificationPolicy, isTrue);
        expect(h.client.canUpdateNotificationPolicy, isFalse);
        final policy = await h.client.notificationPolicy();
        expect(policy.enabled, isTrue);
        expect(policy.onlyAway, isTrue);
        expect(policy.categories[NotificationCategory.question], isFalse);
        expect(
          (policy.quietHours?.start, policy.quietHours?.end),
          ('22:00', '08:00'),
        );
        await expectLater(
          h.client.updateNotificationPolicy(
            NotificationPolicyPatch(enabled: false),
          ),
          throwsA(apiError('permission_denied', outcome: 'not-dispatched')),
        );
        expect(
          h.requests.where((r) => endpoint(r) == 'push/policy'),
          hasLength(1),
        );
      }
    },
  );

  test(
    'PATCH fields alone go to POST, including explicit null to clear',
    () async {
      final sent = <JsonMap>[];
      final h = Harness(
        access: _access(),
        handler: (request) async {
          expect(request.method, 'POST');
          expect(endpoint(request), 'push/policy');
          expect(request.url.hasQuery, isFalse);
          expect(request.headers['x-csrf-token'], 'synthetic-csrf');
          expect(request.headers['x-agentkib-protocol'], '2');
          final patch = requestBody(request);
          sent.add(patch);
          return response({
            'policy': {
              ..._policy,
              ...patch,
              'categories': {
                ...jsonObject(_policy['categories']),
                ...(patch['categories'] == null
                    ? const <String, Object?>{}
                    : jsonObject(patch['categories'])),
              },
            },
          });
        },
      );
      addTearDown(h.client.closeAndWait);
      await h.client.connect();
      expect(h.client.canUpdateNotificationPolicy, isTrue);
      final category = await h.client.updateNotificationPolicy(
        NotificationPolicyPatch(
          enabled: false,
          categories: {NotificationCategory.failed: false},
        ),
      );
      expect(category.enabled, isFalse);
      expect(category.categories[NotificationCategory.approval], isTrue);
      expect(category.categories[NotificationCategory.failed], isFalse);
      expect(category.quietHours?.start, '22:00');
      final quiet = await h.client.updateNotificationPolicy(
        NotificationPolicyPatch(
          onlyAway: false,
          quietHours: NotificationQuietHours(start: '23:15', end: '06:45'),
        ),
      );
      expect(quiet.onlyAway, isFalse);
      expect(quiet.quietHours?.end, '06:45');
      final cleared = await h.client.updateNotificationPolicy(
        NotificationPolicyPatch(clearQuietHours: true),
      );
      expect(cleared.quietHours, isNull);
      expect(sent, [
        {
          'enabled': false,
          'categories': {'failed': false},
        },
        {
          'onlyAway': false,
          'quietHours': {'start': '23:15', 'end': '06:45'},
        },
        {'quietHours': null},
      ]);
    },
  );

  test('unknown POST result is checked by GET without resending', () async {
    var posts = 0;
    final h = Harness(
      access: _access(),
      handler: (request) async {
        if (request.method == 'POST') {
          posts++;
          // The host may have applied the policy before the connection failed.
          return response({'code': 'outcome_unknown'}, status: 504);
        }
        return response({
          'policy': {..._policy, 'enabled': false},
        });
      },
    );
    addTearDown(h.client.closeAndWait);
    await h.client.connect();
    await expectLater(
      h.client.updateNotificationPolicy(
        NotificationPolicyPatch(enabled: false),
      ),
      throwsA(apiError('outcome_unknown', outcome: 'unknown')),
    );
    expect((await h.client.notificationPolicy()).enabled, isFalse);
    expect(posts, 1);
  });

  test('malformed policy never becomes known settings', () async {
    final h = Harness(
      access: _access(),
      handler: (_) async => response({
        'policy': {
          ..._policy,
          'categories': {'approval': true},
        },
      }),
    );
    addTearDown(h.client.closeAndWait);
    await h.client.connect();
    await expectLater(
      h.client.notificationPolicy(),
      throwsA(apiError('invalid_response')),
    );
    await expectLater(
      h.client.updateNotificationPolicy(
        NotificationPolicyPatch(enabled: false),
      ),
      throwsA(apiError('invalid_response', outcome: 'unknown')),
    );
    for (final (start, end) in [('24:00', '08:00'), ('08:00', '08:00')]) {
      expect(
        () => NotificationQuietHours(start: start, end: end),
        throwsFormatException,
      );
    }
  });
}
