import 'dart:async';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/conversations/conversation_screen.dart';
import 'package:agentkib_remote/conversations/conversation_controller.dart';
import 'package:agentkib_remote/conversations/conversation_state_store.dart';
import 'package:agentkib_remote/core/strings.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:agentkib_remote/ui/pickers.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';
import 'support/sheet_actions.dart';

JsonMap _settings({String? selected, int revision = 1}) => {
  'sessionId': 'session-test',
  'available': true,
  'revision': revision,
  'current': {'modelId': 'model-a', 'mode': 'default'},
  'selected': {'mode': ?selected},
  'writable': {
    'mode': {'available': true},
  },
  'options': {
    'collaborationModes': [
      {'id': 'default', 'name': 'Default'},
      {'id': 'plan', 'name': 'Plan'},
    ],
  },
};

LiveState _live({
  String? selected,
  int revision = 1,
  bool identifiedSummary = false,
}) => LiveState.fromJson({
  ...idleLive(revision).json,
  'settings': {
    if (identifiedSummary) 'sessionId': 'session-test',
    'revision': revision,
    'current': {'model': 'model-a', 'mode': 'default'},
    'selected': {'mode': ?selected},
    'applicationStatus': 'confirmed',
  },
});

JsonMap _dshSettings(int revision) => {
  'sessionId': 'session-test',
  'available': true,
  'revision': revision,
  'current': {
    'modelId': 'model-a',
    'effort': 'low',
    'policyId': 'workspace-write',
  },
  'writable': {
    'policy': {'available': true},
    for (final field in ['model', 'effort'])
      field: {'available': false, 'reason': 'session-busy'},
  },
  'options': {
    'models': [
      {
        'id': 'model-a',
        'name': 'Model A',
        'efforts': ['minimal', 'low', 'medium', 'high', 'max'],
      },
    ],
    'policies': [
      {'id': 'read-only', 'name': 'Read only'},
      {'id': 'workspace-write', 'name': 'Workspace write'},
    ],
  },
};

/// A computer whose conversation may switch its next-turn settings.
class _PlanClient extends FakeHostClient {
  _PlanClient(super.connection, {required this.read}) {
    identity = Access.fromJson({
      ...approvedAccess().json,
      'device': {
        ...approvedAccess().device!.json,
        'accessMode': 'scoped',
        'settings': true,
        'advancedControl': false,
      },
    });
  }

  JsonMap read;
  int reads = 0;
  bool failNextRead = false;
  bool failSettings = false;
  final actions = <JsonMap>[];

  @override
  Future<SessionCapabilities> sessionCapabilities(
    String sessionId, {
    String agent = 'codex',
  }) async => SessionCapabilities.fromJson({
    'sessionId': sessionId,
    'features': {
      'send': {'available': true},
      'settings': {'available': true},
    },
  });

  @override
  Future<SessionSettings> sessionSettings(
    String sessionId, {
    String agent = 'codex',
  }) async {
    reads++;
    if (failNextRead) {
      failNextRead = false;
      throw const ApiException('network_error');
    }
    return SessionSettings.fromJson(read);
  }

  JsonMap modelReceipt = const {'found': false};

  @override
  Future<ControlReceipt> receipt(String requestId) async =>
      ControlReceipt.fromJson(modelReceipt);

  JsonMap Function(JsonMap parameters)? settingsAck;
  Future<ControlResult> Function()? settingsFlight;
  final sendRevisions = <int>[];
  final sendTexts = <String>[];
  Future<LiveState> Function()? onLiveRead;

  @override
  Future<LiveState> live(String sessionId) =>
      onLiveRead?.call() ?? super.live(sessionId);

  @override
  Future<ControlResult> send(
    ControlContext context, {
    String text = '',
    List<String> attachmentIds = const [],
    List<String> resourceIds = const [],
    List<HistoryReference> historyReferences = const [],
  }) {
    sendRevisions.add(context.expectedRevision);
    sendTexts.add(text);
    return super.send(
      context,
      text: text,
      attachmentIds: attachmentIds,
      resourceIds: resourceIds,
      historyReferences: historyReferences,
    );
  }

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
  }) {
    expect(isCurrent(), isTrue);
    expect(context.expectedRevision, shown.revision);
    return send(context, text: text);
  }

  @override
  Future<ControlResult> sessionAction(
    String action,
    ControlContext context, {
    String agent = 'codex',
    JsonMap parameters = const {},
  }) async {
    actions.add({
      'action': action,
      'revision': context.expectedRevision,
      ...parameters,
    });
    if (action == 'settings' && settingsFlight != null) {
      return settingsFlight!();
    }
    if (failSettings) {
      pending = const [
        PendingControl(
          requestId: '12345678-1234-1234-1234-123456789abc',
          kind: 'settings',
          sessionId: 'session-test',
        ),
      ];
      throw const ApiException(
        'outcome_unknown',
        statusCode: 504,
        controlOutcome: 'unknown',
        requestId: '12345678-1234-1234-1234-123456789abc',
      );
    }
    return ControlResult.fromJson(
      settingsAck?.call(parameters) ??
          {'accepted': true, 'requestId': 'settings'},
    );
  }

  /// The computer publishes [live] as the conversation's live state.
  void publish(LiveState live) {
    state = live;
    ready();
  }
}

void main() {
  late _PlanClient client;

  Future<void> open(
    WidgetTester tester, {
    bool runningDsh = false,
    bool claude = false,
    Locale locale = const Locale('en'),
    double textScale = 1,
  }) async {
    tester.view.physicalSize = const Size(393, 852);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final host = HostRepository(
      MemorySecrets(),
      clientFactory: (connection, _, _) => client =
          _PlanClient(
              connection,
              read: runningDsh
                  ? _dshSettings(1)
                  : claude
                  ? {
                      ..._settings(),
                      'current': {
                        'modelId': 'model-a',
                        'effort': 'low',
                        'permissionMode': 'default',
                      },
                      'writable': {
                        'permissionMode': {'available': true},
                        'model': {'available': true},
                        'effort': {'available': true},
                      },
                      'options': {
                        'models': [
                          {
                            'id': 'model-a',
                            'name': 'Model A',
                            'efforts': ['low', 'high'],
                          },
                          {
                            'id': 'model-b',
                            'name': 'Model B',
                            'efforts': ['low', 'high'],
                          },
                        ],
                      },
                    }
                  : _settings(),
            )
            ..state = runningDsh
                ? _live().merge({
                    'status': 'running',
                    'executionMode': 'dsh-follower',
                    'turnId': 'dsh-running-turn',
                    'sendEnabled': false,
                    'stopEnabled': true,
                  })
                : claude
                ? _live().merge({
                    'executionMode': 'claude-managed',
                    'runtimeBootId': 'runtime',
                  })
                : _live(),
    );
    await host.connect('https://synthetic.example.test');
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
    });
    await tester.pumpWidget(
      ProviderScope(
        overrides: [hostProvider.overrideWith((_) => host)],
        child: MaterialApp(
          locale: locale,
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              disableAnimations: true,
              textScaler: TextScaler.linear(textScale),
            ),
            child: child!,
          ),
          home: ConversationScreen(
            session: testSession(
              agent: runningDsh
                  ? 'deepseek-harness'
                  : claude
                  ? 'claude-code'
                  : 'codex',
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    client.ready();
    await tester.pumpAndSettle();
  }

  for (final caseName in [
    'legacy host',
    'immediate settings',
    'changed owner',
    'failed read',
    'timed-out read',
    'stale read',
  ]) {
    testWidgets('send checks control state after settings ACK: $caseName', (
      tester,
    ) async {
      await open(tester, claude: true);
      final controller =
          ProviderScope.containerOf(
                tester.element(find.byType(ConversationScreen)),
              )
              .read(conversationStateProvider)
              .attachedController(testSession(agent: 'claude-code'))!;
      final editor = find.byType(TextField);
      const draft = 'Send with the saved settings';
      final before = client.state;
      final changesOwner = caseName == 'changed owner';
      final next = before.merge({
        'revision': 2,
        if (changesOwner) 'connectionGeneration': 5,
      });
      final liveRead = Completer<LiveState>();
      var liveReads = 0;
      client.onLiveRead = () {
        liveReads++;
        return liveRead.future;
      };
      client.settingsAck = (params) {
        client.read = {...client.read, 'revision': 2, 'selected': params};
        return {
          'accepted': true,
          'completed': true,
          'sessionId': before.sessionId,
          'runtimeBootId': 'runtime',
          if (caseName == 'legacy host') 'appliesTo': 'next-turn',
          'settings': {'model': params['model'], 'effort': params['effort']},
        };
      };
      await tester.enterText(editor, draft);
      await tester.pump();
      controller.stageModelChoice({'model': 'model-b', 'effort': 'high'});
      await tester.tap(find.byKey(const ValueKey('composer-send')));
      await tester.pump();
      expect(tester.widget<TextField>(editor).controller!.text, isEmpty);
      expect(client.sendRevisions, isEmpty);
      expect(liveReads, 1);
      final readTimedOut = caseName == 'timed-out read';
      final readFailed = caseName == 'failed read' || readTimedOut;
      final readStale = caseName == 'stale read';
      if (readTimedOut) {
        liveRead.completeError(TimeoutException('request_timeout'));
      } else if (readFailed) {
        liveRead.completeError(const ApiException('request_failed'));
      } else {
        liveRead.complete(readStale ? before : next);
      }
      await tester.pumpAndSettle();
      expect(client.actions.single['model'], 'model-b');
      expect(client.actions.single['effort'], 'high');
      if (changesOwner || readFailed || readStale) {
        expect(client.sendRevisions, isEmpty);
        expect(tester.widget<TextField>(editor).controller!.text, draft);
        expect(
          find.byKey(const ValueKey('conversation-not-dispatched')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('conversation-not-dispatched-retry')),
          findsOneWidget,
        );
        if (readTimedOut) {
          await expectLater(
            controller.runComposerAction(
              (_) => throw StateError('Action must not dispatch'),
            ),
            throwsA(
              isA<ApiException>()
                  .having((error) => error.code, 'code', 'stale_state')
                  .having(
                    (error) => error.controlOutcome,
                    'controlOutcome',
                    'not-dispatched',
                  ),
            ),
          );
        }
        if (readFailed || readStale) {
          client.onLiveRead = () async => next;
          await tester.tap(
            find.byKey(const ValueKey('conversation-not-dispatched-retry')),
          );
          await tester.pumpAndSettle();
          expect(client.actions, hasLength(1));
          expect(client.sendRevisions, [2]);
          expect(client.sendTexts, [draft]);
        }
      } else {
        expect(client.sendRevisions, [2]);
        expect(client.sendTexts, [draft]);
        await tester.enterText(editor, 'Send another message');
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('composer-send')));
        await tester.pumpAndSettle();
        expect(client.sendRevisions, [2, 2]);
        expect(liveReads, 1);
      }
    });
  }

  testWidgets('send moves the draft on tap while the model write is pending', (
    tester,
  ) async {
    await open(tester, claude: true);
    final screen = tester.element(find.byType(ConversationScreen));
    final controller = ProviderScope.containerOf(screen)
        .read(conversationStateProvider)
        .attachedController(testSession(agent: 'claude-code'))!;
    final editor = find.byType(TextField);
    const first = 'Send this with the new model';
    const next = 'Keep typing the next message';
    await tester.enterText(editor, first);
    await tester.pump();
    client.settingsFlight = () => Future.delayed(
      const Duration(seconds: 3),
      () => ControlResult.fromJson({
        'accepted': true,
        'sessionId': 'session-test',
        'revision': 2,
        'appliesTo': 'next-turn',
        'settings': {'modelId': 'model-b'},
      }),
    );
    controller.stageModelChoice({'model': 'model-b'});
    await tester.tap(find.byKey(const ValueKey('composer-send')));
    await tester.pump();
    expect(tester.widget<TextField>(editor).controller!.text, isEmpty);
    expect(find.text(first), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('message-send-spinner')),
        matching: find.byType(LiquidGlassActivityIndicator),
      ),
      findsOneWidget,
    );
    await tester.enterText(editor, next);
    await tester.pump(const Duration(milliseconds: 2999));
    expect(client.sendRevisions, isEmpty);
    await tester.pump(const Duration(milliseconds: 1));
    await tester.pumpAndSettle();
    expect(client.actions.single, containsPair('model', 'model-b'));
    expect(client.sendRevisions, [2]);
    expect(client.sendTexts, [first]);
    expect(controller.draftText, next);
    expect(tester.widget<TextField>(editor).controller!.text, next);
    expect(find.text(first), findsOneWidget);
  });

  test(
    'admission waits for settings but keeps click revision and skips live read',
    () async {
      final host = HostRepository(
        MemorySecrets(),
        clientFactory: (connection, _, _) {
          client = _PlanClient(connection, read: _settings());
          client.identity = Access.fromJson({
            ...client.identity!.json,
            'sendAdmissionVersion': 1,
          });
          return client;
        },
      );
      await host.connect('https://trial.example.test');
      client.state = _live().merge({
        'executionMode': 'claude-managed',
        'runtimeBootId': 'runtime-1',
        'connectionGeneration': 1,
        'execution': {'owner': 'agentkib'},
        'sendAdmissionVersion': 1,
      });
      final controller = ConversationController(
        host,
        testSession(agent: 'claude-code'),
      );
      addTearDown(() {
        controller.dispose();
        host.dispose();
      });
      await controller.initialize();
      client.ready();
      await Future<void>.delayed(Duration.zero);

      final receipt = Completer<ControlResult>();
      final started = Completer<void>();
      client.settingsFlight = () {
        started.complete();
        return receipt.future;
      };
      const text = 'Use the new model';
      controller.updateDraft(text);
      controller.stageModelChoice({'model': 'model-b'});
      final sent = controller.submitDraft('send', text);
      await started.future;
      expect(client.sendRevisions, isEmpty);
      expect(controller.draftText, isEmpty);
      expect(controller.displayItems.last.content, text);

      final liveReads = client.liveReads;
      receipt.complete(
        ControlResult.fromJson({
          'accepted': true,
          'sessionId': 'session-test',
          'appliesTo': 'next-turn',
          'settings': {'modelId': 'model-b'},
        }),
      );
      expect((await sent).accepted, isTrue);
      expect(client.sendRevisions, [1]);
      expect(client.liveReads, liveReads);
    },
  );

  for (final (outcome, edit) in [
    ('accepted', false),
    ('not-dispatched', false),
    ('not-dispatched', true),
    ('unknown', false),
    ('unknown', true),
  ]) {
    test('send with settings $outcome, editing: $edit', () async {
      final host = HostRepository(
        MemorySecrets(),
        clientFactory: (connection, _, _) =>
            client = _PlanClient(connection, read: _settings()),
      );
      await host.connect('https://trial.example.test');
      client.state = _live().merge({
        'executionMode': 'claude-managed',
        'runtimeBootId': 'old-runtime',
        'connectionGeneration': 1,
        'execution': {'owner': 'agentkib'},
      });
      final c = ConversationController(host, testSession(agent: 'claude-code'));
      addTearDown(() {
        c.dispose();
        host.dispose();
      });
      await c.initialize();
      client.ready();
      await Future<void>.delayed(Duration.zero);
      final receipt = Completer<ControlResult>();
      final started = Completer<void>();
      client.settingsFlight = () {
        started.complete();
        return receipt.future;
      };
      const submitted = 'Draft sent after settings finish';
      const next = 'Next draft';
      c.updateDraft(submitted);
      c.stageModelChoice({'model': 'model-b'});
      final send = c.submitDraft('send', c.draftText);
      final result = outcome == 'accepted'
          ? send.then((value) => expect(value.accepted, isTrue))
          : expectLater(
              send,
              throwsA(
                isA<ApiException>().having(
                  (error) => error.controlOutcome,
                  'controlOutcome',
                  'not-dispatched',
                ),
              ),
            );
      await started.future;
      expect(client.sendRevisions, isEmpty);
      if (edit) c.updateDraft(next);
      if (outcome == 'accepted') {
        receipt.complete(
          ControlResult.fromJson({
            'accepted': true,
            'sessionId': 'session-test',
            'revision': 2,
            'appliesTo': 'next-turn',
            'settings': {'modelId': 'model-b'},
          }),
        );
      } else {
        receipt.completeError(
          ApiException(
            'settings_refused',
            controlOutcome: outcome,
            requestId: 'settings-id',
          ),
        );
      }
      await result;
      expect(client.sendRevisions, outcome == 'accepted' ? [2] : []);
      if (outcome != 'accepted') {
        expect(c.hasUncertainSend, isFalse);
        expect(c.draftText, edit ? next : submitted);
        if (edit) {
          final failed = c.displayItems.singleWhere(
            (item) => item.content == submitted,
          );
          expect(c.draftFailedFor(failed), isTrue);
          c.updateDraft('');
          expect(c.recoverDraft(failed), isTrue);
          expect(c.draftText, submitted);
        }
      }
      if (outcome == 'unknown') {
        await expectLater(c.send(c.draftText), throwsA(isA<ApiException>()));
        expect(client.sendRevisions, isEmpty);
        expect(client.actions, hasLength(1));
        client.modelReceipt = {
          'found': true,
          'requestId': 'settings-id',
          'operation': 'settings',
          'sessionId': 'session-test',
          'status': 'accepted',
          'ack': {
            'accepted': true,
            'sessionId': 'session-test',
            'revision': 2,
            'appliesTo': 'next-turn',
            'settings': {'modelId': 'model-b'},
          },
        };
        await c.reconcile();
        expect(client.sendRevisions, isEmpty);
        expect((await c.send(c.draftText)).accepted, isTrue);
        expect(client.sendRevisions, [2]);
        expect(client.actions, hasLength(1));
      }
    });
  }

  for (final departure in ['suspend', 'dispose']) {
    test(
      'flushes an unsent choice for its own session on $departure',
      () async {
        final host = HostRepository(
          MemorySecrets(),
          clientFactory: (connection, _, _) =>
              client = _PlanClient(connection, read: _settings()),
        );
        await host.connect('https://trial.example.test');
        client.state = _live().merge({'executionMode': 'claude-managed'});
        final c = ConversationController(
          host,
          testSession(agent: 'claude-code'),
        );
        addTearDown(() {
          c.dispose();
          host.dispose();
        });
        await c.initialize();
        client.ready();
        await Future<void>.delayed(Duration.zero);
        c.stageModelChoice({'model': 'model-b'});
        expect(client.actions, isEmpty);
        if (departure == 'suspend') {
          c.suspend();
        } else {
          c.dispose();
        }
        await Future<void>.delayed(Duration.zero);
        expect(client.actions.single, containsPair('model', 'model-b'));
      },
    );
  }

  testWidgets(
    'an immediate settings form offers Done without permission edits',
    (tester) async {
      await open(tester, claude: true);
      await tester.tap(find.byKey(const ValueKey('conversation-controls')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('menu-settings')));
      await tester.pumpAndSettle();
      expect(sheetActionEnabled(tester, 'settings-done'), isTrue);
      await tapSheetAction(tester, 'settings-done');
      await tester.pumpAndSettle();
      expect(find.text('Conversation settings'), findsNothing);
    },
  );

  for (final locale in AppLocalizations.supportedLocales) {
    testWidgets(
      'maximum text uses an effort menu and a readable default: $locale',
      (tester) async {
        await open(tester, claude: true, locale: locale, textScale: 3.1);
        await tester.tap(find.byKey(const ValueKey('conversation-controls')));
        await tester.pumpAndSettle();
        final settings = find.byKey(const ValueKey('menu-settings'));
        await tester.ensureVisible(settings);
        await tester.pumpAndSettle();
        await tester.tap(settings.hitTestable());
        await tester.pumpAndSettle();
        final effort = find.byWidgetPredicate(
          (widget) =>
              widget is AppPickerRow<String> &&
              '${widget.key}'.contains("'effort:"),
        );
        final picker = tester.widget<AppPickerRow<String>>(effort);
        expect(picker.wrapValue, isTrue);
        expect(picker.choices[''], switch ((
          locale.languageCode,
          locale.scriptCode,
        )) {
          ('ja', _) => 'デフォルト',
          ('zh', 'Hant') => '預設',
          ('zh', _) => '默认',
          _ => 'Default',
        });
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('a permission edit changes Done to Save', (tester) async {
    await open(tester, claude: true);
    await tester.tap(find.byKey(const ValueKey('conversation-controls')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('menu-settings')));
    await tester.pumpAndSettle();
    expect(sheetActionEnabled(tester, 'settings-done'), isTrue);
    final permission = find.byWidgetPredicate(
      (widget) =>
          widget is AppPickerRow<String> &&
          '${widget.key}'.contains("'permissionMode:"),
    );
    tester.widget<AppPickerRow<String>>(permission).onChanged!('plan');
    await tester.pump();
    expect(sheetActionEnabled(tester, 'settings-save'), isTrue);
  });

  testWidgets(
    'managed Claude immediately shows and coalesces model selections',
    (tester) async {
      await open(tester, claude: true);
      await tester.tap(find.byKey(const ValueKey('conversation-controls')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('menu-settings')));
      await tester.pumpAndSettle();
      final picker = find.byWidgetPredicate(
        (widget) =>
            widget is AppPickerRow<String> &&
            '${widget.key}'.contains("'model:"),
      );
      tester.widget<AppPickerRow<String>>(picker).onChanged!('model-b');
      await tester.pump();
      expect(tester.widget<AppPickerRow<String>>(picker).value, 'model-b');
      expect(client.actions, isEmpty);
      tester.widget<AppPickerRow<String>>(picker).onChanged!('model-a');
      await tester.pump(const Duration(milliseconds: 180));
      await tester.pumpAndSettle();
      expect(client.actions, hasLength(1));
      expect(client.actions.single['model'], 'model-a');
    },
  );

  testWidgets('a bound next-turn ACK preserves the pickers without rereading', (
    tester,
  ) async {
    await open(tester, claude: true);
    await tester.tap(find.byKey(const ValueKey('conversation-controls')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('menu-settings')));
    await tester.pumpAndSettle();
    final readsBefore = client.reads;
    client.settingsAck = (parameters) => {
      'accepted': true,
      'sessionId': 'session-test',
      'revision': 2,
      'appliesTo': 'next-turn',
      'settings': {
        'modelId': parameters['model'],
        'effort': parameters['effort'],
      },
    };
    final picker = find.byWidgetPredicate(
      (widget) =>
          widget is AppPickerRow<String> && '${widget.key}'.contains("'model:"),
    );
    tester.widget<AppPickerRow<String>>(picker).onChanged!('model-b');
    await tester.pump(const Duration(milliseconds: 150));
    await tester.pumpAndSettle();
    expect(client.actions.single['model'], 'model-b');
    expect(client.reads, readsBefore);
    final model = tester.widget<AppPickerRow<String>>(picker);
    expect(model.value, 'model-b');
    expect(model.onChanged, isNotNull);
  });

  testWidgets('choosing the computer effort default is shown before ACK', (
    tester,
  ) async {
    await open(tester, claude: true);
    await tester.tap(find.byKey(const ValueKey('conversation-controls')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('menu-settings')));
    await tester.pumpAndSettle();
    final effort = find.byWidgetPredicate(
      (widget) =>
          widget is AppPickerRow<String> &&
          '${widget.key}'.contains("'effort:"),
    );
    final picker = tester.widget<AppPickerRow<String>>(effort);
    expect(picker.value, 'low');
    expect(picker.choices[''], 'Default');
    picker.onChanged!('');
    await tester.pump();
    expect(tester.widget<AppPickerRow<String>>(effort).value, '');
    expect(client.actions, isEmpty);
    await tester.pump(const Duration(milliseconds: 150));
    await tester.pumpAndSettle();
    expect(client.actions.single.containsKey('effort'), isTrue);
    expect(client.actions.single['effort'], isNull);
  });

  for (final (identifiedSummary, failFirstRead) in [
    (false, false),
    (true, false),
    (false, true),
  ]) {
    testWidgets(
      'settings timeout follows the controller read and saves only the next choice '
      '(summary identifies session: $identifiedSummary, first read fails: $failFirstRead)',
      (tester) async {
        await open(tester);
        await tester.tap(find.byKey(const ValueKey('conversation-controls')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('menu-settings')));
        await tester.pumpAndSettle();
        final mode = find.byWidgetPredicate(
          (widget) =>
              widget is AppPickerRow<String> &&
              '${widget.key}'.contains("'mode:"),
        );
        await tester.ensureVisible(mode);
        await tester.tap(mode);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Plan').hitTestable());
        await tester.pumpAndSettle();
        expect(sheetActionEnabled(tester, 'settings-save'), isTrue);
        client.failSettings = true;
        await tapSheetAction(tester, 'settings-save');
        await tester.pumpAndSettle();
        expect(client.actions, [
          {'action': 'settings', 'revision': 1, 'mode': 'plan'},
        ]);
        expect(find.text('Outcome unconfirmed'), findsNothing);
        expect(find.text('Checking'), findsNothing);
        expect(find.byKey(const ValueKey('conversation-verify')), findsNothing);

        final oldReads = client.reads;
        client.failNextRead = failFirstRead;
        client.read = _settings(selected: 'plan', revision: 2);
        final revision2 = _live(
          selected: 'plan',
          revision: 2,
          identifiedSummary: identifiedSummary,
        );
        client.publish(revision2);
        await tester.pumpAndSettle();

        expect(
          client.reads,
          oldReads + 1,
          reason: 'one automatic settings read',
        );
        if (failFirstRead) {
          expect(tester.widget<AppPickerRow<String>>(mode).onChanged, isNull);
          expect(sheetActionEnabled(tester, 'settings-save'), isFalse);
          // The host publishes the same revision again once reads recover.
          client.publish(revision2);
          await tester.pumpAndSettle();
          expect(client.reads, oldReads + 2, reason: 'one read on recovery');
          client.publish(revision2);
          await tester.pumpAndSettle();
          expect(
            client.reads,
            oldReads + 2,
            reason: 'a successfully read revision does not need another read',
          );
        }
        expect(find.text('Reload form'), findsNothing);
        expect(find.byKey(const ValueKey('error-refresh')), findsNothing);
        expect(tester.widget<AppPickerRow<String>>(mode).value, 'plan');
        expect(tester.widget<AppPickerRow<String>>(mode).onChanged, isNotNull);
        expect(sheetActionEnabled(tester, 'settings-save'), isFalse);
        expect(client.actions, [
          {'action': 'settings', 'revision': 1, 'mode': 'plan'},
        ]);

        client.failSettings = false;
        await tester.tap(mode);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Default').hitTestable());
        await tester.pumpAndSettle();
        await tapSheetAction(tester, 'settings-save');
        await tester.pumpAndSettle();
        expect(client.actions, [
          {'action': 'settings', 'revision': 1, 'mode': 'plan'},
          {'action': 'settings', 'revision': 2, 'mode': 'default'},
        ]);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('a running DSH form adopts the new revision without enabling '
      'the model or effort', (tester) async {
    await open(tester, runningDsh: true);
    await tester.tap(find.byKey(const ValueKey('conversation-controls')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('menu-settings')));
    await tester.pumpAndSettle();

    final oldPolicy = find.byKey(const ValueKey('policy:1:workspace-write'));
    expect(tester.widget<AppPickerRow<String>>(oldPolicy).onChanged, isNotNull);
    final oldReads = client.reads;
    client.read = _dshSettings(2);
    // The original native turn is still running.
    client.publish(client.state.merge({'revision': 2}));
    await tester.pumpAndSettle();

    expect(client.reads, oldReads + 1, reason: 'one read during the same turn');
    final policy = find.byKey(const ValueKey('policy:2:workspace-write'));
    expect(tester.widget<AppPickerRow<String>>(policy).onChanged, isNotNull);
    for (final key in ['model:2:model-a', 'effort:2:low']) {
      expect(
        tester
            .widget<AppPickerRow<String>>(find.byKey(ValueKey(key)))
            .onChanged,
        isNull,
      );
    }
    expect(find.text('Reload form'), findsNothing);
    expect(client.actions, isEmpty);

    await tester.ensureVisible(policy);
    await tester.tap(policy);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Read Only').hitTestable());
    await tester.pumpAndSettle();
    expect(sheetActionEnabled(tester, 'settings-save'), isTrue);
    await tapSheetAction(tester, 'settings-save');
    await tester.pumpAndSettle();
    expect(client.actions, [
      {'action': 'settings', 'revision': 2, 'policyId': 'read-only'},
    ]);
    expect(tester.takeException(), isNull);
  });
}
