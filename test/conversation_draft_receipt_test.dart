import 'dart:async';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/conversations/conversation_controller.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

void main() {
  late MemorySecrets secrets;
  late HostRepository host;
  late _DraftClient client;
  late ConversationController controller;

  setUp(() async {
    secrets = MemorySecrets();
    host = HostRepository(
      secrets,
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
  });

  Future<void> sendWithoutReceipt(String text) async {
    controller.updateDraft(text);
    await expectLater(controller.send(text), throwsA(isA<ApiException>()));
    expect(controller.hasUncertainSend, isTrue);
  }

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
    });
    onSend = () async => throw const ApiException(
      'network_unknown',
      controlOutcome: 'unknown',
      requestId: 'original-send',
    );
  }

  Future<ControlReceipt> Function()? onReceipt;
  Future<HistoryReferencesResult> Function(List<HistoryReference>)? onResolve;
  final receiptReads = <String>[];

  final deleted = <String>[];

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
    return onReceipt?.call() ?? _accepted();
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
      'attachments': {
        'available': true,
        'attachmentKinds': {'image': true},
      },
    },
  });
}
