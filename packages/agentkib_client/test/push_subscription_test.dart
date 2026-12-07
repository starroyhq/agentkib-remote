import 'dart:convert';
import 'dart:io';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:test/test.dart';

import 'support.dart';

const _key = 'B6N8vBQgk8i3VdwbEOhstCY3StFqqFPtC9_AsrhtHHw';
const _device = '0123456789abcdef0123456789abcdef';

JsonMap _access(Object? push) => {
  ...fixture('access'),
  'status': 'approved',
  'push': ?push,
};

void main() {
  test('reads what the computer offers, and nothing it cannot read', () {
    expect(Access.fromJson(_access(null)).push, isNull);
    final offered = Access.fromJson(
      _access({'version': 1, 'subscribed': false}),
    ).push!;
    expect(
      (offered.subscribed, offered.alerts, offered.liveActivity),
      (false, false, false),
    );
    expect(offered.approvalActionsVersion, isNull);
    final subscribed = Access.fromJson(
      _access({
        'version': 1,
        'subscribed': true,
        'alerts': true,
        'liveActivity': false,
        'approvalActionsVersion': 1,
      }),
    ).push!;
    expect((subscribed.subscribed, subscribed.alerts), (true, true));
    expect(subscribed.approvalActionsVersion, 1);
    expect(
      Access.fromJson(
        _access({
          'version': 1,
          'subscribed': true,
          'approvalActionsVersion': '1',
        }),
      ).push?.approvalActionsVersion,
      isNull,
    );
    // A later version or a malformed value reads as not offered, never as an
    // invalid access.
    for (final push in [
      {'version': 2, 'subscribed': true},
      {'version': 1},
      'yes',
    ]) {
      final access = Access.fromJson(_access(push));
      expect(access.push, isNull);
      expect(access.status, 'approved');
    }
  });

  test('subscribes and unsubscribes with the choices it was given', () async {
    final sent = <(String, JsonMap)>[];
    final h = Harness(
      access: _access({'version': 1, 'subscribed': false}),
      handler: (request) async {
        sent.add((endpoint(request), requestBody(request)));
        return response({'subscribed': endpoint(request) == 'push/subscribe'});
      },
    );
    addTearDown(h.client.closeAndWait);
    await h.client.connect();
    await h.client.subscribePush(
      publicKey: _key,
      ref: _device,
      alerts: true,
      liveActivity: false,
    );
    await h.client.unsubscribePush();
    expect(sent.map((request) => request.$1), [
      'push/subscribe',
      'push/unsubscribe',
    ]);
    expect(sent.first.$2, {
      'publicKey': _key,
      'ref': _device,
      'alerts': true,
      'liveActivity': false,
    });
    expect(sent.last.$2, isEmpty);
    final before = h.requests.length;
    await expectLater(
      h.client.subscribePush(
        publicKey: 'short',
        ref: _device,
        alerts: true,
        liveActivity: true,
      ),
      throwsA(apiError('invalid_push_subscription', outcome: 'not-dispatched')),
    );
    expect(h.requests, hasLength(before));
  });

  test('opts in to lock-screen decisions only when requested', () async {
    final sent = <JsonMap>[];
    final h = Harness(
      access: _access({
        'version': 1,
        'subscribed': false,
        'approvalActionsVersion': 1,
      }),
      handler: (request) async {
        sent.add(requestBody(request));
        return response({'subscribed': true});
      },
    );
    addTearDown(h.client.closeAndWait);
    await h.client.connect();
    await h.client.subscribePush(
      publicKey: _key,
      ref: _device,
      alerts: true,
      liveActivity: false,
      approvalActions: true,
    );
    expect(sent.single['approvalActions'], 1);
  });

  test('matches the negotiated live activity subscription fixture', () async {
    final example = jsonObject(
      jsonDecode(
        File('fixtures/live-activity-envelopes.json').readAsStringSync(),
      ),
    );
    final offered = (example['access'] as JsonMap)['push'] as JsonMap;
    final fields = example['subscriptionFields'] as JsonMap;
    for (final (access, extensionReady, live, expected) in [
      (offered, true, true, fields),
      (offered, false, true, const <String, Object?>{}),
      (offered, true, false, const <String, Object?>{}),
      (
        {...offered}..remove('activityEnvelopeVersion'),
        true,
        true,
        const <String, Object?>{},
      ),
    ]) {
      final sent = <JsonMap>[];
      final h = Harness(
        access: _access(access),
        handler: (request) async {
          sent.add(requestBody(request));
          return response({'subscribed': true});
        },
      );
      addTearDown(h.client.closeAndWait);
      await h.client.connect();
      await h.client.subscribePush(
        publicKey: _key,
        ref: _device,
        alerts: true,
        liveActivity: live,
        activityDetailsV2: extensionReady,
      );
      expect(sent.single, {
        'publicKey': _key,
        'ref': _device,
        'alerts': true,
        'liveActivity': live,
        ...expected,
      });
    }
  });
}
