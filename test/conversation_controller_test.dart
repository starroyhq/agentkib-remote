import 'dart:async';
import 'dart:io';
import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/conversations/conversation_controller.dart';
import 'package:agentkib_remote/conversations/photo_copies.dart';
import 'package:agentkib_remote/conversations/photo_uploads.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker/image_picker.dart';
import 'support/fakes.dart';

void main() {
  late HostRepository host;
  late ReviewClient client;
  late ConversationController controller;
  setUp(() async {
    host = HostRepository(
      MemorySecrets(),
      clientFactory: (connection, _, _) => client = ReviewClient(connection),
    );
    await host.connect('https://first.example.test');
    controller = ConversationController(host, testSession());
  });
  tearDown(() {
    controller.dispose();
    host.dispose();
  });
  test(
    'reading history alone does not enable controls before session-ready',
    () async {
      await controller.initialize();
      expect(controller.items.single.content, 'Hello');
      expect(controller.canSend, false);
      client.ready();
      await Future<void>.delayed(Duration.zero);
      expect(controller.canSend, true);
    },
  );
  test(
    'subscribes before slow baselines and keeps newer streamed reply and live state',
    () async {
      final history = Completer<ConversationEventPage>();
      final live = Completer<LiveState>();
      client.onEvents = (_) => history.future;
      client.onLive = () => live.future;
      final initializing = controller.initialize();
      await settle();
      expect(client.watches, 1);
      expect(client.eventReads, 1);
      client.state = LiveState.fromJson({
        ...idleLive(8).json,
        'status': 'running',
        'turnId': 'turn',
        'stopEnabled': true,
      });
      client.frame('snapshot', 0, {'live': client.state.json, 'items': []});
      client.frame('text-delta', 1, {
        'itemId': 'reply',
        'turnId': 'turn',
        'offset': 0,
        'text': 'Hello 😀',
        'ephemeral': true,
      });
      client.streamReady();
      await settle();
      expect(controller.items.single.content, 'Hello 😀');
      expect(controller.loading, true);
      expect(controller.connected, true);
      expect(controller.canControl, false);
      expect(controller.canUpload, false);
      history.complete(
        ConversationEventPage.fromJson({
          'events': [
            {
              'id': 'user',
              'kind': 'user-message',
              'content': 'Question',
              'turn_id': 'turn',
            },
            {
              'id': 'reply',
              'kind': 'agent-message',
              'content': 'Hello',
              'turn_id': 'turn',
              'message_phase': 'final_answer',
            },
          ],
        }),
      );
      live.complete(idleLive(1));
      await initializing;
      expect(controller.live!.revision, 8);
      expect(controller.live!.status, 'running');
      expect(controller.items.map((v) => v.id), ['user', 'reply']);
      expect(controller.items.last.content, 'Hello 😀');
      expect(controller.canControl, true);
      expect(controller.canStop, true);
      client.frame('item-upsert', 2, {
        'id': 'reply',
        'kind': 'agent-message',
        'turn_id': 'turn',
        'content': 'Hello 😀 finished',
        'message_phase': 'final_answer',
      });
      client.frame('state', 3, {
        ...idleLive(9).json,
        'turnId': 'turn',
        'streamText': '',
      });
      await settle();
      expect(controller.items.where((v) => v.id == 'reply'), hasLength(1));
      expect(controller.items.last.content, 'Hello 😀 finished');
      expect(controller.visibleStreamText, isEmpty);
      expect(controller.canSend, true);
    },
  );
  test('early stream readiness cannot bypass pending reconciliation', () async {
    final pending = Completer<List<PendingControl>>();
    client.onReconcile = () => pending.future;
    final initializing = controller.initialize();
    await settle();
    client.ready();
    await settle();
    expect(controller.connected, true);
    expect(controller.canSend, false);
    expect(controller.canUpload, false);
    await expectLater(
      controller.send('must not send'),
      throwsA(isA<ApiException>()),
    );
    expect(client.sends, 0);
    pending.complete([
      const PendingControl(
        requestId: 'unknown',
        kind: 'send',
        sessionId: 'session-test',
      ),
    ]);
    await initializing;
    expect(controller.pending.single.requestId, 'unknown');
    expect(controller.canSend, true);
    expect(client.reconciliations, 1);
  });
  test(
    'failed initial history retains streaming body without unlocking controls or hiding failure',
    () async {
      final history = Completer<ConversationEventPage>();
      client.onEvents = (_) => history.future;
      final initializing = controller.initialize();
      await settle();
      client.frame('snapshot', 0, {'live': idleLive().json, 'items': []});
      client.streamReady();
      client.frame('text-delta', 1, {
        'itemId': 'reply',
        'offset': 0,
        'text': 'Visible',
        'ephemeral': true,
      });
      await settle();
      history.completeError(const ApiException('history_unavailable'));
      await initializing;
      client.frame('text-delta', 2, {
        'itemId': 'reply',
        'offset': 7,
        'text': ' reply',
        'ephemeral': true,
      });
      await settle();
      expect(controller.items.single.content, 'Visible reply');
      expect((controller.error as ApiException).code, 'history_unavailable');
      expect(controller.loading, false);
      expect(controller.canControl, false);
      expect(client.sends, 0);
    },
  );
  test(
    'stream cache reset rejects initial page requested under old coverage',
    () async {
      final stale = Completer<ConversationEventPage>();
      var reads = 0;
      client.onEvents = (_) =>
          ++reads == 1 ? stale.future : Future.value(eventPage('fresh'));
      final initializing = controller.initialize();
      await settle();
      client.frame('snapshot', 0, {
        'live': idleLive().json,
        'items': [],
        'historyCacheEpoch': 'replacement',
        'replaceItems': true,
      });
      await settle();
      stale.complete(eventPage('must not return'));
      await initializing;
      expect(reads, 2);
      expect(controller.items.map((v) => v.content), ['fresh']);
    },
  );
  test('host switch clears content and rejects late history', () async {
    final delayed = Completer<ConversationEventPage>();
    client.onEvents = (_) => delayed.future;
    final flight = controller.initialize();
    await host.connect('https://second.example.test');
    delayed.complete(
      ConversationEventPage.fromJson({
        'events': [
          {'id': 'secret', 'content': 'Old host'},
        ],
      }),
    );
    await flight;
    expect(controller.items, isEmpty);
    expect(controller.valid, false);
    expect(controller.canSend, false);
  });
  test(
    'route recovery retains draft and reading position but gates controls and uploads',
    () async {
      await controller.initialize();
      client.ready();
      await settle();
      controller.updateDraft('保留这段草稿');
      controller.readingPosition.itemId = 'one';
      controller.readingPosition.followLatest = false;
      final generation = host.generation;
      client.route = ConnectionRouteState.recovering;
      host.synchronizeAccess();
      expect(controller.valid, true);
      expect(controller.canSend, false);
      expect(controller.canUpload, false);
      expect(
        controller.composerAvailability,
        ComposerAvailability.reconnecting,
      );
      expect(controller.draftText, '保留这段草稿');
      expect(controller.readingPosition.itemId, 'one');
      expect(controller.readingPosition.followLatest, false);
      client.route = ConnectionRouteState.lan;
      host.synchronizeAccess();
      expect(host.generation, generation);
      expect(controller.canSend, true);
      expect(controller.draftText, '保留这段草稿');
    },
  );
  test('unknown send is not auto-resent and keeps sending unlocked', () async {
    await controller.initialize();
    client.ready();
    await Future<void>.delayed(Duration.zero);
    client.onSend = () async {
      client.pending = [
        const PendingControl(
          requestId: 'uncertain-1',
          kind: 'send',
          sessionId: 'session-test',
        ),
      ];
      throw const ApiException('network_unknown', controlOutcome: 'unknown');
    };
    await expectLater(controller.send('once'), throwsA(isA<ApiException>()));
    expect(controller.pending, hasLength(1));
    expect(controller.hasUncertainSend, isTrue);
    expect(controller.canSend, true);
    expect(client.sends, 1);
  });
  test('simultaneous sends dispatch only once', () async {
    await controller.initialize();
    client.ready();
    await Future<void>.delayed(Duration.zero);
    final delayed = Completer<ControlResult>();
    client.onSend = () => delayed.future;
    final flight = controller.send('first');
    await expectLater(controller.send('second'), throwsA(isA<ApiException>()));
    delayed.complete(ControlResult.fromJson({'accepted': true}));
    await flight;
    expect(client.sends, 1);
  });
  test(
    'legacy host preserves readable history without probing control endpoints',
    () async {
      client.identity = Access.fromJson({
        ...approvedAccess().json,
        'protocolVersion': 1,
      });
      host.synchronizeAccess();
      await controller.initialize();
      expect(controller.items.single.content, 'Hello');
      expect(client.liveReads, 0);
      expect(controller.canSend, false);
      expect(controller.error, isNull);
    },
  );
  test('revocation clears projections and attachment references', () async {
    await controller.initialize();
    client.ready();
    await Future<void>.delayed(Duration.zero);
    client.identity = Access.fromJson({'status': 'ended'});
    host.synchronizeAccess();
    expect(controller.items, isEmpty);
    expect(controller.live, isNull);
    expect(controller.valid, false);
  });
  Future<void> ready() async {
    await controller.initialize();
    client.ready();
    await settle();
  }

  final managed = idleLive(533).merge({
    'runtimeBootId': 'test-runtime',
    'executionMode': 'claude-managed',
    'connectionGeneration': 1,
  });
  final follower = managed.merge({
    'revision': 57,
    'executionMode': 'claude-follower',
  });
  final reconnectedFollower = follower.merge({
    'revision': 58,
    'connectionGeneration': 2,
  });
  for (final (scenario, before, streamed, returned, expected)
      in <(String, LiveState, LiveState?, LiveState, LiveState)>[
        (
          'changed source without a stream update',
          managed,
          null,
          follower,
          follower,
        ),
        (
          'old managed source after a follower frame',
          managed,
          follower,
          managed.merge({'revision': 534}),
          follower,
        ),
        (
          'old follower connection after reconnection',
          follower,
          reconnectedFollower,
          follower,
          reconnectedFollower,
        ),
        (
          'older revision from the same source',
          managed,
          null,
          managed.merge({'revision': 532}),
          managed,
        ),
      ]) {
    test('control reply live snapshot: $scenario', () async {
      client.state = before;
      await controller.initialize();
      client.frame('snapshot', 0, {'live': before.json, 'items': []});
      client.streamReady();
      await settle();

      final reply = Completer<ControlResult>();
      final operation = controller.run((context) {
        expect(context.expectedRevision, before.revision);
        return reply.future;
      });
      if (streamed != null) {
        client.frame('snapshot', 1, {'live': streamed.json, 'items': []});
        await settle();
        expect(controller.live?.json, streamed.json);
      }
      reply.complete(
        ControlResult.fromJson({'accepted': true, 'live': returned.json}),
      );

      expect((await operation).accepted, isTrue);
      expect(controller.live?.json, expected.json);
    });
  }

  for (final version in [null, 1]) {
    test(
      'a visible reply to another device does not enable running send: $version',
      () async {
        controller.dispose();
        client.identity = Access.fromJson({
          ...approvedAccess().json,
          'sendAdmissionVersion': 1,
        });
        host.synchronizeAccess();
        client.state = LiveState.fromJson({
          ...idleLive(10).json,
          'sendAdmissionVersion': ?version,
          'executionMode': 'claude-managed',
          'runtimeBootId': 'runtime-test',
          'status': 'running',
          'turnId': 'other-device-turn',
          'sendEnabled': false,
        });
        client.page = ConversationEventPage.fromJson({
          'events': [
            {
              'id': 'other-reply',
              'kind': 'agent-message',
              'turn_id': 'other-device-turn',
              'content': 'Reply to the other device',
            },
          ],
        });
        controller = ConversationController(
          host,
          testSession(agent: 'claude-code'),
        );
        await ready();
        const text = 'Continue';
        controller.updateDraft(text);
        expect(controller.canSend, isFalse);
        await expectLater(controller.send(text), throwsA(isA<ApiException>()));
        expect(client.admissionSends, isEmpty);
        expect(client.sends, 0);
        expect(controller.draftText, text);
      },
    );
  }

  for (final refreshResult in ['fresh', 'failure', 'streamed']) {
    test(
      'a refused send refreshes live without replay: $refreshResult',
      () async {
        controller.dispose();
        client.identity = Access.fromJson({
          ...approvedAccess().json,
          'sendAdmissionVersion': 1,
        });
        host.synchronizeAccess();
        client.state = idleLive(
          13,
        ).merge({'sendAdmissionVersion': 1, 'executionMode': 'claude-managed'});
        controller = ConversationController(
          host,
          testSession(agent: 'claude-code'),
        );
        await ready();
        client.frame('snapshot', 0, {'live': client.state.json, 'items': []});
        await settle();

        const text = 'Keep this draft';
        const refusal = ApiException(
          'stale_state',
          statusCode: 409,
          controlOutcome: 'not-dispatched',
          reason: 'send-admission-revision-unavailable',
        );
        final refresh = Completer<LiveState>();
        var reads = 0;
        client.onLive = () {
          reads++;
          return refresh.future;
        };
        client.onAdmission = (_, _) async => throw refusal;
        controller.updateDraft(text);
        final rejected = expectLater(
          controller.send(text),
          throwsA(same(refusal)),
        );
        await settle();
        expect(reads, 1);
        expect(controller.acting, isTrue);
        final first = client.admissionSends.single;
        expect(first.expectedRevision, 13);

        final fresh = client.state.merge({'revision': 533});
        if (refreshResult == 'failure') {
          refresh.completeError(TimeoutException('Live read timed out'));
        } else {
          if (refreshResult == 'streamed') {
            final streamed = fresh.merge({'revision': 534});
            client.frame('snapshot', 1, {'live': streamed.json, 'items': []});
            await settle();
            expect(controller.live!.revision, 534);
          }
          refresh.complete(fresh);
        }
        await rejected;
        expect(controller.draftText, text);
        expect(controller.lastSendNotDispatched, isTrue);
        expect(controller.trackedUncertainSendRequestIds, isEmpty);
        expect(client.receiptReads, isEmpty);
        expect(client.admissionSends, hasLength(1));

        if (refreshResult != 'failure') {
          // An unrelated stream frame still carries its previous live state.
          client.frame('invalidate', refreshResult == 'fresh' ? 1 : 2, {
            'domains': ['queue'],
          });
          await settle();
          client.onAdmission = (_, _) async =>
              ControlResult.fromJson({'accepted': true});
          expect((await controller.send(text)).accepted, isTrue);
          expect(client.admissionSends, hasLength(2));
          final retry = client.admissionSends.last;
          expect(retry.expectedRevision, refreshResult == 'fresh' ? 533 : 534);
          expect(retry.requestId, isNot(first.requestId));
          expect(reads, 1);
        }
      },
    );
  }

  for (final afterRefusal in [true, false]) {
    for (final (scenario, sourceChange) in const <(String, JsonMap)>[
      ('same source', {}),
      ('new runtime boot', {'runtimeBootId': 'new-runtime'}),
      ('terminal follower', {'executionMode': 'claude-follower'}),
      ('new connection generation', {'connectionGeneration': 2}),
    ]) {
      final refresh = afterRefusal ? 'Send refusal' : 'Control refresh';
      test(
        '$refresh orders revisions within a source only: $scenario',
        () async {
          controller.dispose();
          client.identity = Access.fromJson({
            ...approvedAccess().json,
            'sendAdmissionVersion': 1,
          });
          host.synchronizeAccess();
          final before = idleLive(533).merge({
            'sendAdmissionVersion': 1,
            'executionMode': 'claude-managed',
            'runtimeBootId': 'runtime',
            'connectionGeneration': 1,
          });
          client.state = before;
          controller = ConversationController(
            host,
            testSession(agent: 'claude-code'),
          );
          await ready();

          final readsBefore = client.liveReads;
          final next = before.merge({'revision': 57, ...sourceChange});
          client.state = next;
          if (afterRefusal) {
            const refusal = ApiException(
              'stale_state',
              statusCode: 409,
              controlOutcome: 'not-dispatched',
              reason: 'send-admission-revision-unavailable',
            );
            client.onAdmission = (_, _) async => throw refusal;
            const draft = 'Keep this draft';
            controller.updateDraft(draft);
            await expectLater(controller.send(draft), throwsA(same(refusal)));
            expect(client.admissionSends.single.expectedRevision, 533);
          } else {
            await controller.reconcile();
          }

          expect(client.liveReads, readsBefore + 1);
          expect(
            controller.live?.json,
            (sourceChange.isEmpty ? before : next).json,
          );
        },
      );
    }
  }

  for (final (scenario, refusal) in const [
    (
      'no confirmed outcome',
      ApiException(
        'stale_state',
        statusCode: 409,
        reason: 'send-admission-revision-unavailable',
      ),
    ),
    (
      'a different refusal reason',
      ApiException(
        'stale_state',
        statusCode: 409,
        controlOutcome: 'not-dispatched',
        reason: 'turn-interleaved',
      ),
    ),
  ]) {
    test('a send with $scenario does not refresh live', () async {
      controller.dispose();
      client.identity = Access.fromJson({
        ...approvedAccess().json,
        'sendAdmissionVersion': 1,
      });
      host.synchronizeAccess();
      client.state = idleLive(
        13,
      ).merge({'sendAdmissionVersion': 1, 'executionMode': 'claude-managed'});
      controller = ConversationController(
        host,
        testSession(agent: 'claude-code'),
      );
      await ready();

      var reads = 0;
      client.onLive = () async {
        reads++;
        return client.state;
      };
      client.onAdmission = (_, _) async => throw refusal;
      const text = 'Keep this draft';
      controller.updateDraft(text);
      await expectLater(controller.send(text), throwsA(same(refusal)));

      expect(reads, 0);
      expect(client.admissionSends, hasLength(1));
    });
  }

  test(
    'unknown retry receipt leaves the composer free for a new message',
    () async {
      controller.dispose();
      client.identity = Access.fromJson({
        ...approvedAccess().json,
        'sendAdmissionVersion': 1,
      });
      host.synchronizeAccess();
      client.state = LiveState.fromJson({
        ...idleLive(10).json,
        'sendAdmissionVersion': 1,
        'executionMode': 'claude-managed',
      });
      controller = ConversationController(
        host,
        testSession(agent: 'claude-code'),
      );
      await ready();
      const text = 'Continue';
      const retryId = '00000000-0000-4000-8000-000000000099';
      client.onAdmission = (context, retry) async {
        final previewId = controller.displayItems.last.id;
        retry(retryId);
        expect(controller.displayItems.last.id, previewId);
        throw const ApiException(
          'network_unknown',
          controlOutcome: 'unknown',
          requestId: retryId,
        );
      };
      controller.updateDraft(text);
      await expectLater(controller.send(text), throwsA(isA<ApiException>()));
      expect(controller.trackedUncertainSendRequestIds, [retryId]);
      expect(
        controller.messageReceiptDeadline(controller.displayItems.last),
        isNotNull,
      );
      final firstId = client.admissionSends.single.requestId;

      // A stale invocation does not count as a new editor submission.
      await expectLater(controller.send(text), throwsA(isA<ApiException>()));
      expect(client.admissionSends, hasLength(1));

      // An explicit new submission may happen even with identical text.
      controller.updateDraft(text);
      expect(controller.canSubmitDraft('send'), isTrue);
      client.onAdmission = (_, _) async =>
          ControlResult.fromJson({'accepted': true});
      await controller.send(text);
      expect(client.admissionSends, hasLength(2));
      final secondId = client.admissionSends.last.requestId;
      expect(secondId, isNot(anyOf(firstId, retryId)));
      expect(controller.trackedUncertainSendRequestIds, [retryId]);
      final bubbles = controller.displayItems.where(
        (item) => item.content == text,
      );
      expect(bubbles, hasLength(2));
      expect(
        bubbles.where(
          (item) => controller.messageReceiptDeadline(item) != null,
        ),
        hasLength(1),
      );
      client.disconnect();
      await settle();
      client.ready();
      await settle();
      await settle();
      expect(client.receiptReads, isNotEmpty);
      expect(client.receiptReads, everyElement(retryId));
      expect(client.admissionSends, hasLength(2));
    },
  );

  for (final changedAttachment in [false, true]) {
    test(
      'only changed draft content can submit past an unknown send (attachment: $changedAttachment)',
      () async {
        controller.dispose();
        controller = _IndependentlyWritableConversation(host, testSession());
        await ready();
        const original = 'First submitted draft';
        controller.updateDraft(original);
        client.onSend = () async => throw const ApiException(
          'network_unknown',
          controlOutcome: 'unknown',
          requestId: 'original-request',
        );
        await expectLater(
          controller.send(original),
          throwsA(isA<ApiException>()),
        );

        expect(controller.canSend, isTrue);
        expect(controller.canSubmitDraft('send'), isFalse);
        await expectLater(
          controller.send(original),
          throwsA(isA<ApiException>()),
        );
        expect(client.sends, 1);

        if (changedAttachment) {
          controller.attachments = [uploaded()];
        } else {
          controller.updateDraft('Independent follow-up');
          // Checking a stale button press uses its actual text, not the editor.
          await expectLater(
            controller.send(original),
            throwsA(isA<ApiException>()),
          );
          expect(client.sends, 1);
        }
        expect(controller.canSubmitDraft('send'), isTrue);
        client.onSend = null;
        expect((await controller.send(controller.draftText)).accepted, isTrue);
        expect(client.sends, 2);
      },
    );
  }

  test(
    'receipt for the original send preserves a changed attachment draft',
    () async {
      await ready();
      const original = 'Keep text with a different attachment';
      controller.updateDraft(original);
      client.onSend = () async => throw const ApiException(
        'network_unknown',
        controlOutcome: 'unknown',
        requestId: 'original-request',
      );
      await expectLater(
        controller.send(original),
        throwsA(isA<ApiException>()),
      );
      controller.updateDraft(original);
      controller.attachments = client.visibleAttachments = [uploaded()];
      client.receiptValue = ControlReceipt.fromJson({
        'found': true,
        'requestId': 'original-request',
        'sessionId': 'session-test',
        'operation': 'send',
        'status': 'accepted',
      });
      await controller.reconcile();

      expect(controller.draftText, original);
      expect(controller.acknowledgedDraft, isNull);
      expect(controller.attachments.single.id, 'upload');
      expect(controller.canSubmitDraft('send'), isTrue);
      expect(client.sends, 1);
    },
  );
  for (final (outcome, nextScope, attempts) in [
    ('not-dispatched', 'scope', 2),
    ('not-dispatched', 'different-scope', 1),
    ('unknown', 'scope', 1),
  ]) {
    test(
      'queue append checks scope before stale retry: $outcome / $nextScope',
      () async {
        client.identity = Access.fromJson({
          ...client.identity!.json,
          'device': {...client.identity!.device!.json, 'advancedControl': true},
        });
        await host.refresh();
        client.queueAppend = true;
        client.state = idleLive().merge({
          'status': 'running',
          'runtimeBootId': 'runtime',
          'connectionGeneration': 2,
          'executionMode': 'codex-managed',
          'queueAppendScope': 'scope',
        });
        await ready();
        final revisions = <int>[];
        client.onQueueAppend = (context) async {
          revisions.add(context.expectedRevision);
          if (revisions.length == 1) {
            client.state = client.state.merge({
              'revision': 2,
              'queueAppendScope': nextScope,
            });
            throw ApiException(
              'stale_state',
              controlOutcome: outcome,
              requestId: 'append',
            );
          }
          return ControlResult.fromJson({'accepted': true});
        };
        final result = controller.submitDraft('queue-add', 'Queue this once');
        if (attempts == 2) {
          expect((await result).accepted, isTrue);
          expect(revisions, [1, 2]);
        } else {
          await expectLater(result, throwsA(isA<ApiException>()));
          expect(revisions, [1]);
        }
      },
    );
  }

  Future<void> openRelay() async {
    controller.dispose();
    await host.connect('https://${'a' * 32}.control.remote.agentkib.com');
    client.relaySnapshotAllowed = true;
    controller = ConversationController(host, testSession());
    await controller.initialize();
  }

  test('only Send uses the relay snapshot until the stream is ready', () async {
    await openRelay();
    expect(controller.connected, isFalse);
    expect(controller.canSend, isTrue);
    expect(controller.canControl, isFalse);
    expect(controller.canStop, isFalse);
    expect(controller.canSubmitDraft('queue-add'), isFalse);
    final result = await controller.send('Send using the fresh snapshot');
    expect(result.accepted, isTrue);
    expect(client.relaySends, ['Send using the fresh snapshot']);
    expect(client.sends, 0);

    client.ready();
    await settle();
    expect(controller.canSendViaRelaySnapshot, isFalse);
    await controller.send('Send with live state');
    expect(client.relaySends, hasLength(1));
    expect(client.sends, 1);
  });

  test(
    'relay fallback never resends an unknown write while checking receipts',
    () async {
      await openRelay();
      const requestId = 'relay-send-1';
      const draft = 'Do this once';
      controller.updateDraft(draft);
      client.onRelaySend = () async {
        client.pending = [
          const PendingControl(
            requestId: requestId,
            kind: 'send',
            sessionId: 'session-test',
          ),
        ];
        throw const ApiException(
          'network_unknown',
          controlOutcome: 'unknown',
          requestId: requestId,
        );
      };
      await expectLater(controller.send(draft), throwsA(isA<ApiException>()));
      await settle();
      expect(controller.hasUncertainSend, isTrue);
      expect(controller.canSend, isTrue);
      expect(controller.draftText, isEmpty);
      expect(controller.displayItems.last.content, draft);

      client.receiptValue = ControlReceipt.fromJson({
        'found': true,
        'requestId': requestId,
        'sessionId': 'session-test',
        'operation': 'send',
        'status': 'accepted',
      });
      client.onReconcile = () async => client.pending = [];
      client.ready();
      await settle();
      await settle();
      expect(controller.hasUncertainSend, isFalse);
      expect(controller.draftText, isEmpty);
      expect(client.relaySends, [draft]);
      expect(client.sends, 0);
    },
  );

  test('failed relay preflight preserves an editable draft', () async {
    await openRelay();
    controller.updateDraft('Preserve this message');
    client.onRelaySend = () async => throw const ApiException(
      'control_not_ready',
      controlOutcome: 'not-dispatched',
    );
    await expectLater(
      controller.send(controller.draftText),
      throwsA(isA<ApiException>()),
    );
    expect(controller.relaySendFailure?.code, 'control_not_ready');
    expect(controller.hasUncertainSend, isFalse);
    expect(controller.draftText, 'Preserve this message');
    expect(client.sends, 0);
  });

  for (final receiptStatus in ['accepted', 'not-dispatched']) {
    test(
      'reconnect checks a $receiptStatus receipt without resending',
      () async {
        await ready();
        const requestId = 'lost-send-response';
        const draft = 'Keep this until the receipt settles';
        controller.updateDraft(draft);
        final response = Completer<ControlResult>();
        client.onSend = () => response.future;
        final submitted = expectLater(
          controller.send(draft),
          throwsA(isA<ApiException>()),
        );
        await settle();
        expect(client.sends, 1);
        final initialReconciliations = client.reconciliations;
        final initialEvents = client.eventReads;
        client.disconnect();
        await settle();
        expect(controller.connectionRestoring, isTrue);
        client.ready();
        client.ready();
        await settle();
        // Recovery can beat the failed POST response. Keep the receipt read
        // queued until submitDraft has captured the original request ID.
        expect(client.receiptReads, isEmpty);
        client.pending = [
          const PendingControl(
            requestId: requestId,
            kind: 'send',
            sessionId: 'session-test',
          ),
        ];
        client.receiptValue = ControlReceipt.fromJson({
          'found': true,
          'requestId': requestId,
          'sessionId': 'session-test',
          'operation': 'send',
          'status': receiptStatus,
        });
        client.onReconcile = () async => client.pending = [];
        response.completeError(
          const ApiException(
            'outcome_unknown',
            controlOutcome: 'unknown',
            requestId: requestId,
          ),
        );
        await submitted;
        await settle();
        await settle();

        expect(client.receiptReads, [requestId]);
        expect(client.reconciliations, initialReconciliations + 1);
        expect(client.eventReads, initialEvents + 1);
        expect(controller.pending, isEmpty);
        expect(controller.hasUncertainSend, isFalse);
        expect(controller.canSend, isTrue);
        expect(controller.draftText, receiptStatus == 'accepted' ? '' : draft);
        expect(
          controller.draftAcknowledgement,
          receiptStatus == 'accepted' ? 1 : 0,
        );
        expect(client.sends, 1);
      },
    );
  }

  test('retry reads history even while the live stream is healthy', () async {
    client.page = ConversationEventPage.fromJson({
      'events': [
        {'id': 'cached', 'kind': 'agent-message', 'content': 'Cached'},
      ],
      'warnings': ['dsh-history-unavailable'],
    });
    await ready();
    expect(controller.connected, isTrue);
    expect(controller.historyWarnings, ['dsh-history-unavailable']);
    client.page = eventPage('Recovered');
    await controller.resume();
    expect(client.eventReads, 2);
    expect(controller.historyWarnings, isEmpty);
    expect(controller.items.last.content, 'Recovered');
  });

  test('refocus attachment recheck preserves a separate draft error', () async {
    await ready();
    controller.attachments = client.visibleAttachments = [uploaded()];
    final other = StateError('separate draft error');
    controller.recordDraftFailure(other);
    client.failNextAccess = true;
    await controller.resume(fromLifecycle: true);
    expect(controller.error, same(other));
    await host.refresh(background: true);
    await settle();
    await settle();
    expect(controller.attachments.single.id, 'upload');
    expect(controller.error, same(other));
    expect(client.sends, 0);
  });

  for (final failAccess in [false, true]) {
    test(
      'brief refocus reconciles after the first receipt read (503: $failAccess)',
      () async {
        await ready();
        const id = 'pending-on-refocus';
        client.onSend = () async => throw const ApiException(
          'network_unknown',
          controlOutcome: 'unknown',
          requestId: id,
        );
        await expectLater(
          controller.send('once'),
          throwsA(isA<ApiException>()),
        );
        controller.updateDraft('another draft');
        // Drain the send's own not-found check before making the result visible.
        await settle();
        await settle();
        expect(client.receiptReads, [id]);
        expect(controller.hasUncertainSend, isTrue);
        client.receiptValue = ControlReceipt.fromJson({
          'found': true,
          'requestId': id,
          'sessionId': 'session-test',
          'operation': 'send',
          'status': 'accepted',
        });
        if (failAccess) {
          client.failNextAccess = true;
          await controller.resume(fromLifecycle: true);
          expect(client.receiptReads, [id]);
          expect(controller.hasUncertainSend, isTrue);
          await host.refresh(background: true);
        } else {
          await controller.resume(fromLifecycle: true);
        }
        await settle();
        await settle();
        expect(client.receiptReads, [id, id]);
        expect(client.watches, 1);
        expect(client.eventReads, 1);
        expect(client.sends, 1);
        expect(controller.hasUncertainSend, isFalse);
        expect(controller.draftText, 'another draft');
      },
    );
  }

  test('reconnect keeps a missing or foreign receipt unresolved', () async {
    await ready();
    const requestId = 'uncertain-send';
    const draft = 'Pending answer';
    controller.updateDraft(draft);
    client.onSend = () async => throw const ApiException(
      'network_unknown',
      controlOutcome: 'unknown',
      requestId: requestId,
    );
    await expectLater(controller.send(draft), throwsA(isA<ApiException>()));
    for (final receipt in [
      {'found': false},
      {
        'found': true,
        'requestId': requestId,
        'sessionId': 'another-session',
        'operation': 'send',
        'status': 'accepted',
      },
    ]) {
      client.receiptValue = ControlReceipt.fromJson(receipt);
      client.disconnect();
      await settle();
      client.ready();
      await settle();
      await settle();
      expect(controller.hasUncertainSend, isTrue);
      expect(controller.canSend, isTrue);
      expect(controller.draftText, isEmpty);
      expect(controller.displayItems.last.content, draft);
    }
    expect(client.receiptReads, [requestId, requestId]);
    expect(client.sends, 1);
  });

  test(
    'a definite legacy receipt restores an unanswered question once',
    () async {
      final question = UserQuestionRequest.fromJson({
        'requestId': 'question-1',
        'turnId': 'turn',
        'supported': true,
        'method': 'item/tool/requestUserInput',
        'questions': [
          {
            'id': 'target',
            'question': 'Choose a target',
            'options': [
              {'label': 'iOS'},
            ],
          },
        ],
      });
      client.state = LiveState.fromJson({
        ...idleLive().json,
        'questions': [question.json],
      });
      await ready();
      const receiptId = 'prepared-only';
      client.answerFailure = const ApiException(
        'outcome_unknown',
        controlOutcome: 'unknown',
        requestId: receiptId,
      );
      client.receiptValue = ControlReceipt.fromJson({
        'found': true,
        'requestId': receiptId,
        'status': 'not-dispatched',
        'recovery': 'legacy-prepared',
        'completionObserved': false,
      });
      await expectLater(
        controller.answer(question, {
          'target': ['iOS'],
        }),
        throwsA(isA<ApiException>()),
      );
      expect(controller.questionChecking(question), isTrue);
      await settle();
      await settle();
      expect(client.receiptReads, [receiptId]);
      expect(controller.questionCurrent(question), isTrue);
      expect(controller.questionResolved(question), isFalse);
      expect(client.answerCalls, 1);
    },
  );

  test('recovery accepts a lower revision from a new runtime boot', () async {
    client.state = LiveState.fromJson({
      ...idleLive(9).json,
      'runtimeBootId': 'old-runtime',
    });
    await ready();
    client.disconnect();
    await settle();
    client.ready();
    client.onLive = () async => LiveState.fromJson({
      ...idleLive(1).json,
      'runtimeBootId': 'new-runtime',
    });
    await settle();
    await settle();
    expect(controller.live?.revision, 1);
    expect(controller.live?.json['runtimeBootId'], 'new-runtime');
  });

  testWidgets('recovery churn folds repeated reads into one trailing refresh', (
    tester,
  ) async {
    try {
      await controller.initialize();
      client.ready();
      await tester.pump();
      expect(
        (client.eventReads, client.capabilityReads, client.liveReads),
        (1, 1, 1),
      );
      for (var repeat = 0; repeat < 7; repeat++) {
        client.disconnect();
        await tester.pump(const Duration(seconds: 1));
        client.ready();
        await tester.pump(const Duration(seconds: 1));
      }
      expect(
        (client.eventReads, client.capabilityReads, client.liveReads),
        (2, 2, 2),
      );
      client.onEvents = (_) async => eventPage('Latest after recovery');
      await tester.pump(const Duration(seconds: 3));
      expect(
        (client.eventReads, client.capabilityReads, client.liveReads),
        (3, 3, 3),
      );
      expect(
        controller.items.map((item) => item.content),
        contains('Latest after recovery'),
      );

      // A real control notification and an explicitly requested history read
      // still run while a recovery-only read would be delayed.
      client.controlChanged();
      await tester.pump(Duration.zero);
      expect(
        (client.eventReads, client.capabilityReads, client.liveReads),
        (3, 4, 4),
      );
      expect(await controller.readLatestForReceipt(), isNotNull);
      expect(client.eventReads, 4);
      await tester.pump(const Duration(seconds: 15));
      expect(
        (client.eventReads, client.capabilityReads, client.liveReads),
        (4, 4, 4),
      );
      expect(client.sends, 0);
    } finally {
      controller.dispose();
    }
  });

  testWidgets(
    'a host backoff defers recovery reads and suspension cancels them',
    (tester) async {
      try {
        await controller.initialize();
        client.ready();
        await tester.pump();
        client.requestBackoff = const Duration(seconds: 4);
        client.disconnect();
        client.ready();
        await tester.pump(const Duration(seconds: 2));
        expect(
          (client.eventReads, client.capabilityReads, client.liveReads),
          (1, 1, 1),
        );
        client.requestBackoff = Duration.zero;
        await tester.pump(const Duration(seconds: 3));
        expect(
          (client.eventReads, client.capabilityReads, client.liveReads),
          (2, 2, 2),
        );
        client.disconnect();
        client.ready();
        await tester.pump();
        controller.suspend();
        await tester.pump(const Duration(seconds: 30));
        expect(
          (client.eventReads, client.capabilityReads, client.liveReads),
          (2, 2, 2),
        );
        expect(client.sends, 0);
      } finally {
        controller.dispose();
      }
    },
  );

  testWidgets(
    'an unsettled send checks its receipt promptly without a state reload',
    (tester) async {
      try {
        await controller.initialize();
        client.ready();
        await tester.pump();
        client.disconnect();
        client.ready();
        await tester.pump(Duration.zero);
        expect(client.liveReads, 2);

        const id = 'new-uncertain-send';
        final response = Completer<ControlResult>();
        client.onSend = () => response.future;
        final send = expectLater(
          controller.send('one write'),
          throwsA(isA<ApiException>()),
        );
        await tester.pump();
        client.disconnect();
        await tester.pump();
        response.completeError(
          const ApiException(
            'outcome_unknown',
            controlOutcome: 'unknown',
            requestId: id,
          ),
        );
        await send;
        expect(client.receiptReads, isEmpty);
        final stateReads = (
          client.eventReads,
          client.capabilityReads,
          client.liveReads,
        );
        client.ready();
        await tester.pump(Duration.zero);
        expect(client.receiptReads, [id]);
        expect(controller.hasUncertainSend, isTrue);
        client.disconnect();
        client.ready();
        await tester.pump(const Duration(seconds: 2));
        expect(client.receiptReads, [id, id]);
        expect((
          client.eventReads,
          client.capabilityReads,
          client.liveReads,
        ), stateReads);
        expect(client.sends, 1);
      } finally {
        controller.dispose();
      }
    },
  );

  test(
    'a recovered read failure reloads history without checking a mutation',
    () async {
      client.onEvents = (_) async => throw const ApiException('request_failed');
      await controller.initialize();
      expect(controller.error, isA<ApiException>());
      expect(controller.pending, isEmpty);
      client.onEvents = (_) async => eventPage('Restored transcript');
      client.ready();
      await settle();
      await settle();
      expect(controller.items.single.content, 'Restored transcript');
      expect(controller.error, isNull);
      expect(controller.canSend, isTrue);
      expect(client.receiptReads, isEmpty);
      expect(client.sends, 0);
    },
  );

  test('a ready stream also refreshes a late failed initial read', () async {
    final reading = Completer<ConversationEventPage>();
    client.onEvents = (_) => reading.future;
    final loading = controller.initialize();
    await settle();
    client.ready();
    await settle();
    reading.completeError(const ApiException('request_failed'));
    await loading;
    client.onEvents = (_) async => eventPage('Fresh after initial failure');
    await settle();
    await settle();
    expect(controller.items.single.content, 'Fresh after initial failure');
    expect(controller.canSend, isTrue);
    expect(client.receiptReads, isEmpty);
    expect(client.sends, 0);
  });

  test(
    'authorization loss permanently ends the page despite same identity reapproval',
    () async {
      await ready();
      client.identity = Access.fromJson({'status': 'ended'});
      host.synchronizeAccess();
      client.identity = approvedAccess();
      host.synchronizeAccess();
      await controller.initialize();
      client.ready();
      await settle();
      expect(controller.valid, false);
      expect(controller.items, isEmpty);
      expect(controller.canSend, false);
    },
  );
  for (final change in ['device', 'boot']) {
    test('same connection $change replacement cannot reuse old page', () async {
      await ready();
      final generation = host.generation;
      client.identity = change == 'device'
          ? approvedAccess('replacement')
          : Access.fromJson({...approvedAccess().json, 'bootId': 'restarted'});
      host.synchronizeAccess();
      expect(host.generation, generation);
      expect(controller.valid, false);
      expect(controller.items, isEmpty);
    });
  }
  test(
    'late live initialization cannot replace the resumed snapshot',
    () async {
      final delayed = Completer<LiveState>();
      client.onLive = () => delayed.future;
      final first = controller.initialize();
      await settle();
      controller.suspend();
      client.state = idleLive(9);
      client.onLive = () async => idleLive(9);
      await controller.initialize();
      client.ready();
      await settle();
      delayed.complete(idleLive(1));
      await first;
      expect(controller.live!.revision, 9);
      expect(controller.loading, false);
      expect(controller.canSend, true);
    },
  );
  test(
    'pending write for another session does not block this session',
    () async {
      client.pending = [
        const PendingControl(
          requestId: 'other',
          kind: 'send',
          sessionId: 'other-session',
        ),
      ];
      await ready();
      expect(controller.canSend, true);
      expect(controller.pending, isEmpty);
    },
  );
  test(
    'accepted receipt consumes original draft once, without another dispatch',
    () async {
      await ready();
      client.onSend = () async {
        client.pending = [
          const PendingControl(
            requestId: 'unknown',
            kind: 'send',
            sessionId: 'session-test',
          ),
        ];
        throw const ApiException(
          'network_unknown',
          controlOutcome: 'unknown',
          requestId: 'unknown',
        );
      };
      await expectLater(
        controller.send('original'),
        throwsA(isA<ApiException>()),
      );
      expect(controller.hasUncertainSend, true);
      client.receiptValue = ControlReceipt.fromJson({
        'found': true,
        'requestId': 'unknown',
        'sessionId': 'session-test',
        'operation': 'send',
        'status': 'accepted',
      });
      client.pending = [];
      await controller.reconcile();
      expect(controller.draftAcknowledgement, 1);
      expect(controller.acknowledgedDraft, 'original');
      expect(controller.hasUncertainSend, false);
      expect(controller.canSend, true);
      expect(client.sends, 1);
      await controller.reconcile();
      expect(controller.draftAcknowledgement, 1);
    },
  );
  test(
    'mismatched receipt cannot unlock uncertain draft after pending is cleared elsewhere',
    () async {
      await ready();
      client.onSend = () async => throw const ApiException(
        'network_unknown',
        controlOutcome: 'unknown',
        requestId: 'unknown',
      );
      await expectLater(
        controller.send('original'),
        throwsA(isA<ApiException>()),
      );
      client.receiptValue = ControlReceipt.fromJson({
        'found': true,
        'requestId': 'unknown',
        'sessionId': 'other',
        'operation': 'send',
        'status': 'accepted',
      });
      await controller.reconcile();
      expect(controller.hasUncertainSend, true);
      expect(controller.canSend, true);
      expect(controller.draftAcknowledgement, 0);
    },
  );
  test(
    'stream text is hidden after native reply for same turn and while idle',
    () async {
      await ready();
      controller.live = LiveState.fromJson({
        ...idleLive().json,
        'status': 'running',
        'turnId': 'turn',
      });
      controller.streamText = 'partial';
      expect(controller.visibleStreamText, 'partial');
      controller.history.mergePage(eventPage('persisted', turn: 'turn'));
      expect(controller.visibleStreamText, isEmpty);
      controller.history.clear();
      controller.live = idleLive();
      expect(controller.visibleStreamText, isEmpty);
    },
  );
  test(
    'block projection leaves managed activity out of the transcript',
    () async {
      await ready();
      controller.live = LiveState.fromJson({
        ...idleLive().json,
        'status': 'running',
        'executionMode': 'claude-managed',
        'turnId': 'turn',
        'blockIdentityProjection': true,
      });
      controller.streamText = 'preview without transcript evidence';
      expect(controller.visibleStreamText, isEmpty);
      expect(controller.live?.status, 'running');

      controller.live = LiveState.fromJson({
        ...idleLive().json,
        'status': 'running',
        'executionMode': 'claude-follower',
        'turnId': 'turn',
        'blockIdentityProjection': true,
      });
      expect(
        controller.visibleStreamText,
        'preview without transcript evidence',
      );
    },
  );
  test(
    'concurrent history invalidations discard old page and fetch latest',
    () async {
      await ready();
      final old = Completer<ConversationEventPage>();
      var reads = 0;
      client.onEvents = (_) async =>
          ++reads == 1 ? old.future : eventPage('latest');
      client.invalidate(1);
      await settle();
      client.invalidate(2);
      await settle();
      old.complete(eventPage('stale'));
      await settle();
      await settle();
      expect(controller.items.map((item) => item.content), contains('latest'));
      expect(
        controller.items.map((item) => item.content),
        isNot(contains('stale')),
      );
      expect(reads, 2);
    },
  );
  test('an idle transcript generation change reloads history once', () async {
    const original = 'aaaaaaaaaaaaaaaaaaaaaa';
    const replacement = 'bbbbbbbbbbbbbbbbbbbbbb';
    JsonMap reply(String id) => {
      'id': id,
      'kind': 'agent-message',
      'content': id,
      'turn_id': '$id-turn',
    };
    ConversationEventPage page(String source, String id) =>
        ConversationEventPage.fromJson({
          'block_source_scope': source,
          'events': [reply(id)],
        });
    void snapshot(int seq, String source, String id) {
      client.frame('snapshot', seq, {
        'live': idleLive().json,
        'blockSourceScope': source,
        'replaceItems': true,
        'items': [reply(id)],
      });
    }

    client.page = page(original, 'old-http');
    await controller.initialize();
    snapshot(0, original, 'old-stream');
    client.streamReady();
    await settle();
    expect(controller.items.map((item) => item.id), ['old-http', 'old-stream']);
    expect(client.eventReads, 1);

    final reread = Completer<ConversationEventPage>();
    client.onEvents = (cursor) {
      expect(cursor, isNull);
      return reread.future;
    };
    snapshot(1, replacement, 'unproved-new-stream');
    snapshot(2, replacement, 'unproved-new-stream');
    await settle();
    expect(client.eventReads, 2);
    expect(controller.items.map((item) => item.id), ['old-http', 'old-stream']);

    reread.complete(page(replacement, 'verified-new-http'));
    await settle();
    expect(controller.items.single.id, 'verified-new-http');
    snapshot(3, original, 'late-old-stream');
    await settle();
    expect(controller.items.single.id, 'verified-new-http');
    expect(client.eventReads, 2);
  });
  test(
    'reference aggregation enforces count, content bytes and synthesized message size',
    () async {
      enableHistory(client, host);
      await ready();
      for (var i = 0; i < 5; i++) {
        await controller.addReference(reference('$i', 1));
      }
      await expectLater(
        controller.addReference(reference('sixth', 1)),
        throwsA(isA<ApiException>()),
      );
      expect(controller.references, hasLength(5));
      controller.references = [];
      controller.resolvedReferences = [];
      await controller.addReference(reference('large', 5000));
      await expectLater(
        controller.addReference(reference('overflow', 4000)),
        throwsA(isA<ApiException>()),
      );
      expect(controller.references, hasLength(1));
      expect(controller.validDraft('x' * 12000), false);
      await expectLater(
        controller.send('x' * 12000),
        throwsA(isA<ApiException>()),
      );
      expect(client.sends, 0);
    },
  );
  test(
    'invalid reference source is rejected before resolve and changed draft discards pending reference',
    () async {
      enableHistory(client, host);
      await ready();
      await expectLater(
        controller.addReference(
          HistoryReference.fromJson({
            ...reference('bad', 2).json,
            'contentHash': 'bad',
          }),
        ),
        throwsA(isA<ApiException>()),
      );
      expect(client.resolutions, 0);
      final delayed = Completer<HistoryReferencesResult>();
      client.onResolve = (_) => delayed.future;
      final value = reference('pending', 2);
      final add = controller.addReference(value);
      final expectation = expectLater(add, throwsA(isA<ApiException>()));
      controller.updateDraft('new input');
      delayed.complete(resolution([value]));
      await expectation;
      expect(controller.references, isEmpty);
      expect(controller.resolvingReferences, false);
    },
  );
  test(
    'history scope revocation rejects late resolver and does not unlock newer resolver',
    () async {
      enableHistory(client, host);
      await ready();
      final old = Completer<HistoryReferencesResult>(),
          next = Completer<HistoryReferencesResult>();
      var call = 0;
      client.onResolve = (_) => ++call == 1 ? old.future : next.future;
      final a = reference('a', 1), b = reference('b', 1);
      final first = expectLater(
        controller.addReference(a),
        throwsA(isA<ApiException>()),
      );
      client.identity = Access.fromJson({
        ...client.identity!.json,
        'historySearchScope': 'scope-two',
      });
      host.synchronizeAccess();
      final second = controller.addReference(b);
      old.complete(resolution([a]));
      await first;
      expect(controller.resolvingReferences, true);
      next.complete(resolution([b]));
      await second;
      expect(controller.references.single.recordId, 'b');
    },
  );
  group('photo picker copies', () {
    late Directory folder;
    setUp(() => folder = Directory.systemTemp.createTempSync('photo-copies-'));
    tearDown(() => folder.deleteSync(recursive: true));
    // A copy the photo picker made, adopted as the photo menu does; the
    // caller lets go of its own hold once the upload holds the copy.
    Future<File> copy([String name = 'image_picker_ABC.jpg']) async {
      final made = File('${folder.path}/$name')..writeAsBytesSync([1]);
      final adopted = await PhotoCopies.adopt(
        XFile(made.path),
        temporary: folder,
      );
      expect(adopted.path, isNot(made.path));
      return File(adopted.path);
    }

    // The copy is deleted on the file system's schedule, not the test's.
    Future<bool> gone(File file) async {
      for (var i = 0; i < 100 && file.existsSync(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      return !file.existsSync();
    }

    Future<void> upload(File file) async {
      expect(
        await controller.startUpload(
          'photo.jpg',
          'image/jpeg',
          openStream: () => Stream.value([1]),
          size: 1,
          previewFilePath: file.path,
          photoCopy: file.path,
        ),
        isTrue,
      );
    }

    Future<void> attach(File file) async {
      await upload(file);
      await PhotoCopies.release(file.path);
    }

    // A photo as the photo menu hands it on: the picker's hold is still on it.
    XFile picked(File file, [String mime = 'image/jpeg']) =>
        XFile(file.path, mimeType: mime);

    test(
      'a photo picked in a conversation is deleted once its send is accepted',
      () async {
        await ready();
        final file = await copy();
        expect(
          await uploadPickedPhotos(controller, [
            picked(file),
          ], proceed: () => true),
          isTrue,
        );
        await settle();
        expect(file.existsSync(), isTrue);
        expect((await controller.send('With a photo')).accepted, isTrue);
        expect(await gone(file), isTrue);
      },
    );
    test(
      'a rejected photo and the ones after it lose their copies at once',
      () async {
        client.attachmentKinds = {'image': true};
        await ready();
        final first = await copy('first.jpg');
        final rejected = await copy('rejected.heic');
        final later = await copy('later.jpg');
        expect(
          await uploadPickedPhotos(controller, [
            picked(first),
            picked(rejected, 'image/heic'),
            picked(later),
          ], proceed: () => true),
          isFalse,
        );
        expect(await gone(rejected), isTrue);
        expect(await gone(later), isTrue);
        expect(first.existsSync(), isTrue);
        expect(controller.attachments, hasLength(1));
        await controller.removeAttachment(controller.attachments.single);
        expect(await gone(first), isTrue);
      },
    );
    test(
      'photos handed off by the new session form keep only their upload hold',
      () async {
        await ready();
        final file = await copy();
        PhotoCopies.handOff(file.path);
        expect(
          await uploadHandedOffPhotos(
            controller,
            [picked(file)],
            ready: () async => true,
            proceed: () => true,
          ),
          isTrue,
        );
        await settle();
        expect(file.existsSync(), isTrue);
        expect((await controller.send('With a photo')).accepted, isTrue);
        expect(await gone(file), isTrue);
      },
    );
    test(
      'photos handed off to a conversation that never takes files are let go',
      () async {
        await ready();
        final file = await copy();
        PhotoCopies.handOff(file.path);
        expect(
          await uploadHandedOffPhotos(
            controller,
            [picked(file)],
            ready: () async => false,
            proceed: () => true,
          ),
          isFalse,
        );
        expect(await gone(file), isTrue);
      },
    );
    test('deletes the copy once the send is accepted', () async {
      await ready();
      final file = await copy();
      await attach(file);
      expect((await controller.send('With a photo')).accepted, isTrue);
      expect(await gone(file), isTrue);
    });
    test(
      'keeps the copy when the send fails or its result is unknown',
      () async {
        await ready();
        final file = await copy();
        await attach(file);
        client.onSend = () async => throw const ApiException(
          'network_unknown',
          controlOutcome: 'unknown',
          requestId: 'unknown-photo-send',
        );
        await expectLater(
          controller.send('With a photo'),
          throwsA(isA<ApiException>()),
        );
        await settle();
        expect(file.existsSync(), isTrue);
      },
    );
    test('deletes the copy when the photo is removed from the draft', () async {
      await ready();
      final file = await copy();
      await attach(file);
      await controller.removeAttachment(controller.attachments.single);
      expect(await gone(file), isTrue);
    });
    test('deletes the copy of a dismissed failed upload', () async {
      await ready();
      final file = await copy();
      client.onUpload = () async => throw const ApiException('upload_failed');
      expect(
        await controller.startUpload(
          'photo.jpg',
          'image/jpeg',
          openStream: () => Stream.value([1]),
          size: 1,
          photoCopy: file.path,
        ),
        isFalse,
      );
      await PhotoCopies.release(file.path);
      expect(file.existsSync(), isTrue);
      controller.removeDraftUpload(controller.draftUploads.single.id);
      expect(await gone(file), isTrue);
    });
    test(
      'keeps a copy two attachments share until the last one is removed',
      () async {
        await ready();
        var uploads = 0;
        client.onUpload = () async => UploadedAttachment.fromJson({
          'id': 'upload-${++uploads}',
          'name': 'photo.jpg',
          'version': 'v1',
        });
        final file = await copy();
        await upload(file);
        await upload(file);
        await PhotoCopies.release(file.path);
        expect(controller.attachments, hasLength(2));
        await controller.removeAttachment(controller.attachments.first);
        await settle();
        expect(file.existsSync(), isTrue);
        await controller.removeAttachment(controller.attachments.single);
        expect(await gone(file), isTrue);
      },
    );
    test(
      'never deletes a Files import, even under a photo picker name',
      () async {
        await ready();
        final file = File('${folder.path}/image_picker_customer.jpg')
          ..writeAsBytesSync([1]);
        await attach(file);
        await controller.removeAttachment(controller.attachments.single);
        await settle();
        expect(file.existsSync(), isTrue);
      },
    );
  });
  test('cancelled upload completion cleans unused attachment once', () async {
    await ready();
    final delayed = Completer<UploadedAttachment>();
    client.onUpload = () => delayed.future;
    final upload = controller.startUpload(
      'file.txt',
      'text/plain',
      openStream: () => Stream.value([1]),
      size: 1,
    );
    controller.removeDraftUpload(controller.draftUploads.single.id);
    delayed.complete(uploaded());
    await upload;
    expect(controller.attachments, isEmpty);
    expect(client.deleted, ['upload']);
  });
  test(
    'late upload after identity replacement never deletes under replacement credentials',
    () async {
      await ready();
      final delayed = Completer<UploadedAttachment>();
      client.onUpload = () => delayed.future;
      final upload = controller.startUpload(
        'file.txt',
        'text/plain',
        openStream: () => Stream.value([1]),
        size: 1,
      );
      client.identity = approvedAccess('replacement');
      host.synchronizeAccess();
      delayed.complete(uploaded());
      await upload;
      expect(controller.attachments, isEmpty);
      expect(client.deleted, isEmpty);
    },
  );
  test(
    'managed reconcile allows uncertain sends but cannot replay uncertain reconciliation',
    () async {
      client.state = LiveState.fromJson({
        ...idleLive().json,
        'executionMode': 'codex-managed',
        'status': 'unknown',
      });
      client.pending = [
        const PendingControl(
          requestId: 'send-unknown',
          kind: 'send',
          sessionId: 'session-test',
        ),
      ];
      await ready();
      expect(controller.canControl, true);
      client.managedResult = ControlResult.fromJson({
        'accepted': true,
        'reconciled': false,
      });
      final result = await controller.reconcileManaged();
      expect(result!.reconciled, false);
      expect(client.managedCalls, 1);
      expect(controller.error, isA<ApiException>());
      client.pending = [
        const PendingControl(
          requestId: 'reconcile-unknown',
          kind: 'reconcile',
          sessionId: 'session-test',
        ),
      ];
      await expectLater(
        controller.reconcileManaged(),
        throwsA(isA<ApiException>()),
      );
      expect(client.managedCalls, 1);
      expect(client.sends, 0);
    },
  );
  test(
    'managed reconcile success refreshes snapshot and rejects missing manage permission',
    () async {
      client.state = LiveState.fromJson({
        ...idleLive().json,
        'executionMode': 'codex-managed',
      });
      await ready();
      final reads = client.eventReads;
      final result = await controller.reconcileManaged();
      expect(result!.reconciled, true);
      expect(client.eventReads, greaterThan(reads));
      client.identity = Access.fromJson({
        ...client.identity!.json,
        'device': {...client.identity!.device!.json, 'manage': false},
      });
      host.synchronizeAccess();
      await expectLater(
        controller.reconcileManaged(),
        throwsA(isA<ApiException>()),
      );
      expect(client.managedCalls, 1);
    },
  );
  test(
    'unknown native approval decision does not execute despite supported flag',
    () {
      expect(
        approvalRenderable(
          Approval.fromJson({
            'requestId': 'a',
            'turnId': 't',
            'supported': true,
            'method': 'item/commandExecution/requestApproval',
            'decisionOptions': [
              {
                'id': 'future',
                'label': 'Future option',
                'scope': 'once',
                'decision': {'grantEverything': true},
              },
            ],
          }),
        ),
        false,
      );
      expect(
        approvalRenderable(
          Approval.fromJson({
            'requestId': 'a',
            'turnId': 't',
            'supported': true,
            'method': 'item/commandExecution/requestApproval',
            'decisionOptions': [
              {
                'id': 'accept',
                'label': 'Accept',
                'scope': 'once',
                'decision': 'accept',
              },
            ],
          }),
        ),
        true,
      );
    },
  );
  test('unknown approval and question formats remain non executable', () {
    expect(
      approvalRenderable(
        Approval.fromJson({
          'requestId': 'a',
          'turnId': 't',
          'supported': true,
          'method': 'future/action',
          'availableDecisions': ['accept'],
        }),
      ),
      false,
    );
    expect(
      questionRenderable(
        UserQuestionRequest.fromJson({
          'requestId': 'q',
          'turnId': 't',
          'supported': true,
          'questions': [
            {'id': 'q', 'question': 'Secret', 'allowCustom': true},
          ],
        }),
      ),
      false,
    );
  });
}

Future<void> settle() => Future<void>.delayed(Duration.zero);
void enableHistory(ReviewClient client, HostRepository host) {
  client.identity = Access.fromJson({
    ...client.identity!.json,
    'historySearch': true,
    'historySearchScope': 'scope-one',
  });
  host.synchronizeAccess();
}

HistoryReference reference(String id, int length) => HistoryReference(
  location: HistoryLocation(
    sessionId: 'source',
    recordId: id,
    chunkId: 'chunk',
    sourceRevision: 'revision',
  ),
  start: 0,
  end: length,
  contentHash: 'a' * 64,
);
HistoryReferencesResult resolution(List<HistoryReference> values) =>
    HistoryReferencesResult.fromJson({
      'references': [
        for (final value in values)
          {
            'reference': value.json,
            'content': 'x' * (value.end - value.start),
            'title': 'Source',
            'agent': 'codex',
            'kind': 'agent-message',
          },
      ],
    });
ConversationEventPage eventPage(String content, {String? turn}) =>
    ConversationEventPage.fromJson({
      'events': [
        {
          'id': content,
          'kind': 'agent-message',
          'content': content,
          'turn_id': ?turn,
        },
      ],
    });
UploadedAttachment uploaded() => UploadedAttachment.fromJson({
  'id': 'upload',
  'name': 'file.txt',
  'version': 'v1',
});

/// A ready host allows an independent send while a previous receipt is unknown.
/// Model that capability here so the draft guard is exercised in isolation.
class _IndependentlyWritableConversation extends ConversationController {
  _IndependentlyWritableConversation(super.host, super.session);

  @override
  bool get canControl => valid && connected && !acting;
}

class ReviewClient extends FakeHostClient {
  ReviewClient(super.connection);
  bool failNextAccess = false;

  @override
  Future<Access> access() async {
    if (!failNextAccess) return super.access();
    failNextAccess = false;
    throw const ApiException('request_failed', statusCode: 503);
  }

  Map<String, bool>? attachmentKinds;
  final admissionSends = <ControlContext>[];
  Future<ControlResult> Function(ControlContext, void Function(String))?
  onAdmission;

  @override
  Future<ControlResult> sendWithAdmission(
    ControlContext context, {
    required LiveState shown,
    required String text,
    required bool Function() isCurrent,
    required void Function(LiveState) onRefresh,
    required void Function(String) onRetry,
    List<String> attachmentIds = const [],
    List<String> resourceIds = const [],
    List<HistoryReference> historyReferences = const [],
  }) async {
    expect(isCurrent(), isTrue);
    expect(context.expectedRevision, shown.revision);
    admissionSends.add(context);
    return onAdmission!(context, onRetry);
  }

  List<UploadedAttachment>? visibleAttachments;

  @override
  Future<List<UploadedAttachment>> attachments(String sessionId) async =>
      visibleAttachments ?? await super.attachments(sessionId);

  ConnectionRouteState route = ConnectionRouteState.public;
  bool relaySnapshotAllowed = false;
  final relaySends = <String>[];
  Future<ControlResult> Function()? onRelaySend;
  @override
  bool get canSendWithHttpSnapshot => relaySnapshotAllowed;
  @override
  Future<ControlResult> sendWithHttpSnapshot(
    String sessionId, {
    String text = '',
    List<String> attachmentIds = const [],
    List<String> resourceIds = const [],
    List<HistoryReference> historyReferences = const [],
    bool Function()? isCurrent,
    String? requestId,
  }) async {
    expect(sessionId, 'session-test');
    expect(isCurrent?.call(), isTrue);
    relaySends.add(text);
    return onRelaySend?.call() ?? ControlResult.fromJson({'accepted': true});
  }

  @override
  ConnectionRouteState get routeState => route;
  Future<LiveState> Function()? onLive;
  Future<List<PendingControl>> Function()? onReconcile;
  int watches = 0, reconciliations = 0, capabilityReads = 0;
  Duration requestBackoff = Duration.zero;
  @override
  Duration get requestBackoffRemaining => requestBackoff;
  ConversationState streamState = ConversationState(sessionId: 'session-test');
  final receiptReads = <String>[];

  void disconnect() {
    updates.add(
      ConversationUpdate(
        state: ConversationState(sessionId: 'session-test'),
        event: const HostEvent(type: 'disconnected'),
        connected: false,
      ),
    );
  }

  void controlChanged() => updates.add(
    ConversationUpdate(
      state: ConversationState(
        sessionId: 'session-test',
        live: state,
        ready: true,
      ),
      event: const HostEvent(
        type: 'control-changed',
        data: {'sessionId': 'session-test'},
      ),
    ),
  );

  @override
  Stream<ConversationUpdate> watchSession(String sessionId) {
    if (sessionId.isNotEmpty) watches++;
    return super.watchSession(sessionId);
  }

  @override
  Future<List<PendingControl>> reconcilePending() {
    reconciliations++;
    return onReconcile?.call() ?? super.reconcilePending();
  }

  void frame(String type, int seq, JsonMap payload) {
    final event = SessionStreamEvent.fromJson({
      'protocolVersion': 2,
      'subscriptionId': 'subscription',
      'sessionId': 'session-test',
      'runtimeBootId': 'boot-test',
      'epoch': 'epoch',
      'seq': seq,
      'cursor': '$seq',
      'type': type,
      'payload': payload,
    });
    streamState = reduceSessionEvent(streamState, event);
    updates.add(
      ConversationUpdate(
        state: streamState,
        event: HostEvent(type: 'session-event', data: event.json),
      ),
    );
  }

  void streamReady() {
    streamState = streamState.copyWith(ready: true);
    updates.add(
      ConversationUpdate(
        state: streamState,
        event: const HostEvent(type: 'session-ready'),
      ),
    );
  }

  Future<HistoryReferencesResult> Function(List<HistoryReference>)? onResolve;
  Future<UploadedAttachment> Function()? onUpload;
  ControlReceipt receiptValue = ControlReceipt.fromJson({'found': false});
  ApiException? answerFailure;
  int answerCalls = 0;
  @override
  Future<ControlResult> answer(
    ControlContext context, {
    required UserQuestionRequest question,
    required Map<String, List<String>> answers,
    Map<String, String>? answerNotes,
  }) async {
    answerCalls++;
    if (answerFailure case final error?) throw error;
    return super.answer(
      context,
      question: question,
      answers: answers,
      answerNotes: answerNotes,
    );
  }

  int managedCalls = 0;
  ControlResult managedResult = ControlResult.fromJson({
    'accepted': true,
    'reconciled': true,
  });
  @override
  Future<ControlResult> managedAction(
    String operation, {
    String agent = 'codex',
    String? sessionId,
    String? workspaceId,
    String? name,
    String? model,
    String? effort,
    String? permissionMode,
    String? policyId,
    String? agentPreset,
    String? prompt,
    int? expectedRevision,
    bool endOwnedProcess = false,
  }) async {
    managedCalls++;
    return managedResult;
  }

  bool queueAppend = false;
  Future<ControlResult> Function(ControlContext)? onQueueAppend;

  @override
  Future<ControlResult> sessionAction(
    String action,
    ControlContext context, {
    String agent = 'codex',
    JsonMap parameters = const {},
  }) => action == 'queue-add' && onQueueAppend != null
      ? onQueueAppend!(context)
      : super.sessionAction(
          action,
          context,
          agent: agent,
          parameters: parameters,
        );

  int resolutions = 0;
  final deleted = <String>[];
  @override
  Future<LiveState> live(String sessionId) =>
      onLive?.call() ?? super.live(sessionId);
  @override
  Future<ControlReceipt> receipt(String requestId) async {
    receiptReads.add(requestId);
    return receiptValue;
  }

  @override
  Future<SessionCapabilities> sessionCapabilities(
    String sessionId, {
    String agent = 'codex',
  }) async {
    capabilityReads++;
    return SessionCapabilities.fromJson({
      'sessionId': sessionId,
      if (queueAppend) 'queueActions': ['add'],
      'features': {
        if (queueAppend) 'queue-add': {'available': true},
        'attachments': {'available': true, 'attachmentKinds': ?attachmentKinds},
        'resources': {'available': true},
      },
    });
  }

  @override
  Future<HistoryReferencesResult> historyReferences(
    List<HistoryReference> values,
  ) async {
    resolutions++;
    return onResolve != null ? onResolve!(values) : resolution(values);
  }

  @override
  Future<UploadedAttachment> uploadAttachment(
    String sessionId, {
    required String name,
    required String mime,
    List<int>? bytes,
    Stream<List<int>>? stream,
    int? length,
    void Function(int, int)? onProgress,
    CancellationToken? cancellation,
  }) async => onUpload != null ? onUpload!() : uploaded();
  @override
  Future<void> deleteAttachment(
    String sessionId,
    String id, {
    required String version,
  }) async {
    deleted.add(id);
  }

  void invalidate(int seq) => updates.add(
    ConversationUpdate(
      state: ConversationState(
        sessionId: 'session-test',
        live: state,
        ready: true,
        seq: seq,
        cursor: '$seq',
      ),
      event: HostEvent(
        type: 'session-event',
        data: {
          'type': 'invalidate',
          'sessionId': 'session-test',
          'seq': seq,
          'cursor': '$seq',
          'payload': {
            'domains': ['history'],
          },
        },
      ),
    ),
  );
}
