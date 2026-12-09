import 'dart:async';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/conversations/chat_composer.dart';
import 'package:agentkib_remote/conversations/conversation_controller.dart';
import 'package:agentkib_remote/conversations/conversation_header.dart';
import 'package:agentkib_remote/conversations/conversation_screen.dart';
import 'package:agentkib_remote/conversations/conversation_state_store.dart';
import 'package:agentkib_remote/conversations/tool_details.dart';
import 'package:agentkib_remote/ui/common.dart';
import 'package:agentkib_remote/ui/app_theme.dart';
import 'package:agentkib_remote/ui/question_card.dart';
import 'package:agentkib_remote/ui/tool_activity.dart';
import 'package:agentkib_remote/conversations/conversation_status.dart';
import 'package:agentkib_remote/conversations/new_conversation_screen.dart';
import 'package:agentkib_remote/conversations/advanced_screen.dart';
import 'package:agentkib_remote/core/strings.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'support/fakes.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'support/sheet_actions.dart';

/// Lets a dialog and data settle while a status mark keeps turning.
Future<void> settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

void main() {
  late HostRepository host;
  late ScreenClient client;
  var providerOwnsHost = false;
  setUp(() async {
    providerOwnsHost = false;
    host = HostRepository(
      MemorySecrets(),
      clientFactory: (connection, _, _) => client = ScreenClient(connection),
    );
    await host.connect('https://synthetic.example.test');
  });
  tearDown(() {
    if (!providerOwnsHost) host.dispose();
  });
  Future<void> chat(
    WidgetTester tester, {
    SessionSummary? session,
    Size? size,
    double textScale = 1,
    bool streamReady = true,
  }) async {
    providerOwnsHost = true;
    if (size != null) {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
    }
    await tester.pumpWidget(
      ProviderScope(
        overrides: [hostProvider.overrideWith((ref) => host)],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          builder: textScale == 1
              ? null
              : (context, child) => MediaQuery(
                  data: MediaQuery.of(
                    context,
                  ).copyWith(textScaler: TextScaler.linear(textScale)),
                  child: child!,
                ),
          home: ConversationScreen(session: session ?? testSession()),
        ),
      ),
    );
    await tester.pumpAndSettle();
    if (streamReady) {
      client.ready();
      await tester.pumpAndSettle();
    }
  }

  testWidgets(
    'Chinese and emoji input are sent once, draft clears only on accepted result',
    (tester) async {
      await chat(tester);
      await tester.enterText(find.byType(TextField), '你好 👩🏽‍💻\n下一行');
      await tester.pump();
      await tester.tap(find.byTooltip('Send'));
      await tester.pumpAndSettle();
      expect(client.sends, 1);
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        isEmpty,
      );
      expect(find.text('Accepted by computer'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
  for (final supportsLongDrafts in [false, true]) {
    testWidgets(
      '${supportsLongDrafts ? 'new' : 'old'} host keeps a pasted 200,000-character draft intact',
      (tester) async {
        if (supportsLongDrafts) {
          client.identity = Access.fromJson({
            ...client.identity!.json,
            'messageTextLimitBytes':
                AgentKibRemoteContract.sessionMessageLimits['bytes'],
          });
          await tester.runAsync(host.refresh);
        }
        await chat(tester, session: testSession(agent: 'claude-code'));
        final draft = '简体中文' * 50000;
        final messenger = tester.binding.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(SystemChannels.platform, (
          call,
        ) async {
          if (call.method == 'Clipboard.getData') return {'text': draft};
          return null;
        });
        addTearDown(
          () =>
              messenger.setMockMethodCallHandler(SystemChannels.platform, null),
        );
        final field = find.byType(TextField);
        await tester.showKeyboard(field);
        await tester
            .state<EditableTextState>(
              find.descendant(of: field, matching: find.byType(EditableText)),
            )
            .pasteText(SelectionChangedCause.toolbar);
        await tester.pump();
        expect(tester.widget<TextField>(field).controller!.text, draft);
        final send = find.byKey(const ValueKey('composer-send'));
        expect(
          tester.widget<ComposerCircleButton>(send).onPressed,
          supportsLongDrafts ? isNotNull : isNull,
        );
        if (supportsLongDrafts) {
          await tester.tap(send);
          await tester.pumpAndSettle();
        }
        expect(client.sentDrafts, supportsLongDrafts ? [draft] : isEmpty);
      },
    );
  }
  testWidgets('a second tap cannot send the untouched unconfirmed draft', (
    tester,
  ) async {
    await chat(tester);
    client.onSend = () async => throw const ApiException(
      'network_unknown',
      controlOutcome: 'unknown',
      requestId: 'unconfirmed-request',
    );
    final field = find.byType(TextField);
    final send = find.byKey(const ValueKey('composer-send'));
    const draft = 'Submit this draft once';
    await tester.enterText(field, draft);
    await tester.pump();
    await tester.tap(send);
    await tester.pumpAndSettle();
    expect(client.sends, 1);
    expect(tester.widget<TextField>(field).controller!.text, isEmpty);
    expect(find.text(draft), findsOneWidget);
    expect(tester.widget<ComposerCircleButton>(send).onPressed, isNull);

    await tester.tap(send, warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(client.sends, 1);
  });
  testWidgets('relay snapshot rejection shows one status and keeps the draft', (
    tester,
  ) async {
    await tester.runAsync(
      () => host.connect('https://${'a' * 32}.control.remote.agentkib.com'),
    );
    client.rejectRelaySnapshot = true;
    await chat(tester, streamReady: false);

    const draft = 'Send one message via the relay';
    final field = find.byType(TextField);
    await tester.enterText(field, draft);
    await tester.pump();
    final send = find.byKey(const ValueKey('composer-send'));
    expect(tester.widget<ComposerCircleButton>(send).onPressed, isNotNull);

    await tester.tap(send);
    await tester.pumpAndSettle();
    expect(client.relaySnapshotDrafts, [draft]);
    expect(client.sends, 0);
    expect(tester.widget<TextField>(field).controller!.text, draft);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('conversation-status')),
        matching: find.text('Remote access temporarily unavailable'),
      ),
      findsOneWidget,
    );
    expect(find.byType(ErrorNotice), findsNothing);
    expect(find.byType(SnackBar), findsNothing);
    expect(find.byKey(const ValueKey('conversation-verify')), findsNothing);
  });

  testWidgets(
    'uncertain send uses its local row and preserves the composer layout',
    (tester) async {
      await chat(tester);
      client.onSend = () async {
        client.pending = [
          const PendingControl(
            requestId: '6a44f107-15e7-41ab-a66d-f85bd9a84ace',
            kind: 'send',
            sessionId: 'session-test',
          ),
        ];
        throw const ApiException('network_unknown', controlOutcome: 'unknown');
      };
      await tester.enterText(find.byType(TextField), 'Only once');
      await tester.pumpAndSettle();
      final composerBefore = tester.getRect(
        find.byKey(const ValueKey('conversation-composer-body')),
      );
      await tester.tap(find.byTooltip('Send'));
      await tester.pumpAndSettle();
      expect(client.sends, 1);
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        isEmpty,
      );
      expect(find.text('Only once'), findsOneWidget);
      expect(find.byKey(const ValueKey('conversation-verify')), findsNothing);
      expect(find.byKey(const ValueKey('session-status-slot-b')), findsNothing);
      expect(find.text('Outcome unconfirmed'), findsNothing);
      expect(find.text('Checking'), findsOneWidget);
      expect(
        find.textContaining('will not be sent again automatically'),
        findsNothing,
      );
      expect(find.text('Verify result'), findsNothing);
      expect(find.byKey(const ValueKey('error-refresh')), findsNothing);
      expect(find.byType(SnackBar), findsNothing);
      // An unbound receipt does not move the composer capsule.
      final composerAfter = tester.getRect(
        find.byKey(const ValueKey('conversation-composer-body')),
      );
      expect(composerAfter.top, closeTo(composerBefore.top, 0.5));
      expect(composerAfter.bottom, closeTo(composerBefore.bottom, 0.5));
      final send = find.byKey(const ValueKey('composer-send'));
      expect(tester.widget<ComposerCircleButton>(send).onPressed, isNull);
      await tester.tap(send, warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(client.sends, 1);

      await tester.enterText(find.byType(TextField), 'Independent new draft');
      await tester.pump();
      expect(tester.widget<ComposerCircleButton>(send).onPressed, isNotNull);
    },
  );
  testWidgets('revocation removes messages and composer immediately', (
    tester,
  ) async {
    await chat(tester);
    await tester.enterText(find.byType(TextField), 'private draft');
    client.identity = Access.fromJson({'status': 'ended'});
    host.synchronizeAccess();
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNothing);
    expect(find.byType(MessageCard), findsNothing);
    expect(find.byKey(const ValueKey('host-changed')), findsOneWidget);
    expect(find.text('Computer disconnected or changed'), findsOneWidget);
    expect(find.byKey(const ValueKey('host-changed-back')), findsOneWidget);
  });
  testWidgets(
    'question preserves multiple choices and blocks stale form submission',
    (tester) async {
      final question = UserQuestionRequest.fromJson({
        'requestId': 'question-1',
        'turnId': 'turn',
        'supported': true,
        'method': 'item/tool/requestUserInput',
        'questions': [
          {
            'id': 'targets',
            'question': 'Choose targets',
            'multiSelect': true,
            'allowCustom': true,
            'options': [
              {'label': 'iOS'},
              {'label': 'Android'},
            ],
          },
        ],
      });
      client.state = LiveState.fromJson({
        ...idleLive().json,
        'questions': [question.json],
      });
      final c = ConversationController(host, testSession());
      await c.initialize();
      client.ready();
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: InteractionScreen(controller: c),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Choose targets'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('iOS'));
      await tester.tap(find.text('Android'));
      await tester.pump();
      client.state = idleLive(2);
      await tapSheetAction(tester, 'question-submit');
      await tester.pumpAndSettle();
      expect(client.lastAnswers, isNull);
      await tester.pumpWidget(const SizedBox());
      c.dispose();
    },
  );
  testWidgets(
    'several questions take single, multiple and custom answers, then expire',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(400, 1400));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final question = UserQuestionRequest.fromJson({
        'requestId': 'question-2',
        'turnId': 'turn',
        'supported': true,
        'method': 'item/tool/requestUserInput',
        'questions': [
          {
            'id': 'bar',
            'question': 'Which tab bar?',
            'allowCustom': true,
            'options': [
              {'label': 'Native', 'description': 'Recommended'},
              {'label': 'Drawn'},
            ],
          },
          {
            'id': 'pages',
            'question': 'Which pages?',
            'multiSelect': true,
            'options': [
              {'label': 'Composer'},
              {'label': 'Approvals'},
            ],
          },
        ],
      });
      Future<ConversationController> open() async {
        client.state = LiveState.fromJson({
          ...idleLive().json,
          'questions': [question.json],
        });
        final c = ConversationController(host, testSession());
        await c.initialize();
        client.ready();
        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            home: InteractionScreen(controller: c),
          ),
        );
        await tester.pumpAndSettle();
        // The list names every question of the request in one row.
        await tester.tap(find.textContaining('Which tab bar?'));
        await tester.pumpAndSettle();
        return c;
      }

      var c = await open();
      expect(find.text('Question 1 of 2'), findsOneWidget);
      expect(find.text('Question 2 of 2'), findsOneWidget);
      expect(find.text('Single choice'), findsOneWidget);
      expect(find.text('Multiple choice'), findsOneWidget);
      expect(sheetActionEnabled(tester, 'question-submit'), isFalse);
      // The custom answer replaces the single choice and opens its field.
      await tester.tap(find.text('Native'));
      await tester.tap(find.byKey(const ValueKey('question-custom-bar')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('question-text-bar')),
        'Native, drawn below iOS 18',
      );
      await tester.tap(find.text('Composer'));
      await tester.tap(find.text('Approvals'));
      await tester.pump();
      expect(sheetActionEnabled(tester, 'question-submit'), isTrue);
      await tapSheetAction(tester, 'question-submit');
      await tester.pumpAndSettle();
      expect(client.lastAnswers, {
        'bar': ['Native, drawn below iOS 18'],
        'pages': ['Composer', 'Approvals'],
      });
      await tester.pumpWidget(const SizedBox());
      c.dispose();

      client.lastAnswers = null;
      c = await open();
      await tester.tap(find.text('Drawn'));
      await tester.pump();
      client.state = idleLive(2);
      client.ready();
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('question-expired')), findsOneWidget);
      expect(sheetActionEnabled(tester, 'question-submit'), isFalse);
      expect(client.lastAnswers, isNull);
      await tester.pumpWidget(const SizedBox());
      c.dispose();
    },
  );
  final connectionHeader = find.byType(ConversationHeader);
  final connectionLost = find.descendant(
    of: connectionHeader,
    matching: find.text('Connection lost'),
  );
  final oldConnectionDot = find.byKey(
    const ValueKey('conversation-connection-dot'),
  );

  for (final edited in [false, true]) {
    testWidgets(
      'reconnection verifies only the submitted draft (edited=$edited)',
      (tester) async {
        await chat(tester);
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
        await tester.enterText(find.byType(TextField), 'original');
        await tester.pump();
        await tester.tap(find.byTooltip('Send'));
        await tester.pumpAndSettle();
        if (edited) {
          await tester.enterText(find.byType(TextField), 'new thought');
          await tester.pump();
        }
        client.disconnect();
        await tester.pumpAndSettle();
        // Under 2s: silent (desktop #378).
        expect(connectionLost, findsNothing);
        expect(oldConnectionDot, findsNothing);
        await tester.pump(ConversationStatusStrip.settleDelay);
        await settle(tester);
        expect(connectionLost, findsOneWidget);
        expect(oldConnectionDot, findsNothing);
        expect(find.text('Connection lost, restoring…'), findsNothing);
        expect(find.byKey(const ValueKey('conversation-verify')), findsNothing);
        expect(find.byKey(const ValueKey('error-refresh')), findsNothing);
        expect(find.byType(SnackBar), findsNothing);
        expect(
          tester.widget<TextField>(find.byType(TextField)).controller!.text,
          edited ? 'new thought' : '',
        );
        client.receiptStatus = 'accepted';
        client.pending = [];
        client.ready();
        await tester.pumpAndSettle();
        expect(
          tester.widget<TextField>(find.byType(TextField)).controller!.text,
          edited ? 'new thought' : '',
        );
        expect(client.sends, 1);
        expect(find.byKey(const ValueKey('conversation-verify')), findsNothing);
        expect(connectionLost, findsNothing);
        expect(oldConnectionDot, findsNothing);
      },
    );
  }

  Future<void> pauseAndReturnInactive(WidgetTester tester) async {
    host.setForeground(false);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump(const Duration(seconds: 4));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
  }

  testWidgets('a pending relay stream does not report the computer offline', (
    tester,
  ) async {
    await tester.runAsync(
      () => host.connect(
        'https://00000000000000000000000000000000.control.remote.agentkib.com',
        name: 'Synthetic computer',
      ),
    );
    expect(host.connectionIsOffline, isFalse);
    expect(client.connection.isOfficialRelay, isTrue);
    await chat(tester, streamReady: false);
    final slot = find.byKey(const ValueKey('session-status-slot-a'));
    final retry = find.byKey(const ValueKey('slot-a-retry-connection'));
    final connecting = find.text('Connecting to Synthetic computer');
    expect(slot, findsNothing);
    expect(connecting, findsNothing);

    await tester.pump(ConversationStatusStrip.settleDelay);
    expect(find.text('Synthetic computer offline'), findsNothing);
    expect(
      find.descendant(of: connectionHeader, matching: connecting),
      findsOneWidget,
    );
    expect(connecting, findsOneWidget);
    expect(retry, findsNothing);
    expect(slot, findsNothing);
    expect(oldConnectionDot, findsNothing);

    client.ready();
    await tester.pumpAndSettle();
    expect(slot, findsNothing);
    expect(connecting, findsNothing);
    expect(find.text('Hello'), findsOneWidget);
  });

  testWidgets('only repeated computer failures show the named offline status', (
    tester,
  ) async {
    client.identity = Access.fromJson({
      ...client.identity!.json,
      'device': {...client.identity!.device!.json, 'settings': true},
    });
    host.synchronizeAccess();
    client.settingsAvailable = true;
    client.state = client.state.merge({
      'settings': {
        'sessionId': 'session-test',
        'revision': client.state.revision,
        'available': true,
        'current': {
          'modelId': 'fixture-model',
          'policyId': 'workspace-write-on-request',
        },
      },
    });
    await chat(tester);
    final slot = find.byKey(const ValueKey('session-status-slot-a'));
    final offline = find.descendant(
      of: slot,
      matching: find.text('synthetic.example.test offline'),
    );
    final retry = find.descendant(
      of: slot,
      matching: find.byKey(const ValueKey('slot-a-retry-connection')),
    );
    final field = find.byType(TextField);
    await tester.enterText(field, 'Draft remains offline');
    await tester.pump();
    final focus = tester.widget<TextField>(field).focusNode!;
    final input = find.byType(ChatComposer);
    final connected = tester.widget<ChatComposer>(input);
    expect(connected.onAdd, isNotNull);
    expect(connected.onModel, isNotNull);
    expect(connected.onPermission, isNotNull);
    const recoveryFailure = ConnectionRouteFailure(
      route: ConnectionRouteState.public,
      stage: ConnectionRouteFailureStage.recovery,
      category: ConnectionRouteFailureCategory.timeout,
    );

    client.disconnect();
    client.changeRoute(ConnectionRouteState.recovering);
    client.failures.add(recoveryFailure);
    await tester.pump();
    expect(focus.hasFocus, isTrue);
    expect(tester.widget<ChatComposer>(input).onAdd, isNull);
    await tester.pump(ConversationStatusStrip.settleDelay);
    expect(connectionLost, findsOneWidget);
    expect(offline, findsNothing);
    expect(retry, findsNothing);

    client.failures.add(recoveryFailure);
    await settle(tester);
    expect(offline, findsOneWidget);
    expect(find.text('synthetic.example.test offline'), findsOneWidget);
    expect(find.text('Connection lost'), findsNothing);
    expect(oldConnectionDot, findsNothing);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('conversation-floating-footer')),
        matching: offline,
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byType(ConversationHeader),
        matching: find.textContaining('offline'),
      ),
      findsNothing,
    );
    final composer = tester.widget<ChatComposer>(input);
    expect(composer.onAdd, isNull);
    expect(composer.onSend, isNull);
    expect(composer.onSendLongPress, isNull);
    expect(composer.onPermission, isNull);
    expect(composer.onModel, isNull);
    expect(composer.model, isNotNull);
    expect(composer.permission, isNotNull);
    expect(composer.enabled, isTrue);
    expect(focus.hasFocus, isTrue);
    final addButton = find.byKey(const ValueKey('composer-attach'));
    expect(addButton, findsOneWidget);
    expect(
      tester.widget<TextField>(field).controller!.text,
      'Draft remains offline',
    );
    await tester.enterText(field, 'Draft edited offline');
    await tester.pump();
    expect(focus.hasFocus, isTrue);
    focus.unfocus();
    tester.widget<TextField>(field).controller!.clear();
    await settle(tester);
    expect(
      tester.getRect(field).left,
      greaterThanOrEqualTo(tester.getRect(addButton).right),
    );
    await tester.enterText(field, 'Draft edited offline');
    await tester.pump();
    expect(retry.hitTestable(), findsOneWidget);
    expect(tester.widget<TextButton>(retry).onPressed, isNotNull);

    client.changeRoute(ConnectionRouteState.public);
    client.ready();
    await tester.pumpAndSettle();
    expect(slot, findsNothing);
    expect(focus.hasFocus, isTrue);
    expect(
      tester.widget<TextField>(field).controller!.text,
      'Draft edited offline',
    );
    expect(find.text('Hello'), findsOneWidget);
  });

  testWidgets('connection loss disables only remote attachment actions', (
    tester,
  ) async {
    UploadedAttachment file(String id) => UploadedAttachment.fromJson({
      'id': id,
      'name': '$id.txt',
      'mime': 'text/plain',
      'version': '1',
    });
    final uploaded = file('uploaded');
    final expired = file('expired');
    client.availableAttachments = [uploaded];
    client.identity = Access.fromJson({
      ...client.identity!.json,
      'historySearch': true,
      'historySearchScope': 'test-scope',
    });
    host.synchronizeAccess();
    await chat(tester, size: const Size(540, 844));
    final store = ProviderScope.containerOf(
      tester.element(find.byType(ConversationScreen)),
    ).read(conversationStateProvider);
    final controller = store.acquire(testSession());
    addTearDown(() => store.release(controller));
    controller.attachments = [uploaded, expired];
    controller.invalidAttachmentIds.add(expired.id);
    controller.references = [
      HistoryReference.fromJson({'recordId': 'ref'}),
    ];
    controller.draftUploads = [
      DraftAttachmentUpload(
        id: 'failed',
        name: 'failed.txt',
        mime: 'text/plain',
        size: 1,
        openStream: () => Stream.value([1]),
        status: DraftUploadStatus.failed,
      ),
    ];
    await tester.enterText(find.byType(TextField), 'Keep this draft');
    await settle(tester);

    final retry = find.byKey(const ValueKey('attachment-retry'));
    final removeUploaded = find.byTooltip('Remove uploaded.txt');
    final removeExpired = find.byTooltip('Remove expired.txt');
    final removeFailed = find.byTooltip('Remove failed.txt');
    final composer = find.byType(ChatComposer);
    final referenceLabel = tester.element(composer).strings.reference;
    final removeReference = find.byTooltip('Remove $referenceLabel');
    VoidCallback? removal(String id) => tester
        .widget<ChatComposer>(composer)
        .attachments
        .singleWhere((item) => item.keyId == id)
        .onRemove;
    expect(tester.widget<InkWell>(retry).onTap, isNotNull);
    expect(removal(uploaded.id), isNotNull);

    const failure = ConnectionRouteFailure(
      route: ConnectionRouteState.public,
      stage: ConnectionRouteFailureStage.recovery,
      category: ConnectionRouteFailureCategory.timeout,
    );
    client.disconnect();
    client.changeRoute(ConnectionRouteState.recovering);
    await settle(tester);
    expect(tester.widget<InkWell>(retry).onTap, isNull);
    expect(removal(uploaded.id), isNull);
    client.failures.add(failure);
    client.failures.add(failure);
    await tester.pump();
    await tester.pump(ConversationStatusStrip.settleDelay);
    await settle(tester);
    expect(find.text('synthetic.example.test offline'), findsOneWidget);
    expect(tester.widget<InkWell>(retry).onTap, isNull);
    expect(removeUploaded, findsOneWidget);
    expect(removal(uploaded.id), isNull);

    await tester.tap(retry);
    await tester.tap(removeUploaded);
    expect(client.deletedAttachments, isEmpty);
    expect(controller.draftUploads.single.status, DraftUploadStatus.failed);
    expect(controller.attachments, hasLength(2));
    expect(removal(expired.id), isNotNull);
    expect(removal('ref:ref'), isNotNull);
    expect(removal('failed'), isNotNull);
    await tester.tap(removeReference);
    await settle(tester);
    await tester.tap(removeExpired);
    await settle(tester);
    expect(controller.references, isEmpty);
    expect(controller.attachments.single.id, uploaded.id);
    expect(client.deletedAttachments, isEmpty);

    client.changeRoute(ConnectionRouteState.public);
    client.ready();
    await tester.pumpAndSettle();
    expect(tester.widget<InkWell>(retry).onTap, isNotNull);
    expect(removal(uploaded.id), isNotNull);
    await tester.tap(removeUploaded);
    await tester.pumpAndSettle();
    expect(client.deletedAttachments, ['uploaded']);
    expect(controller.attachments, isEmpty);

    client.changeRoute(ConnectionRouteState.recovering);
    await settle(tester);
    await tester.tap(removeFailed);
    await settle(tester);
    expect(controller.draftUploads, isEmpty);
    expect(client.deletedAttachments, ['uploaded']);
  });

  testWidgets(
    'foreground resume discards a stale offline status and settles at 2s',
    (tester) async {
      await chat(tester);
      final offline = find.text('synthetic.example.test offline');
      const recoveryFailure = ConnectionRouteFailure(
        route: ConnectionRouteState.public,
        stage: ConnectionRouteFailureStage.recovery,
        category: ConnectionRouteFailureCategory.timeout,
      );
      client.disconnect();
      client.changeRoute(ConnectionRouteState.recovering);
      client.failures.add(recoveryFailure);
      client.failures.add(recoveryFailure);
      await tester.pump();
      await tester.pump(ConversationStatusStrip.settleDelay);
      expect(offline, findsOneWidget);
      final access = client.foregroundAccess = Completer<Access>();
      addTearDown(() => access.complete(client.identity!));

      await pauseAndReturnInactive(tester);
      expect(oldConnectionDot, findsNothing);
      expect(connectionLost, findsNothing);
      expect(offline, findsNothing);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      const lastTick = Duration(milliseconds: 1);
      await tester.pump(const Duration(milliseconds: 1999));
      expect(oldConnectionDot, findsNothing);
      expect(connectionLost, findsNothing);
      expect(offline, findsNothing);

      await tester.pump(lastTick);
      expect(oldConnectionDot, findsNothing);
      expect(connectionLost, findsOneWidget);
      expect(offline, findsNothing);
      expect(find.text('Connecting to synthetic.example.test'), findsNothing);
      expect(find.byKey(const ValueKey('slot-a-retry-connection')), findsNothing);
    },
  );

  testWidgets('reopening a cached conversation shows Connecting at 2s', (
    tester,
  ) async {
    final session = testSession();
    final open = ValueNotifier(true);
    addTearDown(open.dispose);
    providerOwnsHost = true;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [hostProvider.overrideWith((ref) => host)],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: ValueListenableBuilder(
            valueListenable: open,
            builder: (context, isOpen, _) => isOpen
                ? ConversationScreen(session: session)
                : const SizedBox(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    client.ready();
    await tester.pumpAndSettle();

    final strip = find.byType(ConversationStatusStrip);
    final controller = tester.widget<ConversationStatusStrip>(strip).controller;
    expect(controller.connected, isTrue);
    open.value = false;
    await tester.pump();
    expect(strip, findsNothing);
    expect(controller.suspended, isTrue);

    final access = client.foregroundAccess = Completer<Access>();
    addTearDown(() => access.complete(client.identity!));
    open.value = true;
    await tester.pump();
    await tester.pump();
    expect(
      tester.widget<ConversationStatusStrip>(strip).controller,
      same(controller),
    );
    final connecting = find.text('Connecting to synthetic.example.test');
    await tester.pump(const Duration(milliseconds: 1999));
    expect(connecting, findsNothing);
    expect(connectionLost, findsNothing);

    await tester.pump(const Duration(milliseconds: 1));
    expect(connectionLost, findsNothing);
    expect(connecting, findsOneWidget);
    expect(
      find.descendant(of: connectionHeader, matching: connecting),
      findsOneWidget,
    );
    expect(oldConnectionDot, findsNothing);
    expect(find.byKey(const ValueKey('slot-a-retry-connection')), findsNothing);
  });

  testWidgets('foreground resubscription keeps each message once', (tester) async {
    await chat(tester);

    await pauseAndReturnInactive(tester);
    expect(oldConnectionDot, findsNothing);
    expect(connectionLost, findsNothing);

    client.page = ConversationEventPage.fromJson({
      'events': [
        ...client.page.events.map((item) => item.json),
        {
          'id': 'while-away',
          'kind': 'user-message',
          'content': 'Message written in the background',
        },
      ],
    });

    await tester.runAsync(() async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await host.resume();
    });
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 350));
    expect(oldConnectionDot, findsNothing);
    expect(connectionLost, findsNothing);
    expect(find.text('Hello'), findsOneWidget);
    expect(
      find.text('Message written in the background'),
      findsOneWidget,
    );

    var stream = ConversationState(sessionId: testSession().id);
    void deliver(String type, int seq, JsonMap payload) {
      final event = SessionStreamEvent.fromJson({
        'protocolVersion': 2,
        'subscriptionId': 'resumed-stream',
        'sessionId': stream.sessionId,
        'runtimeBootId': 'boot-1',
        'epoch': 1,
        'seq': seq,
        'cursor': 'resumed-$seq',
        'type': type,
        'payload': payload,
      });
      stream = reduceSessionEvent(stream, event);
      client.updates.add(
        ConversationUpdate(
          state: stream,
          event: HostEvent(type: 'session-event', data: event.json),
        ),
      );
    }

    deliver('snapshot', 0, {
      'live': client.state.json,
      'items': client.page.events.map((item) => item.json).toList(),
    });
    stream = stream.copyWith(ready: true);
    client.updates.add(
      ConversationUpdate(
        state: stream,
        event: const HostEvent(type: 'session-ready'),
      ),
    );
    await tester.pumpAndSettle();
    deliver('item-upsert', 1, {
      'id': 'after-resubscribe',
      'kind': 'user-message',
      'content': 'Message received on the new stream',
    });
    await tester.pumpAndSettle();

    expect(oldConnectionDot, findsNothing);
    expect(connectionLost, findsNothing);
    expect(find.text('Hello'), findsOneWidget);
    expect(find.text('Message written in the background'), findsOneWidget);
    expect(find.text('Message received on the new stream'), findsOneWidget);
  });

  testWidgets('not dispatched leaves the original draft for a manual send', (
    tester,
  ) async {
    await chat(tester);
    client.onSend = () async {
      client.pending = [
        const PendingControl(
          requestId: 'not-executed',
          kind: 'send',
          sessionId: 'session-test',
        ),
      ];
      client.disconnect();
      throw const ApiException(
        'request_timeout',
        controlOutcome: 'unknown',
        requestId: 'not-executed',
      );
    };
    await tester.enterText(find.byType(TextField), 'Keep this message');
    await tester.pump();
    await tester.tap(find.byTooltip('Send'));
    await tester.pumpAndSettle();
    await tester.pump(ConversationStatusStrip.settleDelay);
    await settle(tester);
    expect(connectionLost, findsOneWidget);
    expect(oldConnectionDot, findsNothing);
    expect(find.text('Connection lost, restoring…'), findsNothing);
    expect(find.byKey(const ValueKey('conversation-verify')), findsNothing);
    expect(find.byType(SnackBar), findsNothing);
    client.receiptStatus = 'not-dispatched';
    client.pending = [];
    client.ready();
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      'Keep this message',
    );
    expect(find.byKey(const ValueKey('conversation-verify')), findsNothing);
    expect(connectionLost, findsNothing);
    expect(oldConnectionDot, findsNothing);
    expect(
      tester
          .widget<ComposerCircleButton>(
            find.byKey(const ValueKey('composer-send')),
          )
          .onPressed,
      isNotNull,
    );
    expect(client.sends, 1);
    client.onSend = null;
    await tester.tap(find.byTooltip('Send'));
    await tester.pumpAndSettle();
    expect(client.sends, 2);
  });

  testWidgets('a generic conversation error has no refresh action', (
    tester,
  ) async {
    await chat(tester);
    client.onSend = () async => throw const ApiException(
      'reported_failure',
      controlOutcome: 'not-dispatched',
    );
    await tester.enterText(find.byType(TextField), 'Keep despite rejection');
    await tester.pump();
    await tester.tap(find.byTooltip('Send'));
    await tester.pumpAndSettle();
    final tail = find.byKey(const ValueKey('conversation-transcript-tail'));
    expect(
      find.descendant(
        of: tail,
        matching: find.text('Action not completed'),
      ),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('error-refresh')), findsNothing);
    expect(find.textContaining('Try refreshing'), findsNothing);
    expect(find.byKey(const ValueKey('conversation-verify')), findsNothing);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      'Keep despite rejection',
    );
  });
  testWidgets(
    'tool activity expands inline and revocation removes private details',
    (tester) async {
      client.page = ConversationEventPage.fromJson({
        'events': [
          {
            'id': 'tool',
            'kind': 'tool-output',
            'tool_name': 'Shell',
            'content': 'private command output',
          },
        ],
      });
      await chat(tester);
      expect(find.byType(Card), findsNothing);
      expect(find.byIcon(Icons.chevron_right), findsOneWidget);
      await tester.tap(find.text('Shell'));
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.keyboard_arrow_down), findsWidgets);
      expect(find.text('private command output'), findsOneWidget);
      expect(find.byKey(const ValueKey('tool-detail-scroll')), findsOneWidget);
      client.identity = Access.fromJson({'status': 'ended'});
      host.synchronizeAccess();
      await tester.pumpAndSettle();
      expect(find.text('private command output'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'approval displays command and complete context while unknown schema has no actions',
    (tester) async {
      client.state = LiveState.fromJson({
        ...idleLive().json,
        'approvals': [
          {
            'requestId': 'a',
            'turnId': 'turn',
            'method': 'future/action',
            'supported': true,
            'command': 'review command',
            'context': {'network': 'review full network context'},
            'availableDecisions': ['accept'],
          },
        ],
      });
      final c = ConversationController(host, testSession());
      await c.initialize();
      client.ready();
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: InteractionScreen(controller: c),
        ),
      );
      await tester.pumpAndSettle();
      final details = tester
          .widgetList<SelectableText>(find.byType(SelectableText))
          .map((value) => value.data ?? '')
          .join();
      expect(details, contains('review command'));
      expect(details, contains('review full network context'));
      expect(find.byType(OutlinedButton), findsNothing);
      await tester.pumpWidget(const SizedBox());
      c.dispose();
    },
  );
  testWidgets(
    'context details distinguish offline and compacted old reports, reject older reports and redact revoked access',
    (tester) async {
      client.identity = Access.fromJson({
        ...client.identity!.json,
        'device': {
          ...client.identity!.device!.json,
          'accessMode': 'full',
          'advancedControl': true,
        },
      });
      host.synchronizeAccess();
      final report = {
        'available': true,
        'state': 'ready',
        'usedTokens': 50,
        'contextWindow': 100,
        'reportGeneration': 1,
        'reportId': 3,
      };
      client.state = LiveState.fromJson({...idleLive().json, 'usage': report});
      final c = ConversationController(host, testSession());
      await c.initialize();
      client.ready();
      // An idle conversation shows no band; the report opens from the menu.
      final usage = ContextUsageWatch();
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: Scaffold(
            body: ListenableBuilder(
              listenable: c,
              builder: (context, _) {
                usage.observe(c);
                return TextButton(
                  key: const ValueKey('usage-open'),
                  onPressed: () => showContextUsage(context, c, usage),
                  child: Text(usage.summary(context.strings, c) ?? ''),
                );
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Context 50%'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('usage-open')));
      await settle(tester);
      expect(find.text('50 / 100 (50%)'), findsOneWidget);
      client.updates.add(
        ConversationUpdate(
          state: ConversationState(
            sessionId: 'session-test',
            live: client.state,
            ready: true,
          ),
          event: const HostEvent(type: 'session-ready'),
          connected: false,
        ),
      );
      await settle(tester);
      expect(find.text('50 / 100 (50%)'), findsOneWidget);
      expect(
        find.text('Disconnected. These values are from an earlier report'),
        findsNothing,
      );
      expect(find.text('Latest report'), findsNothing);
      client.state = LiveState.fromJson({
        ...idleLive(2).json,
        'usage': report,
        'activity': 'compacting',
      });
      client.ready();
      await settle(tester);
      expect(find.text('Organizing context…'), findsWidgets);
      client.state = LiveState.fromJson({...idleLive(3).json, 'usage': report});
      client.ready();
      await settle(tester);
      expect(find.text('Previous report'), findsNothing);
      expect(find.text('50 / 100 (50%)'), findsOneWidget);
      client.state = LiveState.fromJson({
        ...idleLive(4).json,
        'usage': {...report, 'reportId': 4, 'usedTokens': 20},
      });
      client.ready();
      await settle(tester);
      expect(find.text('20 / 100 (20%)'), findsOneWidget);
      expect(find.text('Latest report'), findsNothing);
      client.state = LiveState.fromJson({...idleLive(5).json, 'usage': report});
      client.ready();
      await settle(tester);
      expect(find.text('20 / 100 (20%)'), findsOneWidget);
      client.identity = Access.fromJson({
        ...client.identity!.json,
        'device': {...client.identity!.device!.json, 'advancedControl': false},
      });
      host.synchronizeAccess();
      await settle(tester);
      expect(find.text('20 / 100 (20%)'), findsNothing);
      await tester.pumpWidget(const SizedBox());
      c.dispose();
    },
  );
  testWidgets(
    'open usage dialog survives parent indicator removal on revocation',
    (tester) async {
      client.identity = Access.fromJson({
        ...client.identity!.json,
        'device': {
          ...client.identity!.device!.json,
          'accessMode': 'full',
          'advancedControl': true,
        },
      });
      host.synchronizeAccess();
      client.state = LiveState.fromJson({
        ...idleLive().json,
        'executionLocation': 'terminal',
        'usage': {
          'available': true,
          'state': 'ready',
          'usedTokens': 20,
          'contextWindow': 100,
        },
      });
      await chat(tester);
      expect(find.byKey(const ValueKey('conversation-status')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('conversation-controls')));
      await tester.pumpAndSettle();
      expect(find.text('20%'), findsNothing);
      await tester.ensureVisible(find.byKey(const ValueKey('menu-controls')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('menu-controls')));
      await tester.pumpAndSettle();
      expect(find.text('20%'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('details-context')));
      await tester.pumpAndSettle();
      expect(find.text('20 / 100 (20%)'), findsOneWidget);
      client.identity = Access.fromJson({'status': 'ended'});
      host.synchronizeAccess();
      await tester.pumpAndSettle();
      expect(find.text('20 / 100 (20%)'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'attachment menu keeps the editor and keyboard through open and dismissal',
    (tester) async {
      client.composerFeatures = true;
      await chat(tester, size: const Size(393, 852));
      final field = find.byType(TextField);
      final button = find.byKey(const ValueKey('composer-attach'));
      final surface = find.byKey(const ValueKey('composer-surface'));

      // Opening from the compact composer must not start editing.
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(tester.testTextInput.isVisible, isFalse);
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(field).minLines, 1);

      await tester.tap(field);
      await tester.pumpAndSettle();
      final editable = find.descendant(
        of: field,
        matching: find.byType(EditableText),
      );
      final editor = tester.state<EditableTextState>(editable);
      final bounds = tester.getRect(surface);
      for (final draft in [
        const TextEditingValue(selection: TextSelection.collapsed(offset: 0)),
        const TextEditingValue(
          text: '你好 draft',
          selection: TextSelection(baseOffset: 0, extentOffset: 2),
          composing: TextRange(start: 0, end: 2),
        ),
      ]) {
        tester.testTextInput.updateEditingValue(draft);
        await tester.pumpAndSettle();
        await tester.tap(button);
        await tester.pumpAndSettle();
        expect(find.text('Take photo'), findsOneWidget);
        expect(editor.widget.focusNode.hasFocus, isTrue);
        expect(tester.testTextInput.isVisible, isTrue);
        expect(tester.getRect(surface), bounds);
        await tester.tapAt(const Offset(10, 10));
        await tester.pumpAndSettle();
        expect(tester.state(editable), same(editor));
        expect(editor.widget.focusNode.hasFocus, isTrue);
        expect(tester.testTextInput.isVisible, isTrue);
        expect(editor.widget.controller.value, draft);
        expect(tester.widget<TextField>(field).minLines, greaterThan(1));
      }
      expect(client.sends, 0);
      expect(tester.takeException(), isNull);
    },
  );
  for (final worker in [false, true]) {
    testWidgets(
      'subtitle uses remaining width before truncation (worker=$worker)',
      (tester) async {
        tester.view.physicalSize = const Size(375, 667);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        const computer = 'Work Mac';
        const name = 'mobile-review-w1';
        const workerPrefix = 'Worker · Delegated by Project Agent';
        final session = SessionSummary.fromJson({
          ...testSession().json,
          if (worker) 'orchestration': {'role': 'worker', 'name': name},
        });
        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            home: Scaffold(
              body: ConversationHeader(
                title: 'Fixture',
                session: session,
                workspace: worker ? 'synthetic-workspace' : 'agentkib',
                computer: computer,
                actions: (_) => [
                  const LiquidGlassAction(
                    id: 'new',
                    label: 'New',
                    icon: Icons.edit,
                  ),
                  const LiquidGlassAction(
                    id: 'menu',
                    label: 'Menu',
                    icon: Icons.more_horiz,
                  ),
                ],
              ),
            ),
          ),
        );
        final subtitle = find.text(
          worker ? '$workerPrefix · synthetic-workspace' : 'agentkib · $computer',
        );
        expect(find.textContaining(name), findsNothing);
        final paragraph = tester.renderObject<RenderParagraph>(
          find.descendant(of: subtitle, matching: find.byType(RichText)),
        );
        if (worker) {
          final prefixBoxes = paragraph.getBoxesForSelection(
            const TextSelection(baseOffset: 0, extentOffset: workerPrefix.length),
          );
          expect(prefixBoxes.single.right, greaterThan(100));
          expect(prefixBoxes.single.right, lessThanOrEqualTo(paragraph.size.width));
        } else {
          expect(paragraph.didExceedMaxLines, isFalse);
        }
      },
    );
  }

  for (final missingWorkspace in [false, true]) {
    testWidgets(
      'new conversation action needs an enabled Agent and a workspace (missingWorkspace=$missingWorkspace)',
      (tester) async {
        client.showWorkspace = !missingWorkspace;
        if (!missingWorkspace) {
          client.identity = Access.fromJson({
            ...client.identity!.json,
            'disabledSessionProviders': {'codex': 'session-unavailable'},
          });
          // A partial catalog can omit the open session. Its controller
          // stays valid, so the current Agent must still gate the action.
          client.extraSessions = [
            SessionSummary.fromJson({
              ...testSession(agent: 'devin').json,
              'id': 'other-session',
            }),
          ];
        }
        await tester.runAsync(host.refresh);
        await chat(tester);
        expect(canCreateConversation(host), isTrue);
        final actions = tester
            .widget<LiquidGlassButtonGroup>(
              find.byKey(const ValueKey('conversation-actions')),
            )
            .actions;
        expect(
          actions
              .firstWhere((action) => action.id == 'conversation-controls')
              .onPressed,
          isNotNull,
        );
        expect(
          actions
              .firstWhere((action) => action.id == 'conversation-create')
              .onPressed,
          isNull,
        );
      },
    );
  }

  testWidgets('Devin dangerous mode marks the composer shield as risky', (
    tester,
  ) async {
    client.identity = Access.fromJson({
      ...client.identity!.json,
      'device': {
        ...client.identity!.device!.json,
        'advancedControl': true,
        'settings': true,
        'accessMode': 'full',
      },
    });
    host.synchronizeAccess();
    final settings = SessionSettings.fromJson({
      'sessionId': 'session-test',
      'revision': 1,
      'available': true,
      'current': {'permissionMode': 'dangerous'},
      'options': {
        'permissionModes': [
          {'id': 'dangerous'},
        ],
      },
    });
    client.state = idleLive().merge({'settings': settings.json});
    client.settingsAvailable = true;
    await chat(tester, session: testSession(agent: 'devin'));
    await tester.enterText(find.byType(TextField), 'Draft');
    await tester.pumpAndSettle();
    final shield = find.descendant(
      of: find.byKey(const ValueKey('composer-permission')),
      matching: find.byIcon(Icons.shield_outlined),
    );
    expect(shield, findsOneWidget);
    expect(
      tester.widget<Icon>(shield).color,
      AppColors.of(tester.element(shield)).waiting.main,
    );
  });

  for (final showLead in [false, true]) {
    testWidgets(
      'Worker menu identifies the delegation and opens a visible lead (visible=$showLead)',
      (tester) async {
        final worker = SessionSummary.fromJson({
          ...testSession().json,
          'orchestration': {
            'role': 'worker',
            'name': 'synthetic-worker',
            'leadId': 'lead-fixture',
          },
        });
        client.extraSessions = [
          worker,
          if (showLead)
            SessionSummary.fromJson({
              ...testSession().json,
              'id': 'lead-fixture',
              'title': 'Synthetic lead',
            }),
        ];
        await tester.runAsync(host.refresh);
        providerOwnsHost = true;
        final router = GoRouter(
          routes: [
            GoRoute(
              path: '/',
              builder: (_, _) => ConversationScreen(session: worker),
            ),
            GoRoute(
              path: '/conversation/:id',
              builder: (_, state) =>
                  Scaffold(body: Text((state.extra! as SessionSummary).title)),
            ),
          ],
        );
        addTearDown(router.dispose);
        await tester.pumpWidget(
          ProviderScope(
            overrides: [hostProvider.overrideWith((ref) => host)],
            child: MaterialApp.router(
              routerConfig: router,
              localizationsDelegates: AppLocalizations.localizationsDelegates,
            ),
          ),
        );
        await tester.pumpAndSettle();
        client.ready();
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('conversation-controls')));
        await tester.pumpAndSettle();
        final openLead = find.byKey(const ValueKey('menu-open-lead'));
        expect(openLead, showLead ? findsOneWidget : findsNothing);
        if (showLead) {
          expect(
            find.textContaining('Worker · Delegated by Synthetic lead'),
            findsWidgets,
          );
          expect(find.textContaining('synthetic-worker'), findsNothing);
          await tester.tap(openLead);
          await tester.pumpAndSettle();
          expect(find.text('Synthetic lead'), findsOneWidget);
        }
      },
    );
  }

  testWidgets(
    'adjacent actions share one glass capsule and retain real navigation and attachment actions',
    (tester) async {
      client.composerFeatures = true;
      client.menuFeatures = true;
      client.identity = Access.fromJson({
        ...client.identity!.json,
        'device': {...client.identity!.device!.json, 'advancedControl': true},
      });
      host.synchronizeAccess();
      await chat(tester);
      final header = find.byKey(const ValueKey('conversation-actions'));
      expect(
        tester
            .widget<LiquidGlassButtonGroup>(header)
            .actions
            .map((action) => action.id),
        ['conversation-create', 'conversation-controls'],
      );
      expect(find.byKey(const ValueKey('conversation-files')), findsNothing);
      expect(find.text('Synthetic conversation'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('conversation-create')));
      await tester.pumpAndSettle();
      final newSession = tester.widget<NewConversationScreen>(
        find.byType(NewConversationScreen),
      );
      expect(newSession.initialAgent, 'codex');
      expect(newSession.initialWorkspace, 'workspace-test');
      tester.state<NavigatorState>(find.byType(Navigator).first).pop();
      await tester.pumpAndSettle();
      expect(
        find.descendant(of: header, matching: find.byType(LiquidGlassSurface)),
        findsOneWidget,
      );
      expect(
        find.descendant(of: header, matching: find.byType(LiquidGlassButton)),
        findsNothing,
      );
      expect(find.bySemanticsLabel('Attach files'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('composer-attach')));
      await tester.pumpAndSettle();
      for (final label in [
        'File',
        'Photo',
        'Take photo',
        'Workspace resources',
        'Reference history',
      ]) {
        expect(find.text(label), findsOneWidget, reason: label);
      }
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();
      expect(find.text('Take photo'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('composer-attach')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Workspace resources'));
      await tester.pumpAndSettle();
      expect(find.byType(ResourcePicker), findsOneWidget);
      expect(client.resourceReads, 1);
      final picker = tester.widget<ResourcePicker>(find.byType(ResourcePicker));
      await tester.tap(find.byKey(const ValueKey('resource-resource-one')));
      await tester.pumpAndSettle();
      // Choices reach the composer only through "Add".
      expect(picker.controller.resourceIds, isEmpty);
      await tester.tap(find.byKey(const ValueKey('resources-add')));
      await tester.pumpAndSettle();
      expect(find.byType(ResourcePicker), findsNothing);
      expect(picker.controller.resourceIds, ['resource-one']);
      // The menu has a current count after initial load and the stream baseline.
      expect(client.queueReads, 2);
      await tester.tap(find.byKey(const ValueKey('conversation-controls')));
      await tester.pumpAndSettle();
      for (final label in [
        'Conversation settings',
        'Rename',
        'Archive',
        'Fork conversation',
        'Details',
      ]) {
        expect(find.text(label), findsWidgets, reason: label);
      }
      expect(find.byKey(const ValueKey('menu-queue')), findsNothing);
      await tester.ensureVisible(find.byKey(const ValueKey('menu-controls')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('menu-controls')));
      await tester.pumpAndSettle();
      expect(find.byType(AdvancedScreen), findsOneWidget);
      expect(client.queueReads, 3);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets('More pins via the host and copies the AgentKib session ID', (
    tester,
  ) async {
    client.menuPinning = true;
    client.identity = Access.fromJson({
      ...client.identity!.json,
      'device': {...client.identity!.device!.json, 'organize': true},
    });
    host.synchronizeAccess();
    await tester.runAsync(host.refresh);
    await chat(tester);

    final clipboard = <String>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        clipboard.add((call.arguments as Map)['text'] as String);
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(SystemChannels.platform, null));

    Future<void> showMore() async {
      await tester.tap(find.byKey(const ValueKey('conversation-controls')));
      await tester.pumpAndSettle();
    }

    await showMore();
    await tester.tap(find.byKey(const ValueKey('menu-pin')));
    await tester.pumpAndSettle();
    expect(client.pinWrites, [('session-test', true)]);

    await showMore();
    await tester.tap(find.byKey(const ValueKey('menu-copy-session-id')));
    await tester.pumpAndSettle();
    expect(clipboard, ['session-test']);
    expect(client.pinWrites, hasLength(1));
  });

  testWidgets(
    'shared header actions remain disabled after authorization ends',
    (tester) async {
      await chat(tester);
      client.identity = Access.fromJson({'status': 'ended'});
      host.synchronizeAccess();
      await tester.pumpAndSettle();
      final actions = tester
          .widget<LiquidGlassButtonGroup>(
            find.byKey(const ValueKey('conversation-actions')),
          )
          .actions;
      expect(actions.every((action) => action.onPressed == null), true);
      expect(find.byKey(const ValueKey('composer-actions')), findsNothing);
      expect(find.byKey(const ValueKey('composer-send')), findsNothing);
    },
  );
  void transcript(List<Map<String, Object?>> events) {
    client.page = ConversationEventPage.fromJson({
      'events': events,
      'next_cursor': null,
    });
  }

  testWidgets('a failed tool row starts expanded with its exit code', (
    tester,
  ) async {
    transcript([
      {
        'id': 't1',
        'kind': 'tool-summary',
        'tool_name': 'bash',
        'tool_status': 'failed',
        'duration_ms': 1500,
        'tool': {
          'kind': 'execute',
          'content': [
            {
              'type': 'terminal',
              'command': 'npm test',
              'output': 'boom\nfailed',
              'exit_code': 1,
              'truncated': true,
            },
          ],
        },
      },
    ]);
    await chat(tester, size: const Size(800, 1600));
    final row = find.byType(ToolDetailRow);
    expect(row, findsOneWidget);
    expect(
      find.descendant(of: row, matching: find.byIcon(Icons.terminal)),
      findsOneWidget,
    );
    expect(
      find.descendant(of: row, matching: find.text('npm test')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: row, matching: find.text('Failed')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: row, matching: find.text('Exit code 1')),
      findsOneWidget,
    );
    expect(find.descendant(of: row, matching: find.text('2s')), findsOneWidget);
    // 失败的行会自动展开，输出一目了然。
    expect(
      find.descendant(of: row, matching: find.byType(ToolDetailBody)),
      findsOneWidget,
    );
    expect(find.text('Preview truncated'), findsOneWidget);
  });

  testWidgets('a diff row shows counts and expands a coloured preview', (
    tester,
  ) async {
    transcript([
      {
        'id': 'd1',
        'kind': 'tool-summary',
        'tool_name': 'apply_patch',
        'tool_status': 'completed',
        'tool': {
          'kind': 'edit',
          'content': [
            {
              'type': 'diff',
              'path': 'lib/a.dart',
              'change': 'update',
              'added': 2,
              'removed': 1,
              'preview': '@@ -1 +1 @@\n-old\n+new',
            },
          ],
        },
      },
    ]);
    await chat(tester, size: const Size(800, 1600));
    final row = find.byType(ToolDetailRow);
    expect(
      find.descendant(of: row, matching: find.text('Edit')),
      findsOneWidget,
    );
    expect(find.descendant(of: row, matching: find.text('+2')), findsOneWidget);
    expect(find.descendant(of: row, matching: find.text('-1')), findsOneWidget);
    // 未失败，因此在点击前保持折叠。
    expect(find.byType(DiffPreview), findsNothing);
    await tester.tap(find.text('apply_patch'));
    await tester.pumpAndSettle();
    expect(find.byType(DiffPreview), findsOneWidget);
    expect(find.text('+new'), findsOneWidget);
    expect(find.text('-old'), findsOneWidget);
  });

  testWidgets('a read row has no empty disclosure', (tester) async {
    transcript([
      {
        'id': 'r1',
        'kind': 'tool-summary',
        'tool_name': 'read_file',
        'tool_status': 'completed',
        'tool': {
          'kind': 'read',
          'locations': [
            {'path': 'lib/a.dart', 'line': 3},
          ],
          'content': <Object?>[],
        },
      },
    ]);
    await chat(tester, size: const Size(800, 1600));
    final row = find.byType(ToolDetailRow);
    expect(
      find.descendant(of: row, matching: find.text('Read')),
      findsOneWidget,
    );
    expect(find.byIcon(Icons.chevron_right), findsNothing);
    expect(
      find.descendant(of: row, matching: find.byIcon(Icons.keyboard_arrow_down)),
      findsNothing,
    );
  });

  testWidgets('mcp and agent tools name their server and action', (
    tester,
  ) async {
    transcript([
      {
        'id': 'm1',
        'kind': 'tool-summary',
        'tool_name': 'fs',
        'tool_status': 'completed',
        'turn_id': 't1',
        'tool': {
          'kind': 'other',
          'title': 'fs · read',
          'mcp': {'server': 'fs', 'tool': 'read'},
          'content': <Object?>[],
        },
      },
      {
        'id': 'a1',
        'kind': 'tool-summary',
        'tool_name': 'task',
        'tool_status': 'completed',
        'turn_id': 't2',
        'tool': {
          'kind': 'other',
          'agent': {'action': 'spawn', 'name': 'builder'},
          'content': <Object?>[],
        },
      },
    ]);
    await chat(tester, size: const Size(800, 1600));
    expect(find.text('MCP'), findsOneWidget);
    expect(find.text('read'), findsOneWidget);
    expect(find.byTooltip('fs'), findsOneWidget);
    expect(find.text('Agent'), findsOneWidget);
    expect(find.text('start · builder'), findsOneWidget);
  });

  testWidgets(
    'Bash and native MCP tool rows expand inline within 200pt scroll cap',
    (tester) async {
      transcript([
        {
          'id': 'b1',
          'kind': 'tool-summary',
          'tool_name': 'Bash',
          'tool_status': 'completed',
          'turn_id': 't1',
          'tool': {
            'kind': 'execute',
            'title': 'git status --short',
            'content': [
              {
                'type': 'terminal',
                'command': 'git status --short',
                'output': List.generate(25, (i) => 'M lib/file_$i.dart').join('\n'),
                'exit_code': 0,
              },
            ],
          },
        },
        {
          'id': 'm-raw',
          'kind': 'tool-summary',
          'tool_name': 'mcp__linear__get_issue',
          'tool_status': 'completed',
          'turn_id': 't2',
          'content': 'Issue NEON-4 details',
        },
      ]);
      await chat(tester, size: const Size(800, 1600));
      expect(find.text('git status --short'), findsOneWidget);
      expect(find.text('Bash'), findsNothing);
      expect(find.text('MCP'), findsOneWidget);
      expect(find.text('get_issue'), findsOneWidget);
      expect(find.byTooltip('linear'), findsOneWidget);
      expect(find.byIcon(Icons.chevron_right), findsNWidgets(2));

      await tester.tap(find.text('git status --short'));
      await tester.pumpAndSettle();
      expect(find.textContaining(r'$ git status --short'), findsOneWidget);
      final box = tester.getSize(
        find.byKey(const ValueKey('tool-detail-scroll')),
      );
      expect(box.height, lessThanOrEqualTo(ToolDetailBody.inlineMaxHeight));
      expect(find.byKey(const ValueKey('tool-open-details:b1')), findsNothing);

      await tester.tap(find.text('get_issue'));
      await tester.pumpAndSettle();
      expect(find.text('Issue NEON-4 details'), findsOneWidget);
    },
  );

  testWidgets(
    'AskUserQuestion history renders standalone between segmented assistant replies and inserted user messages',
    (tester) async {
      transcript([
        {'id': 'u1', 'kind': 'user-message', 'turn_id': 't1', 'content': 'Start'},
        {'id': 'a1', 'kind': 'agent-message', 'turn_id': 't1', 'content': 'Before question'},
        {
          'id': 'ask-1',
          'kind': 'tool-summary',
          'turn_id': 't1',
          'tool_name': 'AskUserQuestion',
          'tool_status': 'completed',
          'content': 'AskUserQuestion',
          'questionnaire': {
            'status': 'answered',
            'questions': [
              {
                'id': 'q1',
                'header': 'Scope',
                'question': 'Which fix first?',
                'multiSelect': false,
                'options': [
                  {'label': 'Tool rows', 'description': 'Expand inline'},
                  {'label': 'Status dot'},
                ],
                'answer': {'selected': ['Tool rows']},
              },
              {
                'id': 'q2',
                'question': 'Extra checks?',
                'multiSelect': true,
                'options': [
                  {'label': 'Tests'},
                  {'label': 'Screenshots'},
                ],
                'answer': {
                  'selected': ['Tests', 'Screenshots'],
                  'custom': 'Compare before and after',
                },
              },
            ],
          },
        },
        {'id': 'a2', 'kind': 'agent-message', 'turn_id': 't1', 'content': 'After question'},
        {'id': 'u-queued', 'kind': 'user-message', 'turn_id': null, 'content': 'Inserted mid-turn note'},
        {'id': 'a3', 'kind': 'agent-message', 'turn_id': 't1', 'content': 'Acknowledged'},
      ]);
      await chat(tester, size: const Size(800, 1600));
      expect(find.byType(ToolActivityGroup), findsNothing);
      final card = find.byKey(const ValueKey('history-question:ask-1'));
      expect(card, findsOneWidget);
      expect(find.text('Question answered'), findsOneWidget);
      expect(find.textContaining('Tool rows'), findsOneWidget);
      expect(find.textContaining('Compare before and after'), findsOneWidget);
      expect(find.text('Before question'), findsOneWidget);
      expect(find.text('After question'), findsOneWidget);
      expect(find.text('Inserted mid-turn note'), findsOneWidget);
      expect(
        tester.getTopLeft(find.text('Before question')).dy,
        lessThan(tester.getTopLeft(card).dy),
      );
      expect(
        tester.getTopLeft(card).dy,
        lessThan(tester.getTopLeft(find.text('After question')).dy),
      );
      expect(
        tester.getTopLeft(find.text('After question')).dy,
        lessThan(tester.getTopLeft(find.text('Inserted mid-turn note')).dy),
      );
      await tester.tap(
        find.descendant(
          of: card,
          matching: find.byKey(const ValueKey('history-question-toggle')),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Tool rows'), findsOneWidget);
      expect(find.text('Compare before and after'), findsOneWidget);
      expect(
        find.descendant(of: card, matching: find.byIcon(Icons.check)),
        findsNWidgets(4),
      );
    },
  );

  testWidgets(
    'observed terminal question renders disabled paginated QuestionCard with dimmed options and deduplicates with history',
    (tester) async {
      transcript([
        {
          'id': 'ask-term',
          'kind': 'tool-summary',
          'turn_id': 'turn-term',
          'tool_name': 'AskUserQuestion',
          'tool_status': 'running',
          'questionnaire': {
            'status': 'pending',
            'questions': [
              {
                'id': 'q1',
                'question': 'Merge main first?',
                'multiSelect': false,
                'options': [
                  {'label': 'Yes'},
                  {'label': 'No'},
                ],
              },
            ],
          },
        },
      ]);
      client.state = LiveState.fromJson({
        ...idleLive(2).json,
        'status': 'waiting-input',
        'turnId': 'turn-term',
        'executionMode': 'claude-follower',
        'executionLocation': 'terminal',
        'questions': [
          {
            'requestId': 'ask-term',
            'turnId': 'turn-term',
            'method': 'claude/AskUserQuestion',
            'supported': false,
            'questions': [
              {
                'id': 'q1',
                'question': 'Merge main first?',
                'multiSelect': false,
                'allowCustom': true,
                'options': [
                  {'label': 'Yes'},
                  {'label': 'No'},
                ],
              },
            ],
          },
        ],
      });
      await chat(
        tester,
        size: const Size(800, 1600),
        session: testSession(agent: 'claude-code'),
      );
      // Pending history item is hidden while live dock holds it.
      expect(find.byKey(const ValueKey('history-question:ask-term')), findsNothing);
      expect(find.byType(QuestionCard), findsOneWidget);
      expect(find.text('In terminal'), findsOneWidget);
      expect(find.text('Merge main first?'), findsOneWidget);
      expect(find.text('Yes'), findsOneWidget);
      expect(find.byKey(const ValueKey('question-custom-row')), findsOneWidget);
      // Submit is visible but disabled, and Details is hidden on terminal cards.
      expect(
        tester.widget<FilledButton>(find.byKey(const ValueKey('question-submit'))).onPressed,
        isNull,
      );
      expect(find.text('Details'), findsNothing);
      // Once history records the answer, the read-only observed dock card disappears
      // and the answered HistoryQuestionCard renders in the transcript.
      transcript([
        {
          'id': 'ask-term',
          'kind': 'tool-summary',
          'turn_id': 'turn-term',
          'tool_name': 'AskUserQuestion',
          'tool_status': 'completed',
          'questionnaire': {
            'status': 'answered',
            'questions': [
              {
                'id': 'q1',
                'question': 'Merge main first?',
                'multiSelect': false,
                'options': [
                  {'label': 'Yes'},
                  {'label': 'No'},
                ],
                'answer': {'selected': ['Yes']},
              },
            ],
          },
        },
      ]);
      final answeredSnapshot = SessionStreamEvent.fromJson({
        'protocolVersion': 2,
        'subscriptionId': 'sub-1',
        'sessionId': 'session-test',
        'runtimeBootId': 'boot-1',
        'epoch': 1,
        'seq': 2,
        'cursor': 'cursor-2',
        'type': 'snapshot',
        'payload': {
          'live': client.state.merge({'revision': 3}).json,
          'items': client.page.events.map((e) => e.json).toList(),
        },
      });
      client.updates.add(
        ConversationUpdate(
          state: ConversationState(
            sessionId: 'session-test',
            live: client.state.merge({'revision': 3}),
            items: client.page.events,
            cursor: 'cursor-2',
            seq: 2,
            ready: true,
          ),
          event: HostEvent(
            type: 'session-event',
            data: answeredSnapshot.json,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('observed-question:ask-term:turn-term')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('history-question:ask-term')),
        findsOneWidget,
      );
      expect(find.text('Question answered'), findsOneWidget);
      expect(find.byIcon(Icons.check), findsOneWidget);
    },
  );

  testWidgets('a wrapped tool call is hidden and its child stays', (
    tester,
  ) async {
    transcript([
      {
        'id': 'w',
        'kind': 'tool-summary',
        'tool_name': 'task',
        'tool_status': 'completed',
        'tool': {'kind': 'other', 'children': 2, 'content': <Object?>[]},
      },
      {
        'id': 'c1',
        'kind': 'tool-summary',
        'tool_name': 'bash',
        'tool_status': 'completed',
        'tool': {
          'kind': 'execute',
          'content': [
            {'type': 'terminal', 'command': 'ls', 'output': 'a'},
          ],
        },
      },
    ]);
    await chat(tester, size: const Size(800, 1600));
    expect(find.text('task'), findsNothing);
    expect(find.byType(ToolDetailRow), findsOneWidget);
    expect(find.text('ls'), findsOneWidget);
  });

  testWidgets('a turn file summary merges by path and opens its diff', (
    tester,
  ) async {
    transcript([
      {'id': 'u', 'kind': 'user-message', 'content': 'go', 'turn_id': 't'},
      {
        'id': 'e1',
        'kind': 'tool-summary',
        'tool_name': 'apply_patch',
        'tool_status': 'completed',
        'turn_id': 't',
        'tool': {
          'kind': 'edit',
          'content': [
            {
              'type': 'diff',
              'path': 'lib/a.dart',
              'change': 'update',
              'added': 2,
              'removed': 1,
              'preview': '+x',
            },
          ],
        },
      },
      {
        'id': 'e2',
        'kind': 'tool-summary',
        'tool_name': 'apply_patch',
        'tool_status': 'completed',
        'turn_id': 't',
        'tool': {
          'kind': 'edit',
          'content': [
            {
              'type': 'diff',
              'path': 'lib/a.dart',
              'change': 'update',
              'added': 3,
              'removed': 0,
              'preview': '+y',
            },
            {
              'type': 'diff',
              'path': 'lib/b.dart',
              'change': 'add',
              'added': 1,
              'removed': 0,
            },
          ],
        },
      },
      {'id': 'm', 'kind': 'agent-message', 'content': 'done', 'turn_id': 't'},
    ]);
    await chat(tester, size: const Size(800, 1600));
    final section = find.byType(TurnFileChanges);
    expect(section, findsOneWidget);
    expect(
      find.descendant(of: section, matching: find.text('Changed 2 files')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: section, matching: find.text('lib/a.dart')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: section, matching: find.text('lib/b.dart')),
      findsOneWidget,
    );
    await tester.tap(find.text('lib/a.dart'));
    await tester.pumpAndSettle();
    expect(find.text('+x'), findsOneWidget);
    expect(find.text('+y'), findsOneWidget);
  });

  testWidgets('a replyless turn shows completion and duration', (tester) async {
    transcript([
      {'id': 'u', 'kind': 'user-message', 'content': 'go', 'turn_id': 't'},
      {
        'id': 'x1',
        'kind': 'tool-summary',
        'tool_name': 'bash',
        'tool_status': 'completed',
        'turn_id': 't',
        'tool': {'kind': 'execute', 'content': <Object?>[]},
      },
      {
        'id': 'x2',
        'kind': 'tool-summary',
        'tool_name': 'bash',
        'tool_status': 'completed',
        'turn_id': 't',
        'tool': {'kind': 'execute', 'content': <Object?>[]},
      },
      {
        'id': 'end',
        'kind': 'agent-message',
        'turn_id': 't',
        'turn_meta': {'outcome': 'completed', 'duration_ms': 5000},
      },
    ]);
    await chat(tester, size: const Size(800, 1600));
    expect(find.byType(ToolActivityGroup), findsOneWidget);
    expect(find.text('Completed · 5s'), findsOneWidget);
    expect(find.textContaining('commands'), findsNothing);
  });

  SessionSummary titled(String title) =>
      SessionSummary.fromJson({...testSession().json, 'title': title});
  testWidgets('a title longer than one line ellipsizes on a single line', (
    tester,
  ) async {
    const title = 'Fix login bug now';
    await chat(tester, size: const Size(393, 852), session: titled(title));
    final text = find.text(title);
    expect(tester.widget<Text>(text).maxLines, 1);
    expect(tester.widget<Text>(text).overflow, TextOverflow.ellipsis);
    expect(tester.renderObject<RenderParagraph>(text).didExceedMaxLines, true);
    expect(tester.getSize(text).height, lessThan(32));
    expect(tester.takeException(), isNull);
  });
  testWidgets('a very long title stops at two lines', (tester) async {
    final title = List.filled(12, 'Synthetic').join(' ');
    await chat(tester, size: const Size(393, 852), session: titled(title));
    final text = find.text(title);
    expect(tester.renderObject<RenderParagraph>(text).didExceedMaxLines, true);
    expect(tester.getSize(text).height, lessThan(60));
  });
  testWidgets(
    'the header fits a narrow screen with large text and keeps its actions',
    (tester) async {
      await chat(
        tester,
        size: const Size(320, 568),
        textScale: 1.8,
        session: titled('Synthetic conversation'),
      );
      // A fixed-height header used to overflow by 19 pixels here.
      expect(tester.takeException(), isNull);
      for (final id in ['conversation-create', 'conversation-controls']) {
        expect(find.byKey(ValueKey(id)).hitTestable(), findsOneWidget);
      }
      expect(find.byTooltip('Send').hitTestable(), findsOneWidget);
    },
  );
}

class ScreenClient extends FakeHostClient {
  ScreenClient(super.connection);
  final sentDrafts = <String>[];
  List<UploadedAttachment>? availableAttachments;
  final deletedAttachments = <String>[];

  @override
  Future<List<UploadedAttachment>> attachments(String sessionId) async =>
      availableAttachments ?? await super.attachments(sessionId);

  @override
  Future<void> deleteAttachment(
    String sessionId,
    String attachmentId, {
    required String version,
  }) async {
    deletedAttachments.add(attachmentId);
  }

  Completer<Access>? foregroundAccess;
  final routes = StreamController<ConnectionRouteState>.broadcast();
  final failures = StreamController<ConnectionRouteFailure>.broadcast();
  ConnectionRouteState? _testRoute;
  @override
  ConnectionRouteState get routeState => _testRoute ?? super.routeState;
  @override
  Stream<ConnectionRouteState> get routeChanges => routes.stream;
  @override
  Stream<ConnectionRouteFailure> get routeFailures => failures.stream;

  void changeRoute(ConnectionRouteState next) {
    _testRoute = next;
    routes.add(next);
  }

  @override
  void close() {
    if (closed) return;
    unawaited(routes.close());
    unawaited(failures.close());
    super.close();
  }

  @override
  Future<Access> accessWhenAvailable() =>
      foregroundAccess?.future ?? super.accessWhenAvailable();

  @override
  Future<ControlResult> send(
    ControlContext context, {
    String text = '',
    List<String> attachmentIds = const [],
    List<String> resourceIds = const [],
    List<HistoryReference> historyReferences = const [],
  }) {
    sentDrafts.add(text);
    return super.send(
      context,
      text: text,
      attachmentIds: attachmentIds,
      resourceIds: resourceIds,
      historyReferences: historyReferences,
    );
  }

  bool menuPinning = false, showWorkspace = true;
  List<SessionSummary> extraSessions = [];
  bool settingsAvailable = false;
  bool _pinned = false;
  final pinWrites = <(String, bool)>[];

  @override
  Future<ConversationCatalog> catalog() async {
    final data = await super.catalog();
    return ConversationCatalog.fromJson({
      ...data.json,
      if (!showWorkspace) 'workspaces': [],
      'sessions': [
        for (final session
            in extraSessions.isEmpty ? data.sessions : extraSessions)
          {
            ...session.json,
            if (menuPinning) 'pinningAvailable': true,
            if (menuPinning) 'pinned': _pinned,
          },
      ],
    });
  }

  @override
  Future<bool> setSessionPinned(String sessionId, bool pinned) async {
    pinWrites.add((sessionId, pinned));
    return _pinned = pinned;
  }

  bool composerFeatures = false, menuFeatures = false;
  int resourceReads = 0, queueReads = 0;
  @override
  Future<SessionCapabilities> sessionCapabilities(
    String sessionId, {
    String agent = 'codex',
  }) async => SessionCapabilities.fromJson({
    'sessionId': sessionId,
    'features': {
      if (settingsAvailable) ...{
        'settings': {'available': true},
        'settings-state': {'available': true},
      },
      if (composerFeatures) 'attachments': {'available': true},
      if (composerFeatures) 'resources': {'available': true},
      if (menuFeatures)
        for (final name in ['rename', 'archive', 'fork'])
          name: {'available': true},
    },
  });
  @override
  Future<SessionResources> sessionResources(
    String sessionId, {
    String agent = 'codex',
    String? directoryId,
  }) async {
    resourceReads++;
    return SessionResources.fromJson({
      'sessionId': sessionId,
      'resources': [
        {'id': 'resource-one', 'name': 'One file', 'available': true},
      ],
    });
  }

  @override
  Future<SessionQueue> sessionQueue(
    String sessionId, {
    String agent = 'codex',
  }) async {
    queueReads++;
    return SessionQueue.fromJson({'sessionId': sessionId, 'data': []});
  }

  bool rejectRelaySnapshot = false;
  final relaySnapshotDrafts = <String>[];

  @override
  bool get canSendWithHttpSnapshot => rejectRelaySnapshot;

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
    relaySnapshotDrafts.add(text);
    throw const ApiException(
      'send_unavailable',
      controlOutcome: 'not-dispatched',
    );
  }

  void disconnect() => updates.add(
    ConversationUpdate(
      state: ConversationState(sessionId: 'session-test', live: state),
      event: const HostEvent(type: 'disconnected'),
      connected: false,
    ),
  );

  String? receiptStatus;
  @override
  Future<ControlReceipt> receipt(String requestId) async =>
      ControlReceipt.fromJson({
        'found': receiptStatus != null,
        'requestId': requestId,
        'sessionId': 'session-test',
        'operation': 'send',
        'status': ?receiptStatus,
      });
}
