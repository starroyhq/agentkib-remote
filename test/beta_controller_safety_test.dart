import 'dart:async';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/conversations/conversation_controller.dart';
import 'package:agentkib_remote/core/diagnostics.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

UploadedAttachment _attachment(String id, {String version = 'v1'}) =>
    UploadedAttachment.fromJson({
      'id': id,
      'version': version,
      'name': 'synthetic.txt',
      'mime': 'text/plain',
      'size': 10,
    });

SessionSettings _settings({
  int revision = 1,
  String model = 'synthetic-model',
}) => SessionSettings.fromJson({
  'sessionId': 'session-test',
  'revision': revision,
  'available': true,
  'applicationStatus': 'applied',
  'current': {'modelId': model, 'effort': 'medium'},
});

final _usage = <String, Object?>{
  'available': true,
  'state': 'ready',
  'reason': 'Synthetic report',
  'usedTokens': 20,
  'totalTokens': 50,
  'contextWindow': 100,
  'percent': 20.0,
  'reportGeneration': 1,
  'reportId': 2,
  'updatedAt': '2026-10-10T00:00:00Z',
};

Future<void> _settle() => Future<void>.delayed(Duration.zero);

class _SafetyClient extends FakeHostClient {
  _SafetyClient(super.connection);

  SessionSettings settingsValue = _settings();
  Future<SessionSettings> Function()? onSettings;
  String? catalogTitle;

  @override
  Future<ConversationCatalog> catalog() async {
    final value = await super.catalog();
    if (catalogTitle == null) return value;
    return ConversationCatalog.fromJson({
      ...value.json,
      'sessions': [
        {...testSession().json, 'title': catalogTitle},
      ],
    });
  }

  Future<List<UploadedAttachment>> Function()? onAttachments;
  Future<List<PendingControl>> Function()? onReconcilePending;
  ControlReceipt receiptValue = ControlReceipt.fromJson({'found': false});
  List<UploadedAttachment> availableAttachments = [];
  int attachmentReads = 0, managedActions = 0;

  @override
  Future<SessionCapabilities> sessionCapabilities(
    String sessionId, {
    String agent = 'codex',
  }) async => SessionCapabilities.fromJson({
    'sessionId': sessionId,
    'features': {
      'settings': {'available': true},
      'attachments': {'available': true},
    },
  });

  @override
  Future<SessionSettings> sessionSettings(
    String sessionId, {
    String agent = 'codex',
  }) async => onSettings == null ? settingsValue : onSettings!();

  @override
  Future<ControlReceipt> receipt(String requestId) async => receiptValue;

  @override
  Future<List<PendingControl>> reconcilePending() async =>
      onReconcilePending == null ? pending : onReconcilePending!();

  @override
  Future<List<UploadedAttachment>> attachments(String sessionId) async {
    attachmentReads++;
    return onAttachments == null ? availableAttachments : onAttachments!();
  }

  @override
  Future<void> deleteAttachment(
    String sessionId,
    String attachmentId, {
    String? version,
  }) async {}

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
    managedActions++;
    return ControlResult.fromJson({'accepted': true, 'reconciled': true});
  }
}

void main() {
  late HostRepository host;
  late AppDiagnostics diagnostics;
  late _SafetyClient client;
  late ConversationController controller;

  setUp(() async {
    diagnostics = AppDiagnostics();
    host = HostRepository(
      MemorySecrets(),
      diagnostics: diagnostics,
      clientFactory: (connection, _, _) => client = _SafetyClient(connection),
    );
    await host.connect('https://synthetic.example.test');
    controller = ConversationController(host, testSession());
  });

  tearDown(() {
    controller.dispose();
    host.dispose();
    diagnostics.dispose();
  });

  Future<void> ready() async {
    await controller.initialize();
    client.ready();
    await _settle();
  }

  Future<void> unknownDraft() async {
    await ready();
    controller.attachments = [_attachment('ref-1')];
    controller.updateDraft('Original draft');
    client.onSend = () async {
      client.pending = [
        const PendingControl(
          requestId: 'unknown-1',
          kind: 'send',
          sessionId: 'session-test',
        ),
      ];
      throw const ApiException(
        'network_unknown',
        controlOutcome: 'unknown',
        requestId: 'unknown-1',
      );
    };
    await expectLater(
      controller.send(controller.draftText),
      throwsA(isA<ApiException>()),
    );
    controller.suspend();
    await ready();
    expect(controller.hasUncertainSend, isTrue);
    expect(controller.draftText, isEmpty);
    expect(controller.attachments, isEmpty);
    expect(controller.displayItems.last.content, 'Original draft');
    expect(controller.canSubmitDraft('send', text: 'Original draft'), isFalse);
    expect(controller.canSubmitDraft('send', text: 'Independent draft'), isTrue);
    expect(client.attachmentReads, 0);
    expect(client.sends, 1);
  }

  void resolvedReceipt({String status = 'not-dispatched'}) {
    client.pending = [];
    client.receiptValue = ControlReceipt.fromJson({
      'found': true,
      'requestId': 'unknown-1',
      'sessionId': 'session-test',
      'operation': 'send',
      'status': status,
    });
  }

  for (final automatic in [false, true]) {
    test(
      '${automatic ? 'event' : 'manual'} receipt reconciliation validates expired attachments before unlocking',
      () async {
        await unknownDraft();
        resolvedReceipt();
        final checked = Completer<List<UploadedAttachment>>();
        client.onAttachments = () => checked.future;
        Future<void>? flight;
        if (automatic) {
          client.updates.add(
            ConversationUpdate(
              state: ConversationState(
                sessionId: 'session-test',
                live: client.state,
                ready: true,
              ),
              event: const HostEvent(
                type: 'control-changed',
                data: {'sessionId': 'session-test'},
              ),
            ),
          );
        } else {
          flight = controller.reconcile();
        }
        await _settle();
        if (automatic) await _settle();
        expect(controller.pending, isEmpty);
        expect(controller.hasUncertainSend, isFalse);
        expect(controller.reconciling, isTrue);
        expect(controller.acting, isFalse);
        expect(client.attachmentReads, 1);
        expect(controller.hasPendingAttachmentValidation, isTrue);
        expect(controller.canSubmitDraft('send'), isFalse);
        await expectLater(
          controller.send(controller.draftText),
          throwsA(
            isA<ApiException>().having(
              (e) => e.controlOutcome,
              'controlOutcome',
              'not-dispatched',
            ),
          ),
        );
        expect(client.sends, 1);
        checked.complete([_attachment('ref-1', version: 'v2')]);
        await flight;
        await _settle();
        expect(controller.reconciling, isFalse);
        expect(controller.hasPendingAttachmentValidation, isFalse);
        expect(controller.invalidAttachmentIds, {'ref-1'});
        expect(controller.canSubmitDraft('send'), isFalse);
        expect(
          controller.composerAvailability,
          ComposerAvailability.invalidAttachments,
        );
        expect(controller.draftText, 'Original draft');
        await expectLater(
          controller.send(controller.draftText),
          throwsA(isA<ApiException>()),
        );
        expect(client.sends, 1);
      },
    );
  }

  test(
    'pending attachment validation blocks only drafts using those attachments while allowing an independent plain-text draft',
    () async {
      await unknownDraft();
      resolvedReceipt();
      final checked = Completer<List<UploadedAttachment>>();
      client.onAttachments = () => checked.future;
      final flight = controller.reconcile();
      await _settle();

      // Draft still referencing ref-1 cannot submit while revalidation is in flight.
      expect(controller.hasUncertainSend, isFalse);
      expect(controller.reconciling, isTrue);
      expect(controller.hasPendingAttachmentValidation, isTrue);
      expect(controller.canSubmitDraft('send'), isFalse);

      // Removing the pending-revalidation attachment unlocks an independent plain-text draft immediately.
      await controller.removeAttachment(_attachment('ref-1'));
      controller.updateDraft('Independent plain-text draft');
      expect(controller.hasPendingAttachmentValidation, isFalse);
      expect(controller.canSubmitDraft('send'), isTrue);

      client.onSend = null;
      final result = await controller.send('Independent plain-text draft');
      expect(result.accepted, isTrue);
      expect(client.sends, 2);

      // Completing the earlier attachment read does not taint the cleared draft.
      checked.complete([]);
      await flight;
      await _settle();
      expect(controller.invalidAttachmentIds, isEmpty);
      expect(controller.hasPendingAttachmentValidation, isFalse);
    },
  );

  test(
    'attachment validation failure stays closed until a valid reread',
    () async {
      await unknownDraft();
      resolvedReceipt();
      client.onAttachments = () async =>
          throw const ApiException('network_error');
      await controller.reconcile();
      expect(controller.invalidAttachmentIds, {'ref-1'});
      expect(controller.canSubmitDraft('send'), isFalse);
      expect(controller.error, isA<ApiException>());
      client.onAttachments = null;
      client.availableAttachments = [_attachment('ref-1')];
      await controller.reconcile();
      expect(controller.invalidAttachmentIds, isEmpty);
      expect(controller.canSubmitDraft('send'), isTrue);
      expect(client.sends, 1);
    },
  );

  test(
    'accepted receipt validates only attachments added after submission',
    () async {
      await unknownDraft();
      // Draft state can change while a receipt is pending; acknowledgement owns
      // only the submitted snapshot, never the subsequent draft.
      controller.updateDraft('Subsequent draft');
      controller.attachments = [
        ...controller.attachments,
        _attachment('ref-2'),
      ];
      resolvedReceipt(status: 'accepted');
      client.availableAttachments = [_attachment('ref-2')];
      await controller.reconcile();
      expect(controller.attachments.map((item) => item.id), ['ref-2']);
      expect(controller.draftText, 'Subsequent draft');
      expect(controller.invalidAttachmentIds, isEmpty);
      expect(controller.canSubmitDraft('send'), isTrue);
      expect(client.attachmentReads, 1);
      expect(client.sends, 1);
    },
  );

  test(
    'late attachment validation cannot contaminate a resumed page',
    () async {
      await unknownDraft();
      resolvedReceipt();
      final oldRead = Completer<List<UploadedAttachment>>();
      client.onAttachments = () => oldRead.future;
      final flight = controller.reconcile();
      await _settle();
      controller.suspend();
      client.onAttachments = null;
      client.availableAttachments = [_attachment('ref-1')];
      await ready();
      oldRead.complete([]);
      await flight;
      expect(controller.invalidAttachmentIds, isEmpty);
      expect(controller.canSubmitDraft('send'), isTrue);
      expect(client.sends, 1);
    },
  );

  test(
    'managed reconciliation also validates references after clearing receipts',
    () async {
      client.state = LiveState.fromJson({
        ...idleLive().json,
        'executionMode': 'codex-managed',
      });
      await unknownDraft();
      client.receiptValue = ControlReceipt.fromJson({
        'found': true,
        'requestId': 'unknown-1',
        'sessionId': 'session-test',
        'operation': 'send',
        'status': 'not-dispatched',
      });
      client.onReconcilePending = () async => client.pending = [];
      final checked = Completer<List<UploadedAttachment>>();
      client.onAttachments = () => checked.future;
      final flight = controller.reconcileManaged();
      await _settle();
      expect(controller.hasUncertainSend, isFalse);
      expect(controller.pending, isEmpty);
      expect(controller.acting, isTrue);
      expect(client.managedActions, 0);
      checked.complete([]);
      await flight;
      expect(client.attachmentReads, greaterThan(0));
      expect(controller.invalidAttachmentIds, {'ref-1'});
      expect(client.managedActions, 1);
      expect(client.sends, 1);
    },
  );

  test(
    'settings are read again once idle at a newer revision, never while streaming',
    () async {
      var reads = 0;
      client.onSettings = () async {
        reads++;
        return reads == 1
            ? _settings(model: 'before-turn')
            : _settings(revision: 3, model: 'after-turn');
      };
      await ready();
      await _settle();
      expect(reads, 1);
      expect(controller.effectiveSettings!.current.modelId, 'before-turn');
      // A turn runs: its revisions say nothing about the settings.
      client.state = LiveState.fromJson({
        ...idleLive(2).json,
        'status': 'running',
        'turnId': 'turn-1',
      });
      client.ready();
      await _settle();
      expect(reads, 1);
      // Settings cannot change mid-turn, so the last read still names the
      // model; whether a pending choice took effect is not claimed.
      final during = controller.effectiveSettings!;
      expect(during.current.modelId, 'before-turn');
      expect(during.applicationStatus, isNull);
      // Idle again at a newer revision, with no settings in the live state.
      client.state = idleLive(3);
      client.ready();
      await _settle();
      await _settle();
      expect(reads, 2);
      expect(controller.effectiveSettings!.current.modelId, 'after-turn');
      // The same revision is not read twice.
      client.ready();
      await _settle();
      expect(reads, 2);
    },
  );

  test('the title follows the catalog after a rename', () async {
    await ready();
    expect(controller.title, 'Synthetic conversation');
    client.catalogTitle = 'Renamed elsewhere';
    await host.refresh();
    expect(controller.title, 'Renamed elsewhere');
    // The summary the page opened with is unchanged.
    expect(controller.session.title, 'Synthetic conversation');
  });

  test('newer settings response wins within one live revision', () async {
    await ready();
    final oldRead = Completer<SessionSettings>();
    client.onSettings = () => oldRead.future;
    final oldFlight = controller.refreshSettings();
    client.onSettings = () async => _settings(model: 'newer-model');
    await controller.refreshSettings();
    oldRead.complete(_settings(model: 'older-model'));
    await oldFlight;
    expect(controller.effectiveSettings!.current.modelId, 'newer-model');
  });

  test(
    'settings reject a stale revision and prefer current embedded state',
    () async {
      await ready();
      client.settingsValue = _settings(model: 'http-model');
      await controller.refreshSettings();
      controller.live = LiveState.fromJson({
        ...idleLive(2).json,
        'settings': _settings(revision: 2, model: 'live-model').json,
      });
      expect(controller.effectiveSettings!.current.modelId, 'live-model');
      controller.live = idleLive(2);
      expect(controller.effectiveSettings, isNull);
      client.settingsValue = _settings(revision: 2, model: 'updated-http');
      await controller.refreshSettings();
      expect(controller.effectiveSettings!.current.modelId, 'updated-http');
    },
  );

  for (final malformed in <String, Object?>{
    'sessionId': 1,
    'revision': 'one',
    'current': [],
    'applicationStatus': 1,
  }.entries) {
    test(
      'invalid settings ${malformed.key} cannot escape optional refresh',
      () async {
        client.settingsValue = SessionSettings.fromJson({
          ..._settings().json,
          malformed.key: malformed.value,
        });
        await ready();
        expect(controller.items, isNotEmpty);
        expect(controller.canSend, isTrue);
        expect(controller.error, isNull);
        expect(controller.effectiveSettings, isNull);
        expect(diagnostics.exportJson(), contains('invalidData'));
      },
    );
  }

  test(
    'malformed live settings fall back to validated HTTP settings',
    () async {
      await ready();
      for (final invalid in <Object?>[
        [],
        {
          ..._settings().json,
          'current': {'effort': 5},
        },
        {
          ..._settings().json,
          'current': {'modelId': true},
        },
        {..._settings().json, 'sessionId': 'other-session'},
      ]) {
        controller.live = LiveState.fromJson({
          ...idleLive().json,
          'settings': invalid,
        });
        final safe = controller.effectiveSettings!;
        expect(safe.current.modelId, 'synthetic-model');
        expect(safe.current.effort, 'medium');
        expect(safe.applicationStatus, 'applied');
      }
    },
  );

  test(
    'settings read begun before a live revision change cannot publish',
    () async {
      await ready();
      final read = Completer<SessionSettings>();
      client.onSettings = () => read.future;
      final flight = controller.refreshSettings();
      controller.live = idleLive(2);
      read.complete(_settings());
      await flight;
      expect(controller.effectiveSettings, isNull);
    },
  );

  test(
    'usage prefers direct report then safely falls back to embedded settings',
    () async {
      await ready();
      controller.live = LiveState.fromJson({
        ...idleLive().json,
        'usage': {..._usage, 'usedTokens': 30},
        'settings': {'usage': _usage},
      });
      expect(controller.effectiveUsage!.usedTokens, 30);
      controller.live = LiveState.fromJson({
        ...idleLive().json,
        'usage': {'usedTokens': []},
        'settings': {'usage': _usage},
      });
      final safe = controller.effectiveUsage!;
      expect(safe.usedTokens, 20);
      expect(safe.contextWindow, 100);
      expect(safe.reportGeneration, 1);
      expect(safe.reportId, 2);
      expect(safe.json['updatedAt'], _usage['updatedAt']);
    },
  );

  for (final field in [
    'state',
    'reason',
    'usedTokens',
    'totalTokens',
    'contextWindow',
    'percent',
    'reportGeneration',
    'reportId',
    'updatedAt',
  ]) {
    test('malformed usage $field stays unavailable without throwing', () async {
      await ready();
      controller.live = LiveState.fromJson({
        ...idleLive().json,
        'usage': {..._usage, field: []},
        'settings': [],
      });
      expect(controller.effectiveUsage, isNull);
      expect(controller.canSend, isTrue);
    });
  }
}
