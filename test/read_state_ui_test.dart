import 'dart:async';
import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/conversations/conversation_screen.dart';
import 'package:agentkib_remote/conversations/conversation_state_store.dart';
import 'package:agentkib_remote/conversations/read_state_repository.dart';
import 'package:agentkib_remote/core/preferences.dart';
import 'package:agentkib_remote/core/providers.dart';
import 'package:agentkib_remote/core/strings.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:agentkib_remote/inbox/inbox_review.dart';
import 'package:agentkib_remote/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'support/fakes.dart';
import 'support/read_state_fakes.dart';

void main() {
  late HostRepository host;
  late ReadingClient client;
  late ProviderContainer container;
  var disposed = false;
  final navigator = GlobalKey<NavigatorState>();
  setUp(() async {
    disposed = false;
    final secrets = MemorySecrets();
    host = HostRepository(
      secrets,
      clientFactory: (connection, _, _) => client = ReadingClient(connection),
    );
    await host.connect('https://synthetic.example.test');
    container = ProviderContainer(
      overrides: [
        secretStoreProvider.overrideWithValue(secrets),
        hostProvider.overrideWith((_) => host),
        preferencesProvider.overrideWith(
          (_) => Preferences()
            ..locale = const Locale('en'),
        ),
      ],
    );
  });
  tearDown(() {
    if (!disposed) container.dispose();
  });

  Future<void> chat(
    WidgetTester tester, {
    ConversationReadState? target,
    bool ready = true,
  }) async {
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          navigatorKey: navigator,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: ConversationScreen(
            session: client.session,
            reviewState: target,
          ),
        ),
      ),
    );
    await tester.pump();
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 1)),
      );
      await tester.pump();
    }
    await tester.pump(const Duration(milliseconds: 400));
    if (ready) {
      client.ready();
      await tester.pumpAndSettle();
    }
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      if (!disposed) {
        container.dispose();
        disposed = true;
      }
    });
  }

  testWidgets(
    'fresh visible latest result acknowledges once and removes shared pending review',
    (tester) async {
      await chat(tester);
      expect(find.text('Synthetic result'), findsOneWidget);
      expect(client.readingPosts, 1);
      expect(container.read(readStateProvider).unreadSessions, isEmpty);
      await tester.pump(const Duration(seconds: 10));
      await tester.pumpAndSettle();
      expect(client.readingPosts, 1);
      expect(client.sends, 0);
    },
  );
  testWidgets(
    'early stream body and readiness cannot acknowledge before initial history finishes',
    (tester) async {
      final delayed = Completer<ConversationEventPage>();
      var reads = 0;
      client.onEvents = (_) =>
          ++reads == 1 ? delayed.future : Future.value(client.page);
      await chat(tester, ready: false);
      final event = SessionStreamEvent.fromJson({
        'protocolVersion': 2,
        'subscriptionId': 'stream',
        'sessionId': 'session-test',
        'runtimeBootId': 'boot-test',
        'epoch': 'epoch',
        'seq': 0,
        'cursor': 'cursor',
        'type': 'snapshot',
        'payload': {
          'live': client.state.json,
          'items': client.page.events.map((v) => v.json).toList(),
        },
      });
      client.updates.add(
        ConversationUpdate(
          state: reduceSessionEvent(
            ConversationState(sessionId: 'session-test'),
            event,
          ),
          event: HostEvent(type: 'session-event', data: event.json),
        ),
      );
      client.ready();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('Synthetic result'), findsOneWidget);
      expect(client.readingPosts, 0);
      final controller = container
          .read(conversationStateProvider)
          .acquire(client.session);
      expect(controller.connected, true);
      expect(controller.loading, true);
      expect(controller.canControl, false);
      delayed.complete(client.page);
      await tester.pumpAndSettle();
      expect(client.readingPosts, 1);
      expect(reads, 2);
    },
  );
  testWidgets(
    'an empty manual-unread thread can acknowledge a fresh visible empty view',
    (tester) async {
      client.reading = readingState(empty: true);
      client.page = ConversationEventPage.fromJson({
        'events': [],
        'next_cursor': null,
      });
      await tester.runAsync(host.refresh);
      await chat(tester, target: client.reading);
      expect(client.readingPosts, 1);
    },
  );
  testWidgets(
    'manual unread without a terminal result uses a visible unread-conversation marker',
    (tester) async {
      client.reading = readingState(empty: true);
      client.page = ConversationEventPage.fromJson({
        'events': [
          {
            'id': 'draft-prompt',
            'kind': 'user-message',
            'content': 'Synthetic nonterminal prompt',
          },
        ],
        'next_cursor': null,
      });
      await tester.runAsync(host.refresh);
      client.onAcknowledge = (_, _) async =>
          client.reading = readingState(status: 'read', empty: true);
      await chat(tester, target: client.reading);
      expect(client.readingPosts, 1);
      expect(client.eventReads, greaterThanOrEqualTo(2));
    },
  );
  testWidgets(
    'a dialog covering the conversation prevents ACK until uncovered',
    (tester) async {
      await chat(tester, ready: false);
      unawaited(
        showDialog<void>(
          context: navigator.currentContext!,
          builder: (_) => const AlertDialog(content: Text('Covering dialog')),
        ),
      );
      await tester.pumpAndSettle();
      client.ready();
      await tester.pumpAndSettle();
      expect(client.readingPosts, 0);
      navigator.currentState!.pop();
      await tester.pumpAndSettle();
      expect(client.readingPosts, 1);
    },
  );
  testWidgets('background and failed history cannot mark a result read', (
    tester,
  ) async {
    await chat(tester, ready: false);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    client.ready();
    await tester.pump();
    expect(client.readingPosts, 0);
    client.onEvents = (_) async =>
        throw const ApiException('connection_failed');
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    client.ready();
    await tester.pumpAndSettle();
    expect(client.readingPosts, 0);
  });
  testWidgets(
    'ordinary old reading position stays unread; explicit review entry locates the result',
    (tester) async {
      client.page = ConversationEventPage.fromJson({
        'events': [
          for (var index = 0; index < 45; index++)
            {
              'id': 'old-$index',
              'kind': 'agent-message',
              'content':
                  'Older synthetic message $index\nSecond line\nThird line',
              'turn_id': 'older',
            },
          {
            'id': 'reply',
            'kind': 'agent-message',
            'content': 'Synthetic result',
            'turn_id': 'turn',
          },
        ],
        'next_cursor': null,
      });
      final controller = container
          .read(conversationStateProvider)
          .acquire(client.session);
      await controller.initialize();
      controller.readingPosition
        ..followLatest = false
        ..itemId = 'old-0'
        ..scrollOffset = 0;
      await chat(tester);
      expect(client.readingPosts, 0);
      expect(controller.readingPosition.followLatest, isFalse);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      await chat(tester, target: client.reading);
      expect(client.readingPosts, 1);
    },
  );
  testWidgets(
    'a new result that was not loaded cannot be cleared by the visible old result',
    (tester) async {
      client.reading = readingState(result: 'r2', version: 'v2');
      client.reading = ConversationReadState.fromJson({
        ...client.reading.json,
        'latestResult': {
          ...client.reading.latestResult!.json,
          'itemId': 'new-reply',
          'turnId': 'new-turn',
        },
      });
      await tester.runAsync(host.refresh);
      await chat(tester);
      expect(client.readingPosts, 0);
      expect(container.read(readStateProvider).unreadSessions, hasLength(1));
    },
  );
  testWidgets(
    'cached matching result IDs cannot ACK before state-history-state proof',
    (tester) async {
      final gate = Completer<ConversationEventPage>();
      var reads = 0;
      final cached = client.page;
      client.onEvents = (_) async => ++reads == 1 ? cached : gate.future;
      await chat(tester);
      expect(client.readingPosts, 0);
      gate.complete(
        ConversationEventPage.fromJson({
          'events': [
            {
              'id': 'reply',
              'kind': 'agent-message',
              'content': 'Fresh verified result',
              'turn_id': 'turn',
            },
          ],
          'next_cursor': null,
        }),
      );
      await tester.pumpAndSettle();
      expect(find.text('Fresh verified result'), findsOneWidget);
      expect(client.readingPosts, 1);
      expect(client.readingGets, greaterThanOrEqualTo(3));
    },
  );
  for (final outcome in ['failed', 'cancelled', 'ended']) {
    testWidgets(
      '$outcome with only a user prompt ACKs a visible terminal marker',
      (tester) async {
        client.reading = ConversationReadState.fromJson({
          ...readingState(outcome: outcome).json,
          'latestResult': {
            ...readingState(outcome: outcome).latestResult!.json,
            'itemId': null,
          },
        });
        client.page = ConversationEventPage.fromJson({
          'events': [
            {
              'id': 'prompt',
              'kind': 'user-message',
              'content': 'Synthetic user prompt',
              'turn_id': 'turn',
            },
          ],
          'next_cursor': null,
        });
        await tester.runAsync(host.refresh);
        client.onAcknowledge = (version, _) async =>
            ConversationReadState.fromJson({
              ...client.reading.json,
              'status': 'read',
              'firstUnread': null,
            });
        await chat(tester, target: client.reading);
        expect(client.readingPosts, 1);
        expect(client.eventReads, greaterThanOrEqualTo(2));
      },
    );
  }
  testWidgets(
    'unknown ACK plus ordinary input cannot replay; explicit view retries after fresh proof',
    (tester) async {
      client.onAcknowledge = (_, _) async {
        client.reading = readingState(version: 'readback-new-version');
        throw const ApiException(
          'connection_failed',
          controlOutcome: 'unknown',
        );
      };
      await chat(tester);
      expect(client.readingPosts, 1);
      final input = find.byType(EditableText).first;
      await tester.enterText(input, 'A draft only');
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 6));
      await tester.pumpAndSettle();
      expect(client.readingPosts, 1);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      for (var i = 0; i < 5; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 1)),
        );
        await tester.pump();
      }
      client.ready();
      await tester.pumpAndSettle();
      expect(client.readingPosts, 1);
      client.onAcknowledge = null;
      await tester.tap(find.byKey(const ValueKey('reading-view-result')));
      await tester.pumpAndSettle();
      expect(client.readingPosts, 2);
      expect(client.reading.status, 'read');
      expect(client.sends, 0);
    },
  );
  testWidgets(
    'running unread appears once with a dot and native read removes the dot',
    (tester) async {
      client.rows = [
        SessionSummary.fromJson({
          ...client.session.json,
          'continuation': {
            'status': 'running',
            'executionLocation': 'agentkib',
          },
        }),
      ];
      await tester.runAsync(host.refresh);
      // Running work turns its status ring unless motion is reduced, as the
      // system setting does here, so the app can settle.
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const AgentKibApp(),
        ),
      );
      await tester.pumpAndSettle();
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
      expect(
        find.byKey(const ValueKey('running-unread:session-test')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('inbox-review:session-test')),
        findsNothing,
      );
      client.reading = readingState(status: 'read', version: 'native-read');
      client.rows = [
        SessionSummary.fromJson({
          ...client.session.json,
          'continuation': {'status': 'running'},
        }),
      ];
      await tester.runAsync(host.refresh);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('running-unread:session-test')),
        findsNothing,
      );
      expect(client.readingPosts, 0);
    },
  );
  testWidgets(
    'confirmed read state with no running or pending items shows recent work',
    (tester) async {
      client.reading = readingState(status: 'read');
      await tester.runAsync(host.refresh);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const AgentKibApp(),
        ),
      );
      await tester.pumpAndSettle();
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
      // Home lists the latest conversations instead of an empty page.
      expect(find.byKey(const ValueKey('inbox-all-clear')), findsNothing);
      expect(find.byKey(const ValueKey('inbox-recent')), findsOneWidget);
      expect(find.byKey(const ValueKey('review-unsupported')), findsNothing);
      expect(find.byKey(const ValueKey('inbox-review')), findsNothing);
      expect(client.readingPosts, 0);
    },
  );
  for (final locale in [
    const Locale('en'),
    const Locale('zh', 'Hans'),
    const Locale('zh', 'Hant'),
    const Locale('ja'),
  ]) {
    testWidgets(
      'review outcomes and fallback scope fit 320 wide at 1.8x in $locale',
      (tester) async {
        tester.view.physicalSize = const Size(320, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final reading = ReadStateRepository(host);
        addTearDown(reading.dispose);
        for (final outcome in ['completed', 'failed', 'cancelled', 'ended']) {
          client.reading = readingState(
            source: 'agentkib',
            outcome: outcome,
            version: outcome,
          );
          await tester.runAsync(host.refresh);
          await reading.refresh('session-test');
          await tester.pumpWidget(
            MaterialApp(
              locale: locale,
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(
                  context,
                ).copyWith(textScaler: const TextScaler.linear(1.8)),
                child: child!,
              ),
              home: Scaffold(
                body: SingleChildScrollView(
                  child: InboxReview(repository: reading, running: const {}),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(
            find.byKey(const ValueKey('inbox-review:session-test')),
            findsOneWidget,
          );
          expect(find.byKey(const ValueKey('review-fallback')), findsOneWidget);
          expect(tester.takeException(), isNull);
        }
      },
    );
  }
}
