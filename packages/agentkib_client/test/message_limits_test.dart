import 'dart:async';
import 'dart:convert';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:test/test.dart';

import 'support.dart';

const _limitKey = 'messageTextLimitBytes';
final _maximum = AgentKibRemoteContract.sessionMessageLimits['bytes']!;
final _report = '简体中文' * 50000;

void main() {
  Access access(Object? limit, {String status = 'approved'}) => Access.fromJson(
    {...fixture('access'), 'status': status, _limitKey: limit},
  );

  test('only approved access unlocks the shared UTF-8 ceiling', () {
    expect(utf8.encode(_report).length, 600000);
    expect(validMessage(_report, access: access(null)), isFalse);
    expect(validMessage(_report, access: access('655360')), isFalse);
    expect(
      validMessage(_report, access: access(_maximum, status: 'pending')),
      isFalse,
    );
    expect(validMessage(_report, access: access(_maximum)), isTrue);
    expect(
      validMessage('中' * (_maximum ~/ 3), access: access(_maximum)),
      isTrue,
    );
    expect(
      validMessage('中' * (_maximum ~/ 3 + 1), access: access(_maximum * 2)),
      isFalse,
    );
    final legacy = AgentKibRemoteContract.sessionMessageLimits;
    expect(
      validMessage(
        'a' * (legacy['legacyCharacters']! + 1),
        access: access(_maximum),
        routeLimitBytes: legacy['legacyBytes'],
      ),
      isFalse,
    );
  });

  for (final (way, limit, route, allowed) in [
    ('old', null, null, false),
    (
      'legacy route',
      _maximum,
      AgentKibRemoteContract.sessionMessageLimits['legacyBytes'],
      false,
    ),
    ('new', _maximum, null, true),
  ]) {
    test(
      '$way host gates sends and queue additions without shortening',
      () async {
        final h = Harness(
          access: access(limit).json,
          live: {...fixture('live'), _limitKey: route},
        );
        addTearDown(h.client.close);
        final context = await h.ready();

        for (final (path, submit)
            in <(String, Future<ControlResult> Function())>[
              ('send', () => h.client.send(context, text: _report)),
              (
                'managed/action',
                () => h.client.sessionAction(
                  'queue-add',
                  context,
                  agent: 'claude-code',
                  parameters: {'text': _report},
                ),
              ),
            ]) {
          if (allowed) {
            expect((await submit()).accepted, isTrue);
            final request = h.requests.singleWhere((r) => endpoint(r) == path);
            expect(requestBody(request)['text'], _report);
          } else {
            await expectLater(
              submit(),
              throwsA(apiError('invalid_message', outcome: 'not-dispatched')),
            );
            expect(h.requests.where((r) => endpoint(r) == path), isEmpty);
          }
          expect(await h.client.pendingControls(), isEmpty);
        }
      },
    );
  }

  test('validates the first prompt before creating a session', () async {
    final h = Harness();
    addTearDown(h.client.close);
    await h.ready();
    Future<ControlResult> create() => h.client.managedAction(
      'create',
      agent: 'devin',
      workspaceId: 'w1',
      prompt: _report,
    );
    await expectLater(
      create(),
      throwsA(apiError('invalid_message', outcome: 'not-dispatched')),
    );
    expect(h.requests.where((r) => endpoint(r) == 'managed/create'), isEmpty);
    h.accessValue = access(_maximum).json;
    await h.client.access();
    expect((await create()).accepted, isTrue);
    expect(requestBody(h.requests.last)['prompt'], _report);
  });

  test('checks a changed limit before dispatching a saved request', () async {
    final store = _PendingWrite();
    final h = Harness(access: access(_maximum).json, pending: store);
    addTearDown(h.client.close);
    addTearDown(() {
      if (!store.release.isCompleted) store.release.complete();
    });
    final context = await h.ready();
    final sent = h.client.send(context, text: _report);
    final refusal = expectLater(
      sent,
      throwsA(apiError('invalid_message', outcome: 'not-dispatched')),
    );
    await store.written.future;
    h.accessValue = fixture('access');
    await h.client.access();
    store.release.complete();
    await refusal;
    expect(h.requests.where((r) => endpoint(r) == 'send'), isEmpty);
    expect(await h.client.pendingControls(), isEmpty);
  });
}

class _PendingWrite extends MemoryPendingControlStore {
  final written = Completer<void>(), release = Completer<void>();

  @override
  Future<void> write(String scope, List<PendingControl> pending) async {
    if (pending.isNotEmpty) {
      written.complete();
      await release.future;
    }
    await super.write(scope, pending);
  }
}
