import 'dart:async';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/conversations/conversation_controller.dart';
import 'package:agentkib_remote/conversations/conversation_state_store.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

SessionSummary _session(String id, {String agent = 'codex'}) =>
    SessionSummary.fromJson({
      'id': id,
      'workspace_id': 'workspace-test',
      'agent': agent,
      'title': 'Synthetic $id',
      'availability': 'readable',
    });

UploadedAttachment _attachment(String id, {String version = 'v1'}) =>
    UploadedAttachment.fromJson({
      'id': id,
      'name': '$id.txt',
      'mime': 'text/plain',
      'size': 10,
      'version': version,
    });

Future<void> _settle() => Future<void>.delayed(Duration.zero);

class _StateClient extends FakeHostClient {
  _StateClient(super.connection) {
    identity = Access.fromJson({
      ...approvedAccess().json,
      'device': {...approvedAccess().device!.json, 'advancedControl': true},
    });
  }

  final streams = <String, StreamController<ConversationUpdate>>{};
  final activeStreams = <String>{};
  final states = <String, LiveState>{};
  final receipts = <String, ControlReceipt>{};
  final checkedReceiptIds = <String>[];
  final dispatched =
      <
        ({
          String operation,
          String sessionId,
          int expectedRevision,
          JsonMap parameters,
        })
      >[];
  final deleted = <String>[];
  List<UploadedAttachment> availableAttachments = [];
  int attachmentReads = 0;
  bool unknown = false;
  CancellationToken? currentUpload;
  Completer<UploadedAttachment>? uploadResult;

  LiveState stateFor(String id) => states.putIfAbsent(
    id,
    () => LiveState.fromJson({
      'sessionId': id,
      'revision': 4,
      'status': 'idle',
      'turnId': 'turn-$id',
      'sendEnabled': true,
      'stopEnabled': false,
    }),
  );

  void running(String id) => states[id] = LiveState.fromJson({
    ...stateFor(id).json,
    'status': 'running',
    'sendEnabled': false,
    'stopEnabled': true,
  });

  @override
  Future<LiveState> live(String sessionId) async => stateFor(sessionId);

  @override
  Future<ConversationEventPage> events(
    String sessionId, {
    String? cursor,
  }) async => ConversationEventPage.fromJson({
    'events': [
      {
        'id': '$sessionId-history',
        'kind': 'user-message',
        'content': 'Synthetic $sessionId',
      },
    ],
  });

  @override
  Stream<ConversationUpdate> watchSession(String sessionId) => streams
      .putIfAbsent(
        sessionId,
        () => StreamController<ConversationUpdate>.broadcast(
          sync: true,
          onListen: () => activeStreams.add(sessionId),
          onCancel: () => activeStreams.remove(sessionId),
        ),
      )
      .stream;

  void readySession(String sessionId) => streams[sessionId]!.add(
    ConversationUpdate(
      state: ConversationState(
        sessionId: sessionId,
        live: stateFor(sessionId),
        ready: true,
      ),
      event: const HostEvent(type: 'session-ready'),
    ),
  );

  @override
  Future<SessionCapabilities> sessionCapabilities(
    String sessionId, {
    String agent = 'codex',
  }) async => SessionCapabilities.fromJson({
    'sessionId': sessionId,
    'features': {
      for (final name in ['steer', 'queue-add', 'attachments', 'resources'])
        name: {'available': true},
    },
  });

  Future<ControlResult> dispatch(
    String operation,
    ControlContext context,
    JsonMap parameters,
  ) async {
    dispatched.add((
      operation: operation,
      sessionId: context.sessionId,
      expectedRevision: context.expectedRevision,
      parameters: parameters,
    ));
    final requestId = 'request-${dispatched.length}';
    if (unknown) {
      pending = [
        ...pending,
        PendingControl(
          requestId: requestId,
          kind: operation,
          sessionId: context.sessionId,
        ),
      ];
      throw ApiException(
        'network_unknown',
        requestId: requestId,
        controlOutcome: 'unknown',
      );
    }
    return ControlResult.fromJson({'accepted': true, 'requestId': requestId});
  }

  @override
  Future<ControlResult> send(
    ControlContext context, {
    String text = '',
    List<String> attachmentIds = const [],
    List<String> resourceIds = const [],
    List<HistoryReference> historyReferences = const [],
  }) => dispatch('send', context, {
    'text': text,
    if (attachmentIds.isNotEmpty) 'attachmentIds': attachmentIds,
    if (resourceIds.isNotEmpty) 'resourceIds': resourceIds,
    if (historyReferences.isNotEmpty)
      'historyReferences': historyReferences
          .map((value) => value.json)
          .toList(),
  });

  @override
  Future<ControlResult> sessionAction(
    String action,
    ControlContext context, {
    String agent = 'codex',
    JsonMap parameters = const {},
  }) => dispatch(action, context, parameters);

  @override
  Future<ControlReceipt> receipt(String requestId) async {
    checkedReceiptIds.add(requestId);
    return receipts[requestId] ??
        ControlReceipt.fromJson({'found': false, 'requestId': requestId});
  }

  @override
  Future<List<UploadedAttachment>> attachments(String sessionId) async {
    attachmentReads++;
    return availableAttachments;
  }

  @override
  Future<void> deleteAttachment(
    String sessionId,
    String attachmentId, {
    required String version,
  }) async {
    deleted.add(attachmentId);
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
  }) {
    currentUpload = cancellation;
    return uploadResult!.future;
  }

  @override
  void close() {
    for (final stream in streams.values) {
      unawaited(stream.close());
    }
    super.close();
  }
}

void main() {
  late MemorySecrets secrets;
  late HostRepository host;
  late _StateClient client;
  late ConversationStateStore store;

  setUp(() async {
    secrets = MemorySecrets();
    host = HostRepository(
      secrets,
      clientFactory: (connection, _, _) => client = _StateClient(connection),
    );
    await host.connect('https://synthetic.example.test');
    store = ConversationStateStore(host);
  });
  tearDown(() {
    store.dispose();
    host.dispose();
  });

  Future<ConversationController> open(
    String id, {
    bool running = false,
    String agent = 'codex',
  }) async {
    if (running) client.running(id);
    final controller = store.acquire(_session(id, agent: agent));
    await controller.initialize();
    expect(controller.error, isNull);
    client.readySession(id);
    await _settle();
    return controller;
  }

  test(
    'route release keeps the draft in scoped secure storage and cancels SSE',
    () async {
      final controller = await open('one');
      controller.updateDraft('unsent private draft');
      controller.readingPosition
        ..followLatest = false
        ..itemId = 'one-history'
        ..viewportOffset = -12
        ..scrollOffset = 120;
      expect(client.activeStreams, contains('one'));
      store.release(controller);
      await _settle();
      expect(client.activeStreams, isNot(contains('one')));
      expect(controller.suspended, true);
      expect(controller.canSend, false);
      final restored = store.acquire(_session('one'));
      expect(identical(restored, controller), true);
      expect(restored.draftText, 'unsent private draft');
      expect(restored.readingPosition.itemId, 'one-history');
      expect(restored.readingPosition.viewportOffset, -12);
      expect(
        secrets.values.entries.any(
          (entry) =>
              entry.key.startsWith('conversation-draft.v1.') &&
              entry.value.contains('unsent private draft'),
        ),
        true,
      );
      await restored.initialize();
      expect(restored.canSend, false);
      client.readySession('one');
      expect(restored.canSend, true);
    },
  );

  test(
    'acquiring another conversation cancels the previous conversation stream',
    () async {
      final first = await open('first');
      first.updateDraft('first draft');
      final second = await open('second');
      await _settle();
      expect(first.suspended, true);
      expect(client.activeStreams.where((id) => id.isNotEmpty).toList(), [
        'second',
      ]);
      expect(second.valid, true);
      expect(first.draftText, 'first draft');
    },
  );

  for (final operation in ['send', 'steer', 'queue-add']) {
    test(
      '$operation unknown across routes consumes only accepted snapshot',
      () async {
        final controller = await open('one', running: operation != 'send');
        controller.updateDraft('submitted text');
        controller.attachments = [_attachment('original')];
        client.unknown = true;
        await expectLater(
          controller.submitDraft(operation, controller.draftText),
          throwsA(isA<ApiException>()),
        );
        expect(controller.hasUncertainSend, true);
        controller.updateDraft('next draft edited after unknown');
        store.release(controller);
        final restored = store.acquire(_session('one'));
        client.receipts['request-1'] = ControlReceipt.fromJson({
          'found': true,
          'requestId': 'request-1',
          'sessionId': 'one',
          'operation': operation,
          'status': 'accepted',
        });
        client.pending = [];
        await restored.initialize();
        client.readySession('one');
        expect(restored.draftText, 'next draft edited after unknown');
        expect(restored.attachments, isEmpty);
        expect(restored.acknowledgedDraft, 'submitted text');
        expect(restored.draftAcknowledgement, 1);
        expect(restored.hasUncertainSend, false);
        expect(client.dispatched, hasLength(1));
        expect(client.deleted, isEmpty);
        await restored.reconcile();
        expect(restored.draftAcknowledgement, 1);
        expect(client.dispatched, hasLength(1));
      },
    );

    test(
      '$operation not-found across routes retains draft and prevents replay',
      () async {
        final controller = await open('one', running: operation != 'send');
        controller.updateDraft('possibly submitted');
        client.unknown = true;
        await expectLater(
          controller.submitDraft(operation, controller.draftText),
          throwsA(isA<ApiException>()),
        );
        store.release(controller);
        final restored = await open('one', running: operation != 'send');
        await _settle();
        expect(identical(restored, controller), true);
        expect(restored.draftText, isEmpty);
        expect(restored.displayItems.last.content, 'possibly submitted');
        expect(restored.hasUncertainSend, true);
        expect(restored.pending.single.requestId, 'request-1');
        expect(
          restored.canSubmitDraft(operation, text: restored.draftText),
          false,
        );
        await expectLater(
          restored.submitDraft(operation, restored.draftText),
          throwsA(isA<ApiException>()),
        );
        expect(client.dispatched, hasLength(1));
        expect(client.checkedReceiptIds, isNotEmpty);
        expect(client.checkedReceiptIds, everyElement('request-1'));

        client.unknown = false;
        restored.updateDraft('independent new draft');
        expect(restored.canSubmitDraft(operation), true);
        await restored.submitDraft(operation, restored.draftText);
        expect(client.dispatched.map((call) => call.parameters['text']), [
          'possibly submitted',
          'independent new draft',
        ]);
        expect(restored.pending.single.requestId, 'request-1');
      },
    );
  }

  for (final operation in ['steer', 'queue-add']) {
    test('text-only $operation omits unused optional input fields', () async {
      final controller = await open('one', running: true);
      await controller.submitDraft(operation, 'only text');
      final parameters = client.dispatched.single.parameters;
      expect(parameters['text'], 'only text');
      expect(parameters.containsKey('historyReferences'), false);
      expect(parameters.containsKey('resourceIds'), false);
      expect(parameters.containsKey('attachmentIds'), false);
      if (operation == 'steer') expect(parameters['turnId'], 'turn-one');
    });
  }

  for (final (operation, turnId, accepted) in [
    ('steer', 'turn-one', true),
    ('steer', 'turn-two', false),
    ('queue-add', 'turn-one', false),
  ]) {
    test('managed Claude $operation after progress on $turnId', () async {
      client.states['one'] = LiveState.fromJson({
        ...client.stateFor('one').json,
        'executionMode': 'claude-managed',
      });
      final controller = await open('one', running: true, agent: 'claude-code');
      final originalRevision = controller.live!.revision;
      final submission = controller.submitDraft(operation, 'Synthetic draft');
      // The submit has captured its turn but still awaits draft validation.
      client.states['one'] = LiveState.fromJson({
        ...client.stateFor('one').json,
        'revision': originalRevision + 32,
        'turnId': turnId,
      });
      client.readySession('one');
      expect(controller.live!.revision, originalRevision + 32);

      if (accepted) {
        expect((await submission).accepted, isTrue);
        expect(client.dispatched.single.expectedRevision, originalRevision);
        expect(client.dispatched.single.parameters['turnId'], 'turn-one');
      } else {
        await expectLater(
          submission,
          throwsA(
            isA<ApiException>().having(
              (error) => error.controlOutcome,
              'controlOutcome',
              'not-dispatched',
            ),
          ),
        );
        expect(client.dispatched, isEmpty);
      }
    });
  }

  test(
    'sixth conversation evicts oldest history but not draft or uncertain submission',
    () async {
      final controllers = <ConversationController>[];
      for (var i = 0; i < 6; i++) {
        final controller = await open('session-$i');
        controllers.add(controller);
        controller.updateDraft('draft-$i');
        if (i == 0) {
          client.unknown = true;
          await expectLater(
            controller.send('draft-0'),
            throwsA(isA<ApiException>()),
          );
          client.unknown = false;
        }
        store.release(controller);
      }
      expect(
        controllers.where((value) => value.items.isNotEmpty),
        hasLength(5),
      );
      expect(controllers.first.items, isEmpty);
      expect(controllers.first.draftText, isEmpty);
      expect(controllers.first.displayItems.last.content, 'draft-0');
      expect(controllers.first.hasUncertainSend, true);
      expect(controllers.first.pending.single.requestId, 'request-1');
      expect(
        identical(store.acquire(_session('session-0')), controllers.first),
        true,
      );
      expect(client.dispatched, hasLength(1));
    },
  );

  for (final change in ['boot', 'device', 'host-generation', 'account-clear']) {
    test(
      '$change clears cached bodies and prevents old controllers from resuming',
      () async {
        final cached = await open('cached');
        cached.updateDraft('cached secret draft');
        store.release(cached);
        final visible = await open('visible');
        visible.updateDraft('visible secret draft');
        if (change == 'host-generation') {
          await host.connect('https://replacement.example.test');
        } else if (change == 'account-clear') {
          store.clear();
        } else {
          client.identity = Access.fromJson({
            ...client.identity!.json,
            if (change == 'boot') 'bootId': 'replacement-boot',
            if (change == 'device')
              'device': {
                ...client.identity!.device!.json,
                'id': 'replacement-device',
              },
          });
          host.synchronizeAccess();
        }
        await _settle();
        for (final controller in [cached, visible]) {
          expect(controller.valid, false);
          expect(controller.draftText, isEmpty);
          expect(controller.items, isEmpty);
          expect(controller.attachments, isEmpty);
        }
        final replacement = store.acquire(_session('visible'));
        expect(identical(replacement, visible), false);
        expect(replacement.draftText, isEmpty);
        expect(client.activeStreams.where((id) => id.isNotEmpty), isEmpty);
      },
    );
  }

  test(
    'resume validates attachment versions and expired chip removal needs no remote delete',
    () async {
      final controller = await open('one');
      controller.attachments = [_attachment('valid'), _attachment('expired')];
      client.availableAttachments = [
        _attachment('valid'),
        _attachment('expired', version: 'v2'),
      ];
      store.release(controller);
      final restored = await open('one');
      expect(client.attachmentReads, 1);
      expect(restored.invalidAttachmentIds, {'expired'});
      expect(restored.canSubmitDraft('send'), false);
      await restored.removeAttachment(_attachment('expired'));
      expect(client.deleted, isEmpty);
      expect(restored.attachments.single.id, 'valid');
      expect(restored.invalidAttachmentIds, isEmpty);
      expect(restored.canSubmitDraft('send'), true);
      await restored.removeAttachment(_attachment('valid'));
      expect(client.deleted, ['valid']);
    },
  );

  test(
    'release cancels pending upload and cleans an attachment arriving after cancellation',
    () async {
      final controller = await open('one');
      client.uploadResult = Completer<UploadedAttachment>();
      final uploading = controller.startUpload(
        'late.txt',
        'text/plain',
        openStream: () => Stream.value([1, 2]),
        size: 2,
      );
      await _settle();
      expect(client.currentUpload?.isCancelled, false);
      store.release(controller);
      expect(client.currentUpload?.isCancelled, true);
      client.uploadResult!.complete(_attachment('late'));
      await uploading;
      expect(controller.attachments, isEmpty);
      expect(client.deleted, ['late']);
      expect(controller.hasUploadingDrafts, isFalse);
    },
  );
}
