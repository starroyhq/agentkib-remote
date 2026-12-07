import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/conversations/conversation_controller.dart';
import 'package:agentkib_remote/conversations/conversation_state_store.dart';
import 'package:agentkib_remote/core/diagnostics.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

void main() {
  late MemorySecrets secrets;
  late HostRepository host;
  late AppDiagnostics diagnostics;
  late _DraftClient client;
  late ConversationController controller;

  setUp(() async {
    secrets = MemorySecrets();
    diagnostics = AppDiagnostics();
    host = HostRepository(
      secrets,
      diagnostics: diagnostics,
      clientFactory: (connection, _, _) => client = _DraftClient(connection),
    );
    await host.connect('https://draft.example.test');
    controller = ConversationController(host, testSession());
    await controller.initialize();
    client.ready();
    await Future<void>.delayed(Duration.zero);
    expect(controller.canControl, isTrue);
  });

  tearDown(() {
    controller.dispose();
    host.dispose();
    diagnostics.dispose();
  });

  Future<void> sendWithoutReceipt(String text) async {
    controller.updateDraft(text);
    await expectLater(controller.send(text), throwsA(isA<ApiException>()));
    expect(controller.hasUncertainSend, isTrue);
  }

  test(
    'dispatched send refusal records the operation and safe response facts',
    () async {
      const text = 'private message';
      client.onSend = () async => throw const ApiException(
        'operation_busy',
        statusCode: 409,
        controlOutcome: 'not-dispatched',
        requestId: 'private request ID',
      );
      controller.updateDraft(text);
      await expectLater(controller.send(text), throwsA(isA<ApiException>()));
      final item = (diagnostics.snapshot()['events'] as List)
          .cast<Map<String, dynamic>>()
          .singleWhere((event) => event['code'] == 'operation_busy');
      expect(item['request'], 'send');
      expect(item['httpStatus'], 409);
      expect(diagnostics.exportJson(), isNot(contains('private')));
    },
  );

  test(
    'moves the draft on tap while preserving newer text on refusal',
    () async {
      final posted = Completer<void>();
      final result = Completer<ControlResult>();
      client.onSend = () {
        posted.complete();
        return result.future;
      };
      controller.updateDraft('Original draft');
      final sending = controller.send('Original draft');
      final rejected = expectLater(sending, throwsA(isA<ApiException>()));
      await posted.future;
      expect(controller.draftText, '');
      controller.updateDraft('New draft');
      result.completeError(
        const ApiException(
          'send_unavailable',
          controlOutcome: 'not-dispatched',
        ),
      );
      await rejected;
      expect(controller.draftText, 'New draft');
      final refused = controller.displayItems.last;
      expect(controller.recoverDraft(refused), isFalse);
      controller.updateDraft('');
      expect(controller.recoverDraft(refused), isTrue);
      expect(controller.draftText, 'Original draft');
    },
  );

  test(
    'keeps private draft material in memory for the whole send lifecycle',
    () async {
      final writes = <String>[];
      secrets.beforeWrite = (_, value) async {
        writes.add(value);
      };
      controller.attachments = [
        UploadedAttachment.fromJson({
          'id': 'draft-upload',
          'name': 'private-attachment.png',
          'mime': 'image/png',
          'version': 'version-1',
        }),
      ];
      await controller.addReference(_reference('private-reference'));
      controller.toggleResource('private-workspace-file');
      await sendWithoutReceipt('private draft text');
      controller.updateDraft('new private draft text');
      client.onReceipt = () async => ControlReceipt.fromJson({'found': false});
      controller.suspend();
      await controller.initialize();
      client.ready();
      await controller.reconcile();

      expect(controller.draftText, 'new private draft text');
      expect(controller.displayItems.last.content, 'private draft text');
      expect(client.receiptReads, contains('original-send'));
      expect(client.sends, 1);
      for (final secret in [
        'private draft text',
        'private-attachment.png',
        'private-reference',
        'private-workspace-file',
      ]) {
        expect(
          [...writes, ...secrets.values.values].join(),
          isNot(contains(secret)),
        );
      }

      controller.dispose();
      controller = ConversationController(host, testSession());
      await controller.initialize();
      expect(controller.draftText, isEmpty);
      expect(
        controller.displayItems.any(
          (item) => item.content == 'private draft text',
        ),
        isFalse,
      );
    },
  );

  test(
    'a failed preview keeps the same display list over 200 live updates',
    () async {
      final held = Completer<ControlResult>();
      final posted = Completer<void>();
      client.onSend = () {
        posted.complete();
        return held.future;
      };
      final sending = expectLater(
        controller.send('Failed draft'),
        throwsA(isA<ApiException>()),
      );
      await posted.future;
      controller.updateDraft('Next draft');
      held.completeError(
        const ApiException(
          'send_unavailable',
          controlOutcome: 'not-dispatched',
        ),
      );
      await sending;
      final display = controller.displayItems;
      final history = controller.items;
      final seen = Completer<void>();
      var updates = 0;
      controller.addListener(() {
        if (++updates == 200) seen.complete();
      });
      for (var revision = 2; revision < 202; revision++) {
        client.state = idleLive(revision);
        client.ready();
      }
      await seen.future;
      expect(controller.items, same(history));
      expect(controller.displayItems, same(display));
      expect(controller.draftFailedFor(display.last), isTrue);
    },
  );

  test(
    'dispose cleans unused editor attachments and keeps submitted attachments',
    () async {
      UploadedAttachment attachment(String id) => UploadedAttachment.fromJson({
        'id': id,
        'name': '$id.png',
        'mime': 'image/png',
        'version': 'v1',
      });
      client.onReceipt = () async => ControlReceipt.fromJson({'found': false});
      controller.attachments = [attachment('submitted')];
      await sendWithoutReceipt('One pending submission');
      controller.attachments = [attachment('submitted'), attachment('unused')];

      controller.dispose();
      expect(client.deleted, ['unused']);
    },
  );

  test('same-text managed sends are handed to native history by ID', () async {
    controller.dispose();
    client.state = LiveState.fromJson({
      ...idleLive().json,
      'executionMode': 'claude-managed',
    });
    controller = ConversationController(
      host,
      testSession(agent: 'claude-code'),
    );
    await controller.initialize();
    client.ready();
    await Future<void>.delayed(Duration.zero);
    client.onSend = () async => ControlResult.fromJson({'accepted': true});
    const text = 'Repeat this sentence';

    controller.updateDraft(text);
    expect((await controller.send(text)).accepted, isTrue);
    final first = controller.displayItems.last.id;
    controller.updateDraft(text);
    expect((await controller.send(text)).accepted, isTrue);
    final second = controller.displayItems.last.id;
    expect(first, isNot(second));
    expect(
      controller.displayItems.where((item) => item.content == text),
      hasLength(2),
    );

    controller.history.mergePage(
      ConversationEventPage.fromJson({
        'events': [
          {'id': first, 'kind': 'user-message', 'content': text},
        ],
      }),
    );
    expect(
      controller.displayItems
          .where((item) => item.content == text)
          .map((item) => item.id),
      [first, second],
    );
    controller.history.mergePage(
      ConversationEventPage.fromJson({
        'events': [
          {'id': first, 'kind': 'user-message', 'content': text},
          {'id': second, 'kind': 'user-message', 'content': text},
        ],
      }),
    );
    expect(
      controller.displayItems
          .where((item) => item.content == text)
          .map((item) => item.id),
      [first, second],
    );
  });

  final correlation = jsonObject(
    jsonDecode(
      File(
        'packages/agentkib_client/fixtures/conversation-input-correlation.json',
      ).readAsStringSync(),
    ),
  );

  Future<void> openClaude(
    String mode, {
    bool running = false,
    bool watch = true,
    ConversationStateStore? store,
  }) async {
    controller.dispose();
    client.state = LiveState.fromJson({
      ...idleLive().json,
      'executionMode': mode,
      if (running) 'status': 'running',
      if (running) 'turnId': 'turn-a',
    });
    final session = testSession(agent: 'claude-code');
    controller =
        store?.acquire(session) ??
        ConversationController(host, session, watch: watch);
    await controller.initialize();
    final ready = Completer<void>();
    void onChange() {
      if (controller.canControl && !ready.isCompleted) ready.complete();
    }

    controller.addListener(onChange);
    client.ready();
    onChange();
    await ready.future;
    controller.removeListener(onChange);
  }

  ControlReceipt fixtureReceipt(String key, String requestId) =>
      ControlReceipt.fromJson({
        ...jsonObject(correlation[key]),
        'requestId': requestId,
        'sessionId': 'session-test',
      });

  void mergeNative(JsonMap row) => controller.history.mergePage(
    ConversationEventPage.fromJson({
      'events': [...client.page.events.map((item) => item.json), row],
    }),
  );

  List<ConversationItem> shown(String text) =>
      controller.displayItems.where((item) => item.content == text).toList();

  testWidgets(
    'keeps a known preview through slow startup and unrelated input',
    (tester) async {
      await openClaude('claude-managed', watch: false);
      client.onSend = () async => ControlResult.fromJson({'accepted': true});
      const input = 'Slow native CLI startup';
      expect((await controller.send(input)).accepted, isTrue);
      final preview = shown(input).single;
      const other = {
        'id': 'unrelated',
        'kind': 'user-message',
        'content': 'Another input',
      };
      client.page = ConversationEventPage.fromJson({
        'events': [...client.page.events.map((item) => item.json), other],
      });
      await controller.readLatestForReceipt();
      await tester.pump(const Duration(seconds: 5));
      expect(shown(input).single.id, preview.id);
      expect(shown('Another input').single.id, 'unrelated');

      mergeNative({'id': preview.id, 'kind': 'user-message', 'content': input});
      final native = shown(input).single;
      expect(native, same(controller.items.last));
      expect(controller.messagePresentationId(native), preview.id);
      expect(client.sends, 1);
    },
  );

  test(
    'keeps an accepted preview after refresh until a cleared history reloads',
    () async {
      await openClaude('claude-managed', watch: false);
      client.onSend = () async => ControlResult.fromJson({'accepted': true});
      const input = 'Accepted before history is reset';
      expect((await controller.send(input)).accepted, isTrue);

      controller.suspend();
      controller.evictHistory();
      client.onEvents = (_) async => throw const ApiException('request_failed');
      await controller.initialize();
      expect(shown(input), hasLength(1));

      client.onEvents = null;
      await controller.initialize();
      expect(shown(input), isEmpty);
      expect(controller.hasSubmittedDrafts, isFalse);
      expect(client.sends, 1);
    },
  );

  test(
    'reopening the same history keeps the accepted preview until its row arrives',
    () async {
      final store = ConversationStateStore(host);
      addTearDown(store.dispose);
      const source = 'aaaaaaaaaaaaaaaaaaaaaa';
      const nativeId = '00000000-0000-4000-8000-000000000001';
      final previous = client.page.events.map((item) => item.json).toList();
      client.page = ConversationEventPage.fromJson({
        'block_source_scope': source,
        'events': previous,
      });
      await openClaude('claude-follower', store: store);
      client.onSend = () async => ControlResult.fromJson({
        'accepted': true,
        'nativeMessageId': nativeId,
      });
      const input = 'Accepted before leaving the page';
      expect((await controller.send(input)).accepted, isTrue);
      final preview = shown(input).single;
      controller.updateDraft('Unsent editor text');
      final session = controller.session;

      store.release(controller);
      expect(store.acquire(session), same(controller));
      client.onEvents = (_) async => throw const ApiException('request_failed');
      await controller.initialize();
      expect(shown(input), hasLength(1));

      client.onEvents = null;
      await controller.initialize();
      expect(shown(input).single.id, preview.id);
      expect(controller.hasSubmittedDrafts, isTrue);

      client.page = ConversationEventPage.fromJson({
        'block_source_scope': source,
        'events': [
          ...previous,
          {'id': nativeId, 'kind': 'user-message', 'content': input},
        ],
      });
      await controller.readLatestForReceipt();
      final native = shown(input).single;
      expect(native.id, nativeId);
      expect(controller.messagePresentationId(native), preview.id);
      expect(controller.hasSubmittedDrafts, isFalse);
      expect(controller.draftText, 'Unsent editor text');
      expect(client.sends, 1);
    },
  );

  test(
    'only a replacement source retires an accepted preview on the same page',
    () async {
      await openClaude('claude-managed', watch: false);
      client.onSend = () async => ControlResult.fromJson({'accepted': true});
      const input = 'Accepted on the first source';
      expect((await controller.send(input)).accepted, isTrue);
      ConversationEventPage withSource(String source) =>
          ConversationEventPage.fromJson({
            'block_source_scope': source,
            'events': [
              {
                'id': 'other',
                'kind': 'user-message',
                'content': 'Other history',
              },
            ],
          });

      client.page = withSource('aaaaaaaaaaaaaaaaaaaaaa');
      await controller.readLatestForReceipt();
      expect(shown(input), hasLength(1));
      client.page = withSource('bbbbbbbbbbbbbbbbbbbbbb');
      await controller.readLatestForReceipt();
      expect(shown(input), isEmpty);
      expect(client.sends, 1);
    },
  );

  test('the 257th handoff retains the loaded reading anchor', () async {
    await openClaude('claude-follower', watch: false);
    final rows = <JsonMap>[];
    late String firstAlias;
    for (var i = 0; i < 257; i++) {
      final id = '00000000-0000-4000-8000-${i.toString().padLeft(12, '0')}';
      client.onSend = () async =>
          ControlResult.fromJson({'accepted': true, 'nativeMessageId': id});
      expect((await controller.send('Terminal input $i')).accepted, isTrue);
      rows.add({
        'id': id,
        'kind': 'user-message',
        'content': 'Terminal input $i',
      });
      controller.history.mergePage(
        ConversationEventPage.fromJson({'events': rows}),
      );
      final visible = controller.displayItems;
      expect(visible.where((item) => item.id == id), hasLength(1));
      if (i == 0) {
        firstAlias = controller.messagePresentationId(
          controller.items.singleWhere((item) => item.id == rows.first['id']),
        );
        expect(firstAlias, startsWith('submitted:'));
      }
      if (i == 255) {
        expect(
          controller.messagePresentationId(
            controller.items.singleWhere((item) => item.id == rows.first['id']),
          ),
          firstAlias,
        );
        controller.readingPosition.itemId = rows.first['id'] as String;
        controller.readingPosition.followLatest = false;
      }
    }
    final first = controller.items.singleWhere(
      (item) => item.id == rows.first['id'],
    );
    expect(first.id, rows.first['id']);
    expect(controller.messagePresentationId(first), firstAlias);
    expect(
      controller.items.any(
        (item) => item.id == controller.readingPosition.itemId,
      ),
      isTrue,
    );
    expect(
      controller.displayItems.where((item) => item.content == first.content),
      hasLength(1),
    );
  });

  test(
    'a verified steer preview stays retired after history eviction',
    () async {
      await openClaude('claude-managed', running: true, watch: false);
      final posted = Completer<ControlContext>();
      final answer = Completer<ControlResult>();
      client.onSteer = (context) {
        posted.complete(context);
        return answer.future;
      };
      const input = 'Already rendered native steer';
      final sending = controller.submitDraft('steer', input);
      final unknown = expectLater(sending, throwsA(isA<ApiException>()));
      final request = await posted.future;
      final id = '00000000-0000-4000-8000-000000000005';
      mergeNative({
        'id': id,
        'kind': 'user-message',
        'content': input,
        'clientUserMessageId': request.requestId,
      });
      expect(
        controller.displayItems
            .where((item) => item.content == input)
            .single
            .id,
        id,
      );
      answer.completeError(
        const ApiException('network_unknown', controlOutcome: 'unknown'),
      );
      await unknown;
      expect(controller.hasUncertainSend, isTrue);
      expect(
        controller.displayItems
            .where((item) => item.content == input)
            .single
            .id,
        id,
      );

      controller.suspend();
      controller.evictHistory();
      client.onReceipt = () async => ControlReceipt.fromJson({'found': false});
      client.page = ConversationEventPage.fromJson({
        'events': [
          {
            'id': 'later',
            'kind': 'user-message',
            'content': 'Later native row',
          },
        ],
        'next_cursor': 'earlier-with-steer',
      });
      await controller.initialize();
      expect(controller.hasUncertainSend, isTrue);
      expect(controller.items.where((item) => item.content == input), isEmpty);
      expect(
        controller.displayItems.where((item) => item.content == input),
        isEmpty,
      );
      expect(controller.trackedUncertainSendRequestIds, [request.requestId]);
    },
  );

  for (final historyFirst in [false, true]) {
    test(
      'bridge hands off one input with history first = $historyFirst',
      () async {
        await openClaude('claude-follower');
        const input = 'Inspect the attached diagram.';
        client.onSend = () async => throw const ApiException(
          'network_unknown',
          controlOutcome: 'unknown',
        );
        await sendWithoutReceipt(input);
        final preview = controller.displayItems.last;
        final requestId = controller.trackedUncertainSendRequestIds.single;
        final receipt = fixtureReceipt('terminalReceipt', requestId);
        final nativeId = jsonObject(receipt.json['ack'])['nativeMessageId'];
        final row = {
          'id': nativeId,
          'kind': 'user-message',
          'content': input,
          'images': [
            {'id': 'test-image', 'mime': 'image/png'},
          ],
        };
        client.onReceipt = () async => receipt;
        if (historyFirst) mergeNative(row);
        await controller.reconcile();
        expect(
          controller.displayItems.where((item) => item.content == input),
          hasLength(1),
        );
        if (!historyFirst) {
          mergeNative(row);
        }
        final native = controller.displayItems.last;
        expect(native.id, nativeId);
        expect(native.images.single.id, 'test-image');
        expect(controller.messagePresentationId(native), preview.id);
        expect(controller.hasUncertainSend, isFalse);
        expect(client.sends, 1);
      },
    );
  }

  test('managed steer replaces the preview before its post returns', () async {
    await openClaude('claude-managed', running: true);
    final sent = Completer<ControlContext>();
    final result = Completer<ControlResult>();
    client.onSteer = (context) {
      sent.complete(context);
      return result.future;
    };
    final row = jsonObject(correlation['managedInsertion']);
    final input = row['content']! as String;
    final sending = controller.submitDraft('steer', input);
    final request = await sent.future;
    final preview = controller.displayItems.last;
    expect(controller.draftSendingFor(preview), isTrue);
    mergeNative({...row, 'clientUserMessageId': request.requestId});
    expect(
      controller.displayItems.where((item) => item.content == input),
      hasLength(1),
    );
    expect(
      controller.messagePresentationId(controller.displayItems.last),
      preview.id,
    );
    result.complete(ControlResult.fromJson({'accepted': true}));
    await sending;
    expect(controller.displayItems.last.id, row['id']);
    expect(controller.draftSendingFor(controller.displayItems.last), isFalse);
  });

  test(
    'accepted steer hands off to history without removing the preview',
    () async {
      await openClaude('claude-managed', running: true);
      final row = jsonObject(correlation['managedInsertion']);
      final input = row['content']! as String;
      ControlContext? request;
      client.onSteer = (context) async {
        request = context;
        return ControlResult.fromJson({'accepted': true});
      };
      final read = Completer<ConversationEventPage>();
      client.onEvents = (_) => read.future;
      final sending = controller.submitDraft('steer', input);
      final preview = controller.displayItems.last;
      expect((await sending).accepted, isTrue);
      expect(controller.displayItems.last.id, preview.id);
      final displayed = Completer<void>();
      void onChange() {
        if (controller.displayItems.last.id == row['id'] &&
            !displayed.isCompleted) {
          displayed.complete();
        }
      }

      controller.addListener(onChange);
      read.complete(
        ConversationEventPage.fromJson({
          'events': [
            ...client.page.events.map((item) => item.json),
            {...row, 'clientUserMessageId': request!.requestId},
          ],
        }),
      );
      await displayed.future;
      controller.removeListener(onChange);
      expect(
        controller.displayItems.where((item) => item.content == input),
        hasLength(1),
      );
      expect(
        controller.messagePresentationId(controller.displayItems.last),
        preview.id,
      );
    },
  );

  test(
    'accepted bridge reads its scoped receipt once without replaying the post',
    () async {
      await openClaude('claude-follower');
      const input = 'Bridge message';
      final receiptRead = Completer<String>();
      final heldReceipt = Completer<ControlReceipt>();
      client.onSend = () async => ControlResult.fromJson({'accepted': true});
      client.onReceiptRequest = (id) {
        receiptRead.complete(id);
        return heldReceipt.future;
      };
      expect((await controller.send(input)).accepted, isTrue);
      final requestId = await receiptRead.future;
      final preview = controller.displayItems.last;
      final receipt = fixtureReceipt('terminalReceipt', requestId);
      final nativeId = jsonObject(receipt.json['ack'])['nativeMessageId'];
      final changed = Completer<void>();
      void onChange() {
        if (!changed.isCompleted) changed.complete();
      }

      controller.addListener(onChange);
      heldReceipt.complete(receipt);
      await changed.future;
      controller.removeListener(onChange);
      expect(controller.hasSubmittedDrafts, isTrue);
      expect(shown(input).single.id, preview.id);
      controller.suspend();
      await controller.initialize();
      expect(shown(input).single.id, preview.id);
      mergeNative({'id': nativeId, 'kind': 'user-message', 'content': input});
      expect(
        controller.displayItems.where((item) => item.content == input),
        hasLength(1),
      );
      expect(
        controller.messagePresentationId(controller.displayItems.last),
        preview.id,
      );
      expect(client.receiptReads, [requestId]);
      expect(client.sends, 1);
    },
  );

  test(
    'steer keeps its accepted outcome when the extra history read fails',
    () async {
      await openClaude('claude-managed', running: true);
      client.onSteer = (_) async => ControlResult.fromJson({'accepted': true});
      final history = Completer<ConversationEventPage>();
      client.onEvents = (_) => history.future;
      final readFailureFinished = Completer<void>();
      const input = 'Legacy untagged insertion';
      final result = await controller.submitDraft('steer', input);
      expect(controller.displayItems.last.content, input);
      void onChange() {
        if (!controller.hasSubmittedDrafts &&
            !readFailureFinished.isCompleted) {
          readFailureFinished.complete();
        }
      }

      controller.addListener(onChange);
      history.completeError(const ApiException('request_failed'));
      await readFailureFinished.future;
      controller.removeListener(onChange);
      expect(result.accepted, isTrue);
      expect(controller.error, isNull);
      expect(controller.hasUncertainSend, isFalse);
      expect(
        controller.displayItems.any((item) => item.content == input),
        isFalse,
      );
    },
  );

  for (final suspend in [false, true]) {
    testWidgets('cancels the outstanding preview read (suspend: $suspend)', (
      tester,
    ) async {
      await openClaude('claude-follower', watch: false);
      final held = Completer<ControlReceipt>();
      late String requestId;
      client.onSend = () async => ControlResult.fromJson({'accepted': true});
      client.onReceiptRequest = (id) {
        requestId = id;
        return held.future;
      };
      const input = 'Still awaiting the bridge receipt';
      expect((await controller.send(input)).accepted, isTrue);
      final token = client.handoffCancellation!;
      expect(token.isCancelled, isFalse);
      expect(controller.displayItems.last.content, input);
      if (suspend) {
        controller.suspend();
        await tester.pump();
      } else {
        await tester.pump(const Duration(milliseconds: 1999));
        expect(token.isCancelled, isFalse);
        await tester.pump(const Duration(milliseconds: 1));
      }
      expect(token.isCancelled, isTrue);
      expect(
        controller.displayItems.where((item) => item.content == input),
        isEmpty,
      );
      held.complete(fixtureReceipt('terminalReceipt', requestId));
      await tester.pump();
      expect(controller.hasSubmittedDrafts, isFalse);
      expect(controller.hasUncertainSend, isFalse);
      expect(client.sends, 1);
    });
  }

  test(
    'an accepted bridge receipt without the new field keeps legacy behavior',
    () async {
      await openClaude('claude-follower', watch: false);
      const input = 'Legacy bridge input';
      client.onSend = () async => throw const ApiException(
        'network_unknown',
        controlOutcome: 'unknown',
      );
      await sendWithoutReceipt(input);
      final requestId = controller.trackedUncertainSendRequestIds.single;
      client.onReceipt = () async => ControlReceipt.fromJson({
        ...fixtureReceipt('terminalReceipt', requestId).json,
        'ack': {'accepted': true},
      });
      await controller.reconcile();
      expect(controller.hasUncertainSend, isFalse);
      expect(
        controller.displayItems.any((item) => item.content == input),
        isFalse,
      );
      expect(client.receiptReads, [requestId]);
      expect(client.sends, 1);
    },
  );

  test(
    'a bridge receipt for a different session cannot claim a matching row',
    () async {
      await openClaude('claude-follower');
      const input = 'Bridge message';
      client.onSend = () async => throw const ApiException(
        'network_unknown',
        controlOutcome: 'unknown',
      );
      await sendWithoutReceipt(input);
      final preview = controller.displayItems.last;
      final requestId = controller.trackedUncertainSendRequestIds.single;
      final receipt = fixtureReceipt('terminalReceipt', requestId);
      final nativeId = jsonObject(receipt.json['ack'])['nativeMessageId'];
      final row = {'id': nativeId, 'kind': 'user-message', 'content': input};
      client.onReceipt = () async => ControlReceipt.fromJson({
        ...receipt.json,
        'sessionId': 'unrelated-session',
      });
      mergeNative(row);
      await controller.reconcile();
      expect(controller.hasUncertainSend, isTrue);
      expect(controller.messagePresentationId(controller.items.last), nativeId);
      expect(
        controller.displayItems.where((item) => item.content == input),
        hasLength(2),
      );
      client.onReceipt = () async => receipt;
      await controller.reconcile();
      expect(
        controller.displayItems.where((item) => item.content == input),
        hasLength(1),
      );
      expect(
        controller.messagePresentationId(controller.items.last),
        preview.id,
      );
    },
  );

  test(
    'an unknown slash result stays unknown when its native ID is null',
    () async {
      await openClaude('claude-managed');
      const input = '/compact';
      client.onSend = () async => throw const ApiException(
        'network_unknown',
        controlOutcome: 'unknown',
      );
      await sendWithoutReceipt(input);
      final requestId = controller.trackedUncertainSendRequestIds.single;
      client.onReceipt = () async =>
          fixtureReceipt('pendingReceipt', requestId);
      await controller.reconcile();
      expect(controller.displayItems.last.content, input);
      client.onReceipt = () async =>
          fixtureReceipt('exitedWriterReceipt', requestId);
      await controller.reconcile();
      expect(
        controller.displayItems.any((item) => item.content == input),
        isFalse,
      );
      expect(controller.trackedUncertainSendRequestIds, [requestId]);
      expect(controller.hasUncertainSend, isTrue);
      expect(controller.canSubmitDraft('send', text: input), isFalse);
      client.onReceipt = () async => ControlReceipt.fromJson({
        ...fixtureReceipt('exitedWriterReceipt', requestId).json,
        'status': 'accepted',
        'ack': {'accepted': true, 'nativeMessageId': null},
      });
      await controller.reconcile();
      expect(controller.hasUncertainSend, isFalse);
      expect(
        controller.displayItems.any((item) => item.content == input),
        isFalse,
      );
      expect(client.sends, 1);
    },
  );

  test(
    'a late accepted receipt preserves a reselected history reference',
    () async {
      final unchanged = _reference('unchanged');
      final reselected = _reference('reselected');
      await controller.addReference(unchanged);
      await controller.addReference(reselected);
      await sendWithoutReceipt('First draft');

      controller.removeReference(reselected);
      controller.updateDraft('Next draft');
      await controller.addReference(reselected);
      await controller.reconcile();

      expect(controller.draftText, 'Next draft');
      expect(controller.references.map((item) => item.json), [reselected.json]);
      expect(controller.resolvedReferences.map((item) => item.reference.json), [
        reselected.json,
      ]);
      expect(controller.validDraft('Next draft'), isTrue);
      expect(client.sends, 1);
      expect(client.receiptReads, ['original-send']);
    },
  );

  test(
    'a late accepted receipt preserves a reselected workspace resource',
    () async {
      controller.toggleResource('unchanged');
      controller.toggleResource('reselected');
      await sendWithoutReceipt('First draft');

      controller.updateDraft('Next draft');
      controller.toggleResource('reselected');
      await controller.reconcile();

      expect(controller.draftText, 'Next draft');
      expect(controller.resourceIds, ['reselected']);
      expect(client.sends, 1);
      expect(client.receiptReads, ['original-send']);
    },
  );

  test(
    'a late accepted receipt keeps text when the same payload was reselected',
    () async {
      const text = 'Please check this resource';
      controller.toggleResource('resource');
      await sendWithoutReceipt(text);

      controller.updateDraft(text);
      controller.toggleResource('resource');
      await controller.reconcile();

      expect(controller.draftText, text);
      expect(controller.acknowledgedDraft, isNull);
      expect(controller.resourceIds, ['resource']);
      expect(client.sends, 1);
    },
  );

  test(
    'in-flight reference resolution does not restore a sent selection',
    () async {
      await controller.addReference(_reference('original'));
      await sendWithoutReceipt('First draft');

      final receipt = Completer<ControlReceipt>();
      client.onReceipt = () => receipt.future;
      final reconciling = controller.reconcile();
      expect(client.receiptReads, ['original-send']);
      controller.updateDraft('Next draft');
      final resolving = Completer<List<HistoryReference>>();
      final recheck = Completer<HistoryReferencesResult>();
      client.onResolve = (values) {
        resolving.complete(values);
        return recheck.future;
      };
      final next = _reference('next');
      final selecting = controller.addReference(next);
      final request = await resolving.future;
      expect(request.map((item) => item.recordId), ['next']);

      receipt.complete(_accepted());
      await reconciling;
      expect(controller.references, isEmpty);
      recheck.complete(_resolved(request));
      await selecting;

      expect(controller.references.map((item) => item.json), [next.json]);
      expect(controller.resolvedReferences.map((item) => item.reference.json), [
        next.json,
      ]);
      expect(controller.draftText, 'Next draft');
      expect(client.sends, 1);
    },
  );
}

HistoryReference _reference(String id) => HistoryReference(
  location: HistoryLocation(
    sessionId: 'source-session',
    recordId: id,
    chunkId: 'source-chunk',
    sourceRevision: 'source-revision',
  ),
  start: 0,
  end: 1,
  contentHash: 'a' * 64,
);

ControlReceipt _accepted() => ControlReceipt.fromJson({
  'found': true,
  'requestId': 'original-send',
  'sessionId': 'session-test',
  'operation': 'send',
  'status': 'accepted',
});

HistoryReferencesResult _resolved(List<HistoryReference> values) =>
    HistoryReferencesResult.fromJson({
      'references': [
        for (final value in values)
          {
            'reference': value.json,
            'content': 'x',
            'title': 'Source',
            'agent': 'codex',
            'kind': 'agent-message',
          },
      ],
    });

class _DraftClient extends FakeHostClient {
  _DraftClient(super.connection) {
    identity = Access.fromJson({
      ...identity!.json,
      'historySearch': true,
      'historySearchScope': 'draft-scope',
      'device': {
        ...jsonObject(identity!.json['device']),
        'advancedControl': true,
      },
    });
    onSend = () async => throw const ApiException(
      'network_unknown',
      controlOutcome: 'unknown',
      requestId: 'original-send',
    );
  }

  Future<ControlReceipt> Function()? onReceipt;
  Future<ControlReceipt> Function(String)? onReceiptRequest;
  CancellationToken? handoffCancellation;
  Future<ControlResult> Function(ControlContext)? onSteer;
  Future<HistoryReferencesResult> Function(List<HistoryReference>)? onResolve;
  final receiptReads = <String>[];

  final deleted = <String>[];

  @override
  Future<ControlResult> sessionAction(
    String operation,
    ControlContext context, {
    String agent = 'codex',
    JsonMap parameters = const {},
  }) {
    expect(operation, 'steer');
    return onSteer!(context);
  }

  @override
  Future<void> deleteAttachment(
    String sessionId,
    String id, {
    String? version,
  }) async {
    deleted.add(id);
  }

  @override
  Future<ControlReceipt> receipt(String requestId) async {
    receiptReads.add(requestId);
    return onReceiptRequest?.call(requestId) ??
        onReceipt?.call() ??
        _accepted();
  }

  @override
  Future<ControlReceipt> handoffReceipt(
    String requestId,
    CancellationToken cancellation,
  ) {
    handoffCancellation = cancellation;
    return receipt(requestId);
  }

  @override
  Future<ConversationEventPage> handoffEvents(
    String sessionId,
    CancellationToken cancellation,
  ) {
    handoffCancellation = cancellation;
    return events(sessionId);
  }

  @override
  Future<HistoryReferencesResult> historyReferences(
    List<HistoryReference> values,
  ) async => onResolve?.call(values) ?? _resolved(values);

  @override
  Future<SessionCapabilities> sessionCapabilities(
    String sessionId, {
    String agent = 'codex',
  }) async => SessionCapabilities.fromJson({
    'sessionId': sessionId,
    'features': {
      'resources': {'available': true},
      'steer': {'available': true},
      'attachments': {
        'available': true,
        'attachmentKinds': {'image': true},
      },
    },
  });
}
