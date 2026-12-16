import 'dart:async';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/account/account_repository.dart';
import 'package:agentkib_remote/conversations/chat_composer.dart';
import 'package:agentkib_remote/conversations/conversation_controller.dart';
import 'package:agentkib_remote/conversations/conversation_header.dart';
import 'package:agentkib_remote/conversations/conversation_screen.dart';
import 'package:agentkib_remote/conversations/conversation_state_store.dart';
import 'package:agentkib_remote/conversations/conversation_status.dart';
import 'package:agentkib_remote/core/config.dart';
import 'package:agentkib_remote/core/preferences.dart';
import 'package:agentkib_remote/core/providers.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:agentkib_remote/ui/common.dart';
import 'package:agentkib_remote/ui/pickers.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';
import 'package:agentkib_remote/ui/sheets.dart';
import 'package:agentkib_remote/l10n/app_localizations.dart';

class _BetaClient extends FakeHostClient {
  _BetaClient(super.connection) {
    identity = Access.fromJson({
      ...approvedAccess().json,
      'historySearch': true,
      'historySearchScope': 'synthetic-history',
      'device': {
        ...approvedAccess().device!.json,
        'settings': true,
        'advancedControl': true,
      },
    });
  }
  final features = <String, Object?>{};
  final actions = <(String, ControlContext, JsonMap)>[];
  final admissionSends = <(ControlContext, String)>[];
  bool admissionOutcomeUnknown = false;
  final _routes = StreamController<ConnectionRouteState>.broadcast();
  ConnectionRouteState _route = ConnectionRouteState.public;

  @override
  ConnectionRouteState get routeState => _route;

  @override
  Stream<ConnectionRouteState> get routeChanges => _routes.stream;

  void changeRoute(ConnectionRouteState route) {
    _route = route;
    _routes.add(route);
  }

  @override
  void close() {
    if (!closed) unawaited(_routes.close());
    super.close();
  }

  bool offline = false;
  int accessReads = 0;
  Completer<HistoryReferencesResult>? pendingReferences;
  SessionSettings settings = SessionSettings.fromJson({
    'sessionId': 'session-test',
    'available': true,
    'revision': 1,
    'current': {'modelId': 'effective-model', 'effort': 'medium'},
    'selected': {'modelId': 'next-model', 'effort': 'high'},
    'applicationStatus': 'pending',
    'writable': {
      'model': {'available': true},
      'effort': {'available': true},
    },
    'options': {
      'models': [
        {
          'id': 'effective-model',
          'name': 'Effective model',
          'efforts': ['medium', 'high'],
        },
        {
          'id': 'next-model',
          'name': 'Next model',
          'efforts': ['medium', 'high'],
        },
      ],
    },
  });

  @override
  Future<Access> access() async {
    accessReads++;
    if (offline) throw const ApiException('request_failed', statusCode: 502);
    return identity!;
  }

  @override
  Future<SessionCapabilities> sessionCapabilities(
    String sessionId, {
    String agent = 'codex',
  }) async => SessionCapabilities.fromJson({
    'sessionId': sessionId,
    'features': features,
  });

  @override
  Future<SessionSettings> sessionSettings(
    String sessionId, {
    String agent = 'codex',
  }) async => settings;

  @override
  Future<SessionQueue> sessionQueue(
    String sessionId, {
    String agent = 'codex',
  }) async => SessionQueue.fromJson({'sessionId': sessionId, 'data': []});

  @override
  Future<ControlResult> sessionAction(
    String action,
    ControlContext context, {
    String agent = 'codex',
    JsonMap parameters = const {},
  }) async {
    actions.add((action, context, parameters));
    return ControlResult.fromJson({
      'accepted': true,
      'requestId': 'synthetic-request',
    });
  }

  @override
  Future<ControlResult> stop(ControlContext context) =>
      sessionAction('stop', context);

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
    admissionSends.add((context, text));
    return ControlResult.fromJson({
      'accepted': !admissionOutcomeUnknown,
      'requestId': context.requestId,
      'sessionId': context.sessionId,
      'runtimeBootId': shown.json['runtimeBootId'],
    });
  }

  @override
  Future<ControlReceipt> receipt(String requestId) async =>
      ControlReceipt.fromJson({'found': false, 'requestId': requestId});

  void enableManagedClaudeAdmission() {
    identity = Access.fromJson({...identity!.json, 'sendAdmissionVersion': 1});
    state = LiveState.fromJson({
      ...state.json,
      'executionMode': 'claude-managed',
      'runtimeBootId': 'runtime-test',
      'sendAdmissionVersion': 1,
    });
  }

  @override
  Future<HistoryReferencesResult> historyReferences(
    List<HistoryReference> references,
  ) async => pendingReferences != null
      ? pendingReferences!.future
      : HistoryReferencesResult.fromJson({
          'references': [
            for (final reference in references)
              {'reference': reference.json, 'content': 'quote'},
          ],
        });

  @override
  Future<void> deleteAttachment(
    String sessionId,
    String attachmentId, {
    required String version,
  }) async {}

  void running() {
    state = LiveState.fromJson({
      'sessionId': 'session-test',
      'revision': 2,
      'status': 'running',
      'turnId': 'turn-a',
      'stopEnabled': true,
    });
  }

  void publish({bool connected = true, String streamText = ''}) => updates.add(
    ConversationUpdate(
      state: ConversationState(
        sessionId: 'session-test',
        live: state,
        ready: connected,
        streamText: streamText,
      ),
      connected: connected,
      event: HostEvent(type: connected ? 'session-ready' : 'disconnected'),
    ),
  );
}

class _ListPage extends StatelessWidget {
  const _ListPage(this.agent);
  final String agent;
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Conversation list')),
    body: TextButton(
      key: const ValueKey('open-conversation'),
      onPressed: () => Navigator.push<void>(
        context,
        MaterialPageRoute(
          builder: (_) =>
              ConversationScreen(session: testSession(agent: agent)),
        ),
      ),
      child: const Text('Open synthetic conversation'),
    ),
  );
}

Future<void> _mount(
  WidgetTester tester,
  HostRepository host, {
  String agent = 'codex',
  String? sendWhileRunning,
}) async {
  final account = AccountRepository(
    config: AppConfig.environment(),
    store: MemorySecrets(),
  );
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        hostProvider.overrideWith((_) => host),
        accountProvider.overrideWith((_) => account),
        if (sendWhileRunning != null)
          preferencesProvider.overrideWith(
            (_) => Preferences()..sendWhileRunning = sendWhileRunning,
          ),
      ],
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        builder: (_, child) => LiquidGlassTheme(
          data: const LiquidGlassThemeData(
            reduceTransparency: true,
            reduceMotion: true,
          ),
          child: child!,
        ),
        home: _ListPage(agent),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _open(
  WidgetTester tester,
  _BetaClient client, {
  bool ready = true,
}) async {
  await tester.tap(find.byKey(const ValueKey('open-conversation')));
  await tester.pumpAndSettle();
  await _settleHostRefresh(tester);
  if (ready) {
    client.publish();
    await tester.pumpAndSettle();
  }
}

Future<void> _settleHostRefresh(WidgetTester tester) async {
  final host = ProviderScope.containerOf(
    tester.element(find.byType(ConversationScreen)),
  ).read(hostProvider);
  // The host and both serialized storage queues are created in async setUp's
  // real zone. A refresh alternates those queues with widget-test microtasks;
  // pumpAndSettle alone cannot complete it before an SSE ready event is sent.
  for (var turn = 0; turn < 10; turn++) {
    await tester.runAsync(() async {
      await Future<void>.delayed(Duration.zero);
    });
    await tester.pumpAndSettle();
    // Quiet host reads no longer advertise busy. Wait for the conversation's
    // real resume/initialization to finish before publishing its SSE ready.
    final controller = _controller(tester);
    if (!host.busy && !controller.resuming && !controller.loading) return;
  }
  fail('Host refresh did not complete before publishing conversation updates');
}

Future<void> _back(WidgetTester tester) async {
  await tester.tap(
    find.byWidgetPredicate(
      (widget) => widget is LiquidGlassButton && widget.semanticLabel == 'Back',
    ),
  );
  await tester.pumpAndSettle();
  expect(find.text('Conversation list'), findsOneWidget);
}

ConversationController _controller(WidgetTester tester) {
  final screen = tester.element(find.byType(ConversationScreen));
  return ProviderScope.containerOf(screen)
      .read(conversationStateProvider)
      .acquire((screen.widget as ConversationScreen).session);
}

TextField _composer(WidgetTester tester) =>
    tester.widget<TextField>(find.byType(TextField));
ComposerCircleButton _send(WidgetTester tester) => tester
    .widget<ComposerCircleButton>(find.byKey(const ValueKey('composer-send')));
bool _menuRowEnabled(WidgetTester tester, String id) =>
    tester
        .widget<InkWell>(
          find.descendant(
            of: find.byKey(ValueKey(id)),
            matching: find.byType(InkWell),
          ),
        )
        .onTap !=
    null;
ScrollPosition _position(WidgetTester tester) =>
    tester.widget<ListView>(find.byType(ListView)).controller!.position;

void main() {
  late HostRepository host;
  late _BetaClient client;
  setUp(() async {
    host = HostRepository(
      MemorySecrets(),
      clientFactory: (connection, _, _) => client = _BetaClient(connection),
    );
    await host.connect('https://synthetic.example.test');
  });

  test(
    'resume completes serialized storage on the normal event loop',
    () async {
      final controller = ConversationController(host, testSession());
      addTearDown(host.dispose);
      addTearDown(controller.dispose);
      await controller.initialize();
      controller.updateDraft('Keep this unsent draft');
      controller.readingPosition
        ..followLatest = false
        ..itemId = 'one'
        ..viewportOffset = -12
        ..scrollOffset = 120;
      controller.suspend();

      await controller.resume().timeout(const Duration(seconds: 2));

      expect(host.busy, isFalse);
      expect(controller.suspended, isFalse);
      expect(controller.error, isNull);
      expect(client.eventReads, 2);
      expect(controller.draftText, 'Keep this unsent draft');
      expect(controller.readingPosition.itemId, 'one');
      expect(controller.readingPosition.viewportOffset, -12);
      expect(controller.readingPosition.scrollOffset, 120);
      expect(client.sends, 0);
    },
  );

  testWidgets(
    'a run keeps the stop button and transcript status through reconnecting and read-only',
    (tester) async {
      await _mount(tester, host);
      await _open(tester, client);
      await tester.enterText(find.byType(TextField), 'Keep this draft');
      client.running();
      client.publish();
      await tester.pumpAndSettle();
      // With a non-empty unsendable draft while running, send stays disabled
      // beside stop rather than flipping into stop.
      expect(find.byKey(const ValueKey('conversation-status')), findsOneWidget);
      expect(find.text('Working…'), findsOneWidget);
      expect(
        tester
            .widget<ComposerCircleButton>(
              find.byKey(const ValueKey('composer-send')),
            )
            .onPressed,
        isNull,
      );
      expect(
        tester
            .widget<ComposerCircleButton>(
              find.byKey(const ValueKey('composer-stop')),
            )
            .onPressed,
        isNotNull,
      );
      expect(_composer(tester).controller!.text, 'Keep this draft');
      expect(_controller(tester).hasUploadingDrafts, isFalse);
      client.publish(connected: false);
      await tester.pumpAndSettle();
      // Silent under 2s, then a single connection status in the heading.
      final connection = find.byKey(
        const ValueKey('conversation-header-connection'),
      );
      expect(connection, findsNothing);
      expect(find.byKey(const ValueKey('conversation-status')), findsNothing);
      await tester.pump(ConversationStatusStrip.settleDelay);
      await tester.pumpAndSettle();
      final lost = find.text('Connection lost');
      expect(find.descendant(of: connection, matching: lost), findsOneWidget);
      expect(lost, findsOneWidget);
      expect(
        tester.widget<Semantics>(connection).properties.label,
        'Connection lost',
      );
      expect(find.byKey(const ValueKey('session-status-slot-a')), findsNothing);
      expect(find.text('Connection lost, restoring…'), findsNothing);
      expect(find.text('Draft kept'), findsNothing);
      client.identity = Access.fromJson({
        ...client.identity!.json,
        'device': {...client.identity!.device!.json, 'send': false},
      });

      host.synchronizeAccess();
      client.publish();
      await tester.pumpAndSettle();
      // The read-only lock replaces the editor and keeps the turn state.
      final lock = find.byKey(const ValueKey('composer-read-only'));
      expect(
        find.descendant(of: lock, matching: find.text('View only')),
        findsOneWidget,
      );
      expect(find.byType(ChatComposer), findsNothing);
      expect(find.byType(TextField), findsNothing);
      expect(connection, findsNothing);
      expect(
        find.text('Read only — this device has no sending permission'),
        findsNothing,
      );
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('conversation-status')),
          matching: find.text('Working…'),
        ),
        findsOneWidget,
      );
      expect(_controller(tester).draftText, 'Keep this draft');
      // The draft comes back with the composer.
      client.identity = Access.fromJson({
        ...client.identity!.json,
        'device': {...client.identity!.device!.json, 'send': true},
      });
      host.synchronizeAccess();
      client.publish();
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('composer-read-only')), findsNothing);
      expect(_composer(tester).controller!.text, 'Keep this draft');
      expect(_composer(tester).enabled, true);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'returning from the list restores text and follows the latest message',
    (tester) async {
      client.page = ConversationEventPage.fromJson({
        'events': [
          for (var i = 0; i < 45; i++)
            {
              'id': 'message-$i',
              'kind': 'user-message',
              'content': 'Message ${i.toString().padLeft(2, '0')}',
            },
        ],
      });
      await _mount(tester, host);
      await _open(tester, client);
      await tester.enterText(
        find.byType(TextField),
        '你好 👩🏽‍💻\nContinue later',
      );
      await tester.pumpAndSettle();
      // Move to the end through a real user gesture, then leave the route.
      await tester.fling(find.byType(ListView), const Offset(0, -6000), 6000);
      await tester.pumpAndSettle();
      expect(_position(tester).extentAfter, lessThan(2));
      await _back(tester);
      expect(client.eventReads, 1);
      await _open(tester, client);
      expect(_composer(tester).controller!.text, '你好 👩🏽‍💻\nContinue later');
      expect(
        _position(tester).extentAfter,
        lessThan(2),
        reason:
            'Restored reading: follow=${_controller(tester).readingPosition.followLatest}, item=${_controller(tester).readingPosition.itemId}, offset=${_controller(tester).readingPosition.scrollOffset}, error=${_controller(tester).error}',
      );
      expect(find.text('Message 44').hitTestable(), findsOneWidget);
      expect(client.eventReads, 2);
      expect(client.sends, 0);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'up-scrolled reading anchor survives route exit and streaming only offers Latest',
    (tester) async {
      client.page = ConversationEventPage.fromJson({
        'events': [
          for (var i = 0; i < 50; i++)
            {
              'id': 'message-$i',
              'kind': 'user-message',
              'content': 'Message ${i.toString().padLeft(2, '0')}\nSecond line',
            },
        ],
      });
      await _mount(tester, host);
      await _open(tester, client);
      await tester.fling(find.byType(ListView), const Offset(0, -6000), 6000);
      await tester.pumpAndSettle();
      await tester.drag(find.byType(ListView), const Offset(0, 550));
      await tester.pumpAndSettle();
      final listBounds = tester.getRect(find.byType(ListView));
      final header = find.byType(ConversationHeader);
      final footer = find.byKey(const ValueKey('conversation-floating-footer'));
      final viewport = Rect.fromLTRB(
        listBounds.left,
        tester.getBottomLeft(header).dy,
        listBounds.right,
        tester.getTopLeft(footer).dy,
      );
      final visible = find
          .byType(MessageCard)
          .evaluate()
          .where(
            (element) => tester
                .getRect(find.byWidget(element.widget))
                .overlaps(viewport),
          )
          .first;
      final id = (visible.widget as MessageCard).item.id;
      final anchor = find.byWidgetPredicate(
        (widget) => widget is MessageCard && widget.item.id == id,
      );
      double offset() =>
          tester.getTopLeft(anchor).dy - tester.getBottomLeft(header).dy;
      final before = offset();
      final readingBefore = _controller(tester).readingPosition;
      expect(readingBefore.itemId, id);
      final savedBefore =
          '${readingBefore.itemId}/${readingBefore.scrollOffset}/${readingBefore.viewportOffset}';
      expect(_position(tester).extentAfter, greaterThan(200));
      await _back(tester);
      await _open(tester, client);
      expect(
        anchor,
        findsOneWidget,
        reason:
            'Expected $id at $before; before capture=$savedBefore; restored follow=${_controller(tester).readingPosition.followLatest}, item=${_controller(tester).readingPosition.itemId}, offset=${_controller(tester).readingPosition.scrollOffset}, actualOffset=${_position(tester).pixels}, error=${_controller(tester).error}',
      );
      expect(offset(), closeTo(before, 2));
      expect(_position(tester).extentAfter, greaterThan(200));
      client.running();
      client.publish(
        streamText: 'New assistant text while reading earlier messages',
      );
      await tester.pumpAndSettle();
      expect(find.byTooltip('Latest message'), findsOneWidget);
      expect(offset(), closeTo(before, 2));
      await tester.tap(find.byTooltip('Latest message'));
      await tester.pumpAndSettle();
      expect(_position(tester).extentAfter, lessThan(2));
      expect(find.byTooltip('Latest message'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'offline re-entry retains draft and refreshes when the route recovers',
    (tester) async {
      await _mount(tester, host);
      await _open(tester, client);
      await tester.enterText(find.byType(TextField), 'Offline draft');
      await _back(tester);
      client.offline = true;
      client.changeRoute(ConnectionRouteState.recovering);
      await _open(tester, client, ready: false);
      expect(_composer(tester).controller!.text, 'Offline draft');
      expect(find.byType(ErrorNotice), findsNothing);
      expect(find.byKey(const ValueKey('error-refresh')), findsNothing);
      await tester.pump(ConversationStatusStrip.settleDelay);
      await tester.pump();
      final connection = find.byKey(
        const ValueKey('conversation-header-connection'),
      );
      final connecting = find.textContaining(RegExp(r'^Connecting( to .+)?$'));
      expect(
        find.descendant(of: connection, matching: connecting),
        findsOneWidget,
      );
      expect(connecting, findsOneWidget);
      expect(find.byKey(const ValueKey('session-status-slot-a')), findsNothing);
      expect(find.text('Connection lost, restoring…'), findsNothing);
      final failedReads = client.accessReads;
      client.offline = false;
      client.changeRoute(ConnectionRouteState.public);
      await tester.pumpAndSettle();
      await _settleHostRefresh(tester);
      client.publish();
      await tester.pumpAndSettle();
      expect(client.accessReads, greaterThan(failedReads));
      expect(
        find.byType(ErrorNotice),
        findsNothing,
        reason:
            'Resume failure: ${_controller(tester).error}; suspended=${_controller(tester).suspended}, connected=${_controller(tester).connected}, eventReads=${client.eventReads}',
      );
      // Once ready, both the connection subtitle and the status band are gone.
      expect(connection, findsNothing);
      expect(connecting, findsNothing);
      expect(find.byKey(const ValueKey('conversation-status')), findsNothing);
      expect(_composer(tester).controller!.text, 'Offline draft');
      expect(client.sends, 0);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'composer model panel keeps the editor focused and is separate from full settings',
    (tester) async {
      client.features['settings'] = {'available': true};
      client.settings = SessionSettings.fromJson({
        ...client.settings.json,
        'selected': {'modelId': 'next-model'},
        'options': {
          'models': [
            client.settings.options.models.first.json,
            {
              ...client.settings.options.models.last.json,
              'defaultEffort': 'high',
            },
          ],
        },
      });
      await _mount(tester, host);
      await _open(tester, client);
      // The resting composer is one line; editing reveals its model row.
      expect(find.byKey(const ValueKey('composer-model')), findsNothing);
      await tester.tap(find.byType(TextField));
      await tester.pumpAndSettle();
      final editable = find.descendant(
        of: find.byType(TextField),
        matching: find.byType(EditableText),
      );
      final editor = tester.state<EditableTextState>(editable);
      final composerBounds = tester.getRect(
        find.byKey(const ValueKey('composer-surface')),
      );
      expect(find.text('Next model'), findsOneWidget);
      expect(find.text(' · High'), findsOneWidget);
      expect(find.text(' · Medium'), findsNothing);
      expect(find.textContaining('Pending application'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('composer-model')));
      await tester.pumpAndSettle();
      expect(find.byType(AppSheetPage), findsOneWidget);
      expect(editor.widget.focusNode.hasFocus, isTrue);
      expect(tester.testTextInput.isVisible, isTrue);
      expect(
        tester.getRect(find.byKey(const ValueKey('composer-surface'))),
        composerBounds,
      );
      expect(
        tester.widget<AppSheetPage>(find.byType(AppSheetPage)).title,
        'Advanced',
      );
      expect(
        find.text('The computer has accepted the settings; application is pending'),
        findsNothing,
      );
      expect(find.text('Next model').hitTestable(), findsOneWidget);
      final effortPicker = find.byType(LiquidGlassSegmentedControl<String>);
      expect(
        tester.widget<LiquidGlassSegmentedControl<String>>(effortPicker).selected,
        'high',
      );
      await tester.tap(find.byType(AppPickerRow<String>).first);
      await tester.pumpAndSettle();
      expect(editor.widget.focusNode.hasFocus, isTrue);
      expect(tester.testTextInput.isVisible, isTrue);
      await tester.tap(find.text('Effective model').hitTestable());
      await tester.pumpAndSettle();
      expect(editor.widget.focusNode.hasFocus, isTrue);
      expect(tester.testTextInput.isVisible, isTrue);
      // Close the shortcut without applying the draft settings.
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();
      expect(tester.state(editable), same(editor));
      expect(editor.widget.focusNode.hasFocus, isTrue);
      expect(tester.testTextInput.isVisible, isTrue);
      expect(tester.widget<TextField>(find.byType(TextField)).minLines, 2);
      await tester.tap(find.byKey(const ValueKey('conversation-controls')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('menu-settings')));
      await tester.pumpAndSettle();
      expect(
        tester.widget<AppSheetPage>(find.byType(AppSheetPage)).title,
        'Conversation settings',
      );
      expect(
        find.text('The computer has accepted the settings; application is pending'),
        findsNothing,
      );
      expect(client.actions, isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'message action entries respect capability, empty draft and active-turn gates',
    (tester) async {
      client.features.addAll({
        'steer': {'available': false},
        'queue-add': {'available': true},
      });
      await _mount(tester, host);
      await _open(tester, client);
      expect(_send(tester).onPressed, isNull);
      client.running();
      client.publish();
      await tester.enterText(find.byType(TextField), 'Next task');
      await tester.pumpAndSettle();
      // A tap sends the way the preferences choose; a long press offers both.
      await tester.longPress(find.byKey(const ValueKey('composer-send')));
      await tester.pumpAndSettle();
      expect(_menuRowEnabled(tester, 'composer-steer'), isFalse);
      expect(_menuRowEnabled(tester, 'composer-queue-add'), isTrue);
      expect(find.text('Sent when this turn ends'), findsNothing);
      expect(find.text('Add to queue'), findsOneWidget);
      // With a draft the button sends; the menu still stops the run.
      expect(_menuRowEnabled(tester, 'composer-stop-turn'), isTrue);
      expect(client.actions, isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('an oversized running draft can still stop the current turn', (
    tester,
  ) async {
    client.features.addAll({
      'steer': {'available': true},
      'queue-add': {'available': true},
    });
    client.running();
    await _mount(tester, host);
    await _open(tester, client);

    final draft = '文' * 5500;
    await tester.enterText(find.byType(TextField), draft);
    await tester.pumpAndSettle();
    final stop = find.byKey(const ValueKey('composer-stop'));
    final send = find.byKey(const ValueKey('composer-send'));
    expect(stop, findsOneWidget);
    expect(tester.widget<ComposerCircleButton>(stop).onPressed, isNotNull);
    expect(send, findsOneWidget);
    expect(tester.widget<ComposerCircleButton>(send).onPressed, isNull);
    expect(_composer(tester).controller!.text, draft);

    await tester.tap(stop);
    await tester.pumpAndSettle();
    expect(client.actions.single.$1, 'stop');
    expect(client.actions.single.$2.turnId, 'turn-a');
    expect(client.sends, 0);
    expect(_composer(tester).controller!.text, draft);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final change in ['turn', 'permission']) {
    testWidgets(
      'an open draft menu refuses a changed $change and preserves the draft',
      (tester) async {
        client.features['steer'] = {'available': true};
        client.running();
        await _mount(tester, host);
        await _open(tester, client);
        await tester.enterText(find.byType(TextField), 'Original execution');
        await tester.pumpAndSettle();
        await tester.longPress(find.byKey(const ValueKey('composer-send')));
        await tester.pumpAndSettle();
        expect(find.text('Steer'), findsOneWidget);
        if (change == 'turn') {
          client.state = LiveState.fromJson({
            ...client.state.json,
            'revision': 3,
            'turnId': 'turn-b',
          });
          client.publish();
        } else {
          client.identity = Access.fromJson({
            ...client.identity!.json,
            'device': {
              ...client.identity!.device!.json,
              'advancedControl': false,
            },
          });
          host.synchronizeAccess();
        }
        await tester.pumpAndSettle();
        await tester.tap(find.text('Steer'));
        await tester.pumpAndSettle();
        if (change == 'permission') {
          expect(
            tester
                .widget<ComposerCircleButton>(
                  find.byKey(const ValueKey('composer-send')),
                )
                .onPressed,
            isNull,
          );
          expect(find.byKey(const ValueKey('composer-stop')), findsOneWidget);
        }
        expect(client.actions, isEmpty);
        expect(_composer(tester).controller!.text, 'Original execution');
        expect(_controller(tester).hasUncertainSend, false);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  testWidgets('a dismissed send menu sends nothing and opens again', (
    tester,
  ) async {
    client.features['queue-add'] = {'available': true};
    client.running();
    await _mount(tester, host);
    await _open(tester, client);
    await tester.enterText(find.byType(TextField), 'Keep this draft');
    await tester.pumpAndSettle();
    await tester.longPress(find.byKey(const ValueKey('composer-send')));
    await tester.pumpAndSettle();
    expect(find.text('Add to queue'), findsOneWidget);
    await tester.tapAt(const Offset(10, 100));
    await tester.pumpAndSettle();
    expect(find.text('Add to queue'), findsNothing);
    await tester.longPress(find.byKey(const ValueKey('composer-send')));
    await tester.pumpAndSettle();
    expect(find.text('Add to queue'), findsOneWidget);
    expect(client.actions, isEmpty);
    expect(_composer(tester).controller!.text, 'Keep this draft');
    expect(find.byKey(const ValueKey('composer-send')), findsOneWidget);
    expect(find.byKey(const ValueKey('composer-stop')), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('running v1 Claude queues on tap and offers options on hold', (
    tester,
  ) async {
    client.features.addAll({
      'queue-add': {'available': true},
      'steer': {'available': true},
    });
    client.running();
    client.enableManagedClaudeAdmission();
    host.synchronizeAccess();
    await _mount(tester, host, agent: 'claude-code', sendWhileRunning: 'queue');
    await _open(tester, client);
    const text = 'Continue';
    final send = find.byKey(const ValueKey('composer-send'));
    await tester.enterText(find.byType(TextField), text);
    await tester.pumpAndSettle();
    await tester.tap(send);
    await tester.pumpAndSettle();
    expect(client.actions.single.$1, 'queue-add');
    expect(client.actions.single.$3['text'], text);
    expect(client.admissionSends, isEmpty);
    expect(client.sends, 0);

    await tester.enterText(find.byType(TextField), 'Another task');
    await tester.pumpAndSettle();
    await tester.longPress(send);
    await tester.pumpAndSettle();
    expect(find.text('Add to queue'), findsOneWidget);
    expect(find.text('Steer'), findsOneWidget);
    expect(client.actions, hasLength(1));
    expect(client.admissionSends, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('the displayed reply to this phone can follow the v1 send path', (
    tester,
  ) async {
    client.features['queue-add'] = {'available': true};
    client.enableManagedClaudeAdmission();
    host.synchronizeAccess();
    await _mount(tester, host, agent: 'claude-code');
    await _open(tester, client);
    final send = find.byKey(const ValueKey('composer-send'));
    await tester.enterText(find.byType(TextField), 'First task');
    await tester.pumpAndSettle();
    await tester.tap(send);
    await tester.pumpAndSettle();
    final request = client.admissionSends.single.$1.requestId!;
    client.state = LiveState.fromJson({
      ...client.state.json,
      'revision': 3,
      'status': 'running',
      'turnId': request,
      'sendEnabled': false,
    });
    final controller = _controller(tester);
    final reply = {
      'id': 'reply',
      'kind': 'agent-message',
      'content': 'The first task is finished.',
    };
    controller.history.mergePage(
      ConversationEventPage.fromJson({
        'events': [
          {
            ...reply,
            'id': 'old-reply',
            'turn_id': 'previous-transcript-turn',
            'content': 'An older reply.',
          },
          {
            ...reply,
            'id': 'commentary',
            'turn_id': request,
            'message_phase': 'commentary',
            'content': 'Looking at the files.',
          },
          {
            ...reply,
            'id': 'update',
            'turn_id': request,
            'claude_update_summary': true,
            'content': 'Progress summary.',
          },
        ],
      }),
    );
    client.publish();
    await tester.enterText(find.byType(TextField), 'Next task');
    await tester.pumpAndSettle();
    expect(controller.canSend, isFalse);

    controller.history.mergePage(
      ConversationEventPage.fromJson({
        'events': [
          {...reply, 'turn_id': request, 'content': 'An interim message.'},
          {
            'id': 'tool',
            'kind': 'tool-call',
            'turn_id': request,
            'tool_name': 'Read',
            'tool_status': 'running',
          },
        ],
      }),
    );
    client.publish();
    await tester.pumpAndSettle();
    expect(controller.canSend, isFalse);
    controller.history.mergePage(
      ConversationEventPage.fromJson({
        'events': [
          {...reply, 'id': 'closing-reply', 'turn_id': request},
        ],
      }),
    );
    client.publish();
    await tester.pumpAndSettle();
    expect(
      find.text('The first task is finished.', findRichText: true),
      findsOneWidget,
    );
    final currentRuntime = client.state;
    client.state = LiveState.fromJson({
      ...currentRuntime.json,
      'runtimeBootId': 'new-runtime',
    });
    client.publish();
    await tester.pumpAndSettle();
    expect(controller.canSend, isFalse);
    client.state = currentRuntime;
    client.publish();
    await tester.pumpAndSettle();
    expect(controller.canSend, isTrue);
    await tester.tap(send);
    await tester.pumpAndSettle();
    expect(client.admissionSends, hasLength(2));
    expect(client.admissionSends.last.$1.expectedRevision, 3);
    expect(client.admissionSends.last.$2, 'Next task');
    expect(client.actions, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('an unknown send stays unconfirmed while the next draft queues', (
    tester,
  ) async {
    client.features['queue-add'] = {'available': true};
    client.enableManagedClaudeAdmission();
    client.admissionOutcomeUnknown = true;
    host.synchronizeAccess();
    await _mount(tester, host, agent: 'claude-code', sendWhileRunning: 'queue');
    await _open(tester, client);
    final field = find.byType(TextField);
    final send = find.byKey(const ValueKey('composer-send'));
    await tester.enterText(field, 'First task');
    await tester.pumpAndSettle();
    await tester.tap(send);
    await tester.pumpAndSettle();
    final firstRequest = client.admissionSends.single.$1.requestId!;
    client.state = LiveState.fromJson({
      ...client.state.json,
      'revision': 3,
      'status': 'running',
      'turnId': firstRequest,
      'sendEnabled': false,
    });
    client.publish();
    await tester.enterText(field, 'Next task');
    await tester.pumpAndSettle();
    await tester.pump(const Duration(minutes: 2));
    final badge = find.byKey(ValueKey('message-receipt:$firstRequest'));
    expect(tester.widget<Text>(badge).data, 'Outcome unconfirmed');
    await tester.tap(send);
    await tester.pumpAndSettle();
    expect(client.actions.single.$1, 'queue-add');
    expect(client.actions.single.$2.requestId, isNot(firstRequest));
    expect(client.actions.single.$3['text'], 'Next task');
    expect(client.admissionSends, hasLength(1));
    expect(tester.widget<Text>(badge).data, 'Outcome unconfirmed');
    expect(_controller(tester).trackedUncertainSendRequestIds, [firstRequest]);

    // A pending request is usable only alongside the host's matching turn
    // and a reply actually in the transcript.
    final controller = _controller(tester);
    controller.history.mergePage(
      ConversationEventPage.fromJson({
        'events': [
          {
            'id': 'reply',
            'kind': 'agent-message',
            'turn_id': firstRequest,
            'content': 'The first task is finished.',
          },
        ],
      }),
    );
    client.publish();
    await tester.pumpAndSettle();
    expect(controller.canSend, isTrue);
    expect(client.admissionSends, hasLength(1));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final operation in ['steer', 'queue-add']) {
    testWidgets(
      '$operation submits text, attachment, resource and history reference from the composer',
      (tester) async {
        client.features.addAll({
          for (final key in ['steer', 'queue-add', 'attachments', 'resources'])
            key: {'available': true},
        });
        client.running();
        await _mount(tester, host);
        await _open(tester, client);
        final controller = _controller(tester);
        // Picker/upload behavior has dedicated tests; seed their completed output
        // here and verify the real composer dispatches every part of the draft.
        controller.attachments = [
          UploadedAttachment.fromJson({
            'id': 'attachment-a',
            'name': 'review.txt',
            'version': 'v1',
            'size': 5,
          }),
        ];
        controller.toggleResource('resource-a');
        final reference = HistoryReference(
          location: HistoryLocation(
            sessionId: 'old-session',
            recordId: 'old-record',
            chunkId: 'chunk-a',
            sourceRevision: 'source-a',
          ),
          start: 0,
          end: 5,
          contentHash: 'a' * 64,
        );
        await controller.addReference(reference);
        await tester.enterText(
          find.byType(TextField),
          'Review the attached text',
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('composer-attachment-card:attachment-a')),
          findsOneWidget,
        );
        if (operation == 'steer') {
          // While the agent runs, a tap inserts into the turn by default.
          await tester.tap(find.byKey(const ValueKey('composer-send')));
          await tester.pumpAndSettle();
        } else {
          // A long press offers the other way.
          await tester.longPress(find.byKey(const ValueKey('composer-send')));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Add to queue'));
          await tester.pumpAndSettle();
        }
        expect(client.actions, hasLength(1));
        final (action, context, parameters) = client.actions.single;
        expect(action, operation);
        expect(context.expectedRevision, 2);
        expect(parameters['text'], 'Review the attached text');
        expect(parameters['attachmentIds'], ['attachment-a']);
        expect(parameters['resourceIds'], ['resource-a']);
        expect(parameters['historyReferences'], [reference.json]);
        expect(parameters['turnId'], operation == 'steer' ? 'turn-a' : isNull);
        expect(_composer(tester).controller!.text, isEmpty);
        expect(
          find.byKey(const ValueKey('composer-attachment-card:attachment-a')),
          findsNothing,
        );
        expect(client.sends, 0);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  testWidgets(
    'a changed turn during reference validation does not dispatch or erase the draft',
    (tester) async {
      client.features['steer'] = {'available': true};
      client.running();
      await _mount(tester, host);
      await _open(tester, client);
      final controller = _controller(tester);
      final reference = HistoryReference(
        location: HistoryLocation(
          sessionId: 'old-session',
          recordId: 'old-record',
          chunkId: 'chunk-a',
          sourceRevision: 'source-a',
        ),
        start: 0,
        end: 5,
        contentHash: 'a' * 64,
      );
      await controller.addReference(reference);
      await tester.enterText(find.byType(TextField), 'For the original turn');
      await tester.pumpAndSettle();
      client.pendingReferences = Completer<HistoryReferencesResult>();
      await tester.longPress(find.byKey(const ValueKey('composer-send')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Steer'));
      await tester.pump(const Duration(milliseconds: 400));
      expect(controller.acting, true);
      client.state = LiveState.fromJson({
        ...client.state.json,
        'revision': 3,
        'turnId': 'turn-b',
      });
      client.publish();
      await tester.pump();
      client.pendingReferences!.complete(
        HistoryReferencesResult.fromJson({
          'references': [
            {'reference': reference.json, 'content': 'quote'},
          ],
        }),
      );
      await tester.pumpAndSettle();
      expect(client.actions, isEmpty);
      expect(_composer(tester).controller!.text, 'For the original turn');
      expect(find.text('old-record'), findsOneWidget);
      expect(controller.hasUncertainSend, false);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
