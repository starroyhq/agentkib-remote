import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/conversations/conversation_controller.dart';
import 'package:agentkib_remote/conversations/conversation_screen.dart';
import 'package:agentkib_remote/conversations/conversation_state_store.dart';
import 'package:agentkib_remote/core/strings.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:agentkib_remote/ui/common.dart';
import 'package:flutter/material.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

class _Client extends FakeHostClient {
  _Client(super.connection);

  void text(String text) {
    state = LiveState.fromJson({
      ...idleLive().json,
      'status': 'running',
      'turnId': 'turn-live',
      'sendEnabled': false,
      'stopEnabled': true,
    });
    updates.add(
      ConversationUpdate(
        state: ConversationState(
          sessionId: 'session-test',
          live: state,
          ready: true,
          streamText: text,
        ),
        event: const HostEvent(type: 'session-ready'),
      ),
    );
  }

  @override
  Future<SessionQueue> sessionQueue(
    String sessionId, {
    String agent = 'codex',
  }) async => SessionQueue.fromJson({'sessionId': sessionId, 'data': []});
}

class _Controller extends ConversationController {
  _Controller(super.host, super.session);

  int bodyReads = 0;

  @override
  List<ConversationItem> get items {
    bodyReads++;
    return super.items;
  }
}

class _Store extends ConversationStateStore {
  _Store(super.host) : controller = _Controller(host, testSession());
  final _Controller controller;

  @override
  ConversationController acquire(
    SessionSummary session, {
    bool exclusive = true,
  }) => controller;

  @override
  void release(ConversationController controller) => controller.suspend();

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }
}

void main() {
  late HostRepository host;
  late _Client client;
  late _Store store;

  Future<void> open(WidgetTester tester) async {
    host = HostRepository(
      MemorySecrets(),
      clientFactory: (connection, _, _) => client = _Client(connection),
    );
    await host.connect('https://synthetic.example.test');
    store = _Store(host);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          hostProvider.overrideWith((_) => host),
          conversationStateProvider.overrideWith((_) => store),
        ],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: ConversationScreen(session: testSession()),
        ),
      ),
    );
    await tester.pumpAndSettle();
    client.ready();
    await tester.pumpAndSettle();
  }

  tearDown(() => store.dispose());

  testWidgets('a burst scans and paints the latest body on the next frame', (
    tester,
  ) async {
    await open(tester);
    store.controller.bodyReads = 0;
    for (var i = 0; i < 40; i++) {
      client.text('Streaming answer $i');
    }
    await tester.idle();
    // Receiving text updates state immediately without repeatedly walking the
    // loaded transcript between two display frames.
    expect(store.controller.streamText, 'Streaming answer 39');
    expect(store.controller.bodyReads, 0);
    await tester.pump();
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is MarkdownBody && widget.data == 'Streaming answer 39',
      ),
      findsOneWidget,
    );
    expect(store.controller.bodyReads, greaterThan(0));
    expect(tester.takeException(), isNull);
  });

  testWidgets('a queued body update cannot survive identity revocation', (
    tester,
  ) async {
    await open(tester);
    client.text('Queued private answer');
    await tester.idle();
    client.identity = Access.fromJson({'status': 'ended'});
    host.synchronizeAccess();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('host-changed')), findsOneWidget);
    expect(find.byType(MessageCard), findsNothing);
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is MarkdownBody && widget.data == 'Queued private answer',
      ),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'a stream error keeps the latest text and shows only the connection strip',
    (tester) async {
      await open(tester);
      client.text('Last received answer');
      client.updates.addError(const ApiException('stream_recovery_failed'));
      await tester.idle();
      expect(store.controller.connected, isFalse);
      expect(store.controller.canStop, isFalse);
      await tester.pump(const Duration(seconds: 2));
      expect(find.byType(ErrorNotice), findsNothing);
      expect(
        find.byKey(const ValueKey('conversation-header-connection')),
        findsOneWidget,
      );
      expect(find.text('Connection lost, restoring…'), findsNothing);
      expect(
        find.byWidgetPredicate(
          (widget) =>
              widget is MarkdownBody && widget.data == 'Last received answer',
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('backgrounding ignores text delivered by the old subscription', (
    tester,
  ) async {
    await open(tester);
    client.text('Visible before background');
    await tester.pump();
    for (final state in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await tester.idle();
    client.text('Late private text from the old stream');
    await tester.pump();
    expect(store.controller.suspended, isTrue);
    expect(store.controller.canStop, isFalse);
    expect(store.controller.streamText, 'Visible before background');
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is MarkdownBody &&
            widget.data == 'Late private text from the old stream',
      ),
      findsNothing,
    );
    for (final state in [
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('leaving with a queued frame does not rebuild a disposed page', (
    tester,
  ) async {
    await open(tester);
    client.text('A late answer');
    await tester.idle();
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    expect(tester.takeException(), isNull);
  });
}
