import 'dart:convert';
import 'dart:io';
import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_mobile/conversations/conversation_screen.dart';
import 'package:agentkib_mobile/core/preferences.dart';
import 'package:agentkib_mobile/core/providers.dart';
import 'package:agentkib_mobile/hosts/host_repository.dart';
import 'package:agentkib_mobile/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import '../test/support/fakes.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('synthetic long conversation, input, disconnect and lifecycle', (
    tester,
  ) async {
    final secrets = MemorySecrets();
    late FakeHostClient client;
    final host = HostRepository(
      secrets,
      clientFactory: (connection, _, _) => client = FakeHostClient(connection),
    );
    await host.connect('https://synthetic.example.test');
    client.page = ConversationEventPage.fromJson({
      'events': [
        for (var i = 0; i < 300; i++)
          {
            'id': 'record-$i',
            'kind': i.isEven ? 'user-message' : 'agent-message',
            'content': 'Synthetic message $i\n\n你好 👋 • 日本語 • **Markdown**',
          },
      ],
    });
    // WidgetTester cannot synthesize UIKit UITouch events. Exercise the real
    // Flutter input/control flow with opaque controls; native glass hit testing
    // is checked separately in Device Hub. The iOS 26+ tab remains UIKit.
    final preferences = Preferences()
      ..locale = const Locale('en')
      ..reduceTransparency = true;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          secretStoreProvider.overrideWithValue(secrets),
          hostProvider.overrideWith((ref) => host),
          preferencesProvider.overrideWith((ref) => preferences),
        ],
        child: const AgentKibApp(),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('computer-conversations')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Synthetic conversation'));
    await tester.pumpAndSettle();
    client.ready();
    await tester.pumpAndSettle();
    expect(find.byType(ConversationScreen), findsOneWidget);
    // WidgetTester enters editing values including UTF-16 composing characters.
    // Actual Chinese keyboard candidate selection is a separate device check.
    await tester.enterText(find.byType(TextField), '你好 👩🏽‍💻\n確認する');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('composer-send')));
    await tester.pumpAndSettle();
    expect(client.sends, 1);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      isEmpty,
    );
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    client.state = client.state.merge({
      'status': 'running',
      'turnId': 'synthetic-stream-turn',
      'sendEnabled': false,
      'stopEnabled': true,
    });
    final memoryBefore = ProcessInfo.currentRss;
    final watch = Stopwatch()..start();
    for (var i = 0; i < 100; i++) {
      final cursor = 'stream-$i';
      final text = List.filled(i + 1, '增量 👋 ').join();
      client.updates.add(
        ConversationUpdate(
          state: ConversationState(
            sessionId: 'session-test',
            cursor: cursor,
            seq: i,
            live: client.state,
            streamText: text,
            ready: true,
          ),
          event: HostEvent(
            type: 'session-event',
            data: {
              'protocolVersion': 2,
              'sessionId': 'session-test',
              'subscriptionId': 'qa',
              'runtimeBootId': 'boot-test',
              'epoch': 'qa',
              'seq': i,
              'cursor': cursor,
              'type': 'text-delta',
              'payload': {'offset': 0, 'text': text},
            },
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 16));
    }
    watch.stop();
    await tester.pump();
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is SafeMarkdown &&
            widget.text == List.filled(100, '增量 👋 ').join(),
      ),
      findsOneWidget,
    );
    binding.reportData = {
      'synthetic_records': 300,
      'stream_updates': 100,
      'elapsed_ms': watch.elapsedMilliseconds,
      'rss_before_bytes': memoryBefore,
      'rss_after_bytes': ProcessInfo.currentRss,
      'mode': 'debug simulator; not a physical-device performance benchmark',
    };
    debugPrint('AGENTKIB_QA_METRICS ${jsonEncode(binding.reportData)}');
    expect(tester.takeException(), isNull);
    final list = find.byType(ListView).first;
    await tester.drag(list, const Offset(0, 450));
    await tester.pumpAndSettle();
    for (final state in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await tester.pumpAndSettle();
    client.ready();
    await tester.pumpAndSettle();
    client.identity = Access.fromJson({'status': 'ended'});
    host.synchronizeAccess();
    await tester.pumpAndSettle();
    expect(find.byType(MessageCard), findsNothing);
    expect(find.byType(TextField), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    // Gives canceled stream subscriptions an event-loop turn to drain.
    await Future<void>.delayed(Duration.zero);
    expect(client.updates.hasListener, false);
  });
}
