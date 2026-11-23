import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/conversations/conversation_controller.dart';
import 'package:agentkib_remote/conversations/conversation_screen.dart';
import 'package:agentkib_remote/conversations/conversation_status.dart';
import 'package:agentkib_remote/core/preferences.dart';
import 'package:agentkib_remote/core/providers.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:agentkib_remote/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import '../test/support/fakes.dart';

class _TrackedHostClient extends FakeHostClient {
  _TrackedHostClient(super.connection);
  int conversationListeners = 0, catalogListeners = 0;
  int peakConversationListeners = 0, conversationStarts = 0;

  @override
  Stream<ConversationUpdate> watchSession(String sessionId) =>
      Stream.multi((sink) {
        final conversation = sessionId.isNotEmpty;
        if (conversation) {
          conversationStarts++;
          conversationListeners++;
          if (conversationListeners > peakConversationListeners) {
            peakConversationListeners = conversationListeners;
          }
        } else {
          catalogListeners++;
        }
        var released = false;
        void release() {
          if (released) return;
          released = true;
          if (conversation) {
            conversationListeners--;
          } else {
            catalogListeners--;
          }
        }

        final subscription = updates.stream.listen(
          sink.addSync,
          onError: sink.addErrorSync,
          onDone: () {
            release();
            sink.closeSync();
          },
        );
        sink.onCancel = () async {
          await subscription.cancel();
          release();
        };
      });
}

void _streamUpdate(_TrackedHostClient client, int sequence, String text) {
  final cursor = 'stream-$sequence';
  client.updates.add(
    ConversationUpdate(
      state: ConversationState(
        sessionId: 'session-test',
        cursor: cursor,
        seq: sequence,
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
          'seq': sequence,
          'cursor': cursor,
          'type': 'text-delta',
          'payload': {'offset': 0, 'text': text},
        },
      ),
    ),
  );
}

Finder _historyList() => find
    .descendant(
      of: find.byType(ConversationScreen),
      matching: find.byType(ListView),
    )
    .first;

ScrollPosition _historyPosition(WidgetTester tester) =>
    tester.widget<ListView>(_historyList()).controller!.position;

ConversationController _controller(WidgetTester tester) => tester
    .widget<ConversationStatusStrip>(find.byType(ConversationStatusStrip))
    .controller;

(String, double) _visibleAnchor(WidgetTester tester) {
  final viewport = tester.getRect(_historyList());
  for (final element in find.byType(MessageCard).evaluate()) {
    final bounds = tester.getRect(find.byWidget(element.widget));
    if (bounds.overlaps(viewport)) {
      return (
        (element.widget as MessageCard).item.id,
        bounds.top - viewport.top,
      );
    }
  }
  throw TestFailure('Expected a visible history message');
}

Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() complete, {
  required String description,
}) async {
  // Running conversations keep an indeterminate progress animation active.
  // Wait for the operation under test, independently of unrelated frame work.
  for (var frame = 0; frame < 200; frame++) {
    await tester.pump(const Duration(milliseconds: 50));
    if (complete()) return;
  }
  throw TestFailure('Timed out waiting for $description');
}

Future<void> _drainNavigation(
  WidgetTester tester,
  HostRepository host,
  _TrackedHostClient client, {
  required bool conversation,
}) => _pumpUntil(
  tester,
  () {
    if (host.busy || client.catalogListeners != 1) return false;
    final screen = find.byType(ConversationScreen);
    if (!conversation) {
      return screen.evaluate().isEmpty &&
          client.conversationListeners == 0 &&
          find.text('Synthetic conversation').evaluate().length == 1;
    }
    if (screen.evaluate().length != 1 || client.conversationListeners != 1) {
      return false;
    }
    final route = ModalRoute.of(tester.element(screen));
    final controller = _controller(tester);
    return route?.isCurrent == true &&
        route?.animation?.status == AnimationStatus.completed &&
        !controller.suspended &&
        !controller.loading;
  },
  description: conversation
      ? 'the conversation route, host refresh and replacement subscription'
      : 'the conversation list and old subscription cancellation',
);

Future<void> _historyStable(WidgetTester tester) async {
  (double, double, double)? previous;
  var stableFrames = 0;
  await _pumpUntil(tester, () {
    final position = _historyPosition(tester);
    final metrics = (
      position.pixels,
      position.maxScrollExtent,
      position.viewportDimension,
    );
    if (!position.isScrollingNotifier.value &&
        metrics == previous &&
        MediaQuery.viewInsetsOf(
              tester.element(find.byType(ConversationScreen)),
            ).bottom ==
            0) {
      stableFrames++;
    } else {
      stableFrames = 0;
    }
    previous = metrics;
    return stableFrames >= 3;
  }, description: 'history scrolling, layout and keyboard dismissal');
}

Future<void> _conversationReady(WidgetTester tester) async {
  await _pumpUntil(
    tester,
    () => _controller(tester).connected && !_controller(tester).loading,
    description: 'the current conversation subscription to become ready',
  );
  await _historyStable(tester);
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('synthetic long conversation, input, disconnect and lifecycle', (
    tester,
  ) async {
    final secrets = MemorySecrets();
    late _TrackedHostClient client;
    final host = HostRepository(
      secrets,
      clientFactory: (connection, _, _) =>
          client = _TrackedHostClient(connection),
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
    // UIKit owns the iOS 26 tab labels, so they are not Flutter Text widgets.
    // This fixture covers the destination and conversation lifecycle; actual
    // native tab hit testing belongs to the XCTest acceptance suite.
    tester
        .widget<LiquidGlassTabBar>(find.byType(LiquidGlassTabBar))
        .onSelected(1);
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
      final text = List.filled(i + 1, '增量 👋 ').join();
      _streamUpdate(client, i, text);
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
    final routeSamples = <Map<String, Object?>>[];
    for (var pass = 0; pass < 5; pass++) {
      final draft = '未发送草稿 $pass 👩🏽‍💻\nContinue after navigation';
      await tester.enterText(find.byType(TextField), draft);
      FocusManager.instance.primaryFocus?.unfocus();
      await _historyStable(tester);
      final historyList = _historyList();
      if (pass == 0) {
        await tester.fling(historyList, const Offset(0, -1200), 1200);
      } else {
        await tester.drag(historyList, const Offset(0, 420));
      }
      await _historyStable(tester);
      final anchor = pass == 0 ? null : _visibleAnchor(tester);
      if (anchor == null) {
        expect(_historyPosition(tester).extentAfter, lessThan(3));
      } else {
        expect(_historyPosition(tester).extentAfter, greaterThan(100));
      }
      expect(client.conversationListeners, 1);
      final beforeExitRss = ProcessInfo.currentRss;
      await tester.tap(
        find.byWidgetPredicate(
          (widget) =>
              widget is LiquidGlassButton && widget.semanticLabel == 'Back',
        ),
      );
      await _drainNavigation(tester, host, client, conversation: false);
      expect(find.byType(ConversationScreen), findsNothing);
      expect(find.text('Synthetic conversation'), findsOneWidget);
      expect(client.conversationListeners, 0);
      expect(client.catalogListeners, 1);
      final offPageRss = ProcessInfo.currentRss;
      await tester.tap(find.text('Synthetic conversation'));
      await _drainNavigation(tester, host, client, conversation: true);
      client.ready();
      await _conversationReady(tester);
      expect(client.conversationListeners, 1);
      expect(client.peakConversationListeners, 1);
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        draft,
      );
      if (anchor == null) {
        expect(_historyPosition(tester).extentAfter, lessThan(3));
      } else {
        final card = find.byWidgetPredicate(
          (widget) => widget is MessageCard && widget.item.id == anchor.$1,
        );
        expect(card, findsOneWidget);
        final offset =
            tester.getTopLeft(card).dy - tester.getTopLeft(_historyList()).dy;
        expect(offset, closeTo(anchor.$2, 3));
      }
      for (var tick = 0; tick < 12; tick++) {
        _streamUpdate(
          client,
          100 + pass * 12 + tick,
          'Continuation $pass: ${List.filled(tick + 1, '增量 👋 ').join()}',
        );
        await tester.pump(const Duration(milliseconds: 16));
      }
      await _historyStable(tester);
      if (anchor == null) {
        expect(_historyPosition(tester).extentAfter, lessThan(3));
      } else {
        final card = find.byWidgetPredicate(
          (widget) => widget is MessageCard && widget.item.id == anchor.$1,
        );
        expect(card, findsOneWidget);
        final offset =
            tester.getTopLeft(card).dy - tester.getTopLeft(_historyList()).dy;
        expect(offset, closeTo(anchor.$2, 3));
        expect(find.byKey(const ValueKey('conversation-jump-latest')), findsOneWidget);
      }
      expect(
        client.sends,
        1,
        reason: 'Route recovery must never submit the draft',
      );
      expect(tester.takeException(), isNull);
      routeSamples.add({
        'pass': pass + 1,
        'follows_latest': anchor == null,
        'rss_before_exit_bytes': beforeExitRss,
        'rss_off_page_bytes': offPageRss,
        'rss_after_reentry_and_stream_bytes': ProcessInfo.currentRss,
        'active_conversation_subscriptions': client.conversationListeners,
        'peak_conversation_subscriptions': client.peakConversationListeners,
      });
    }
    binding.reportData = {
      ...?binding.reportData,
      'route_reentries': 5,
      'additional_stream_updates': 60,
      'conversation_subscription_starts': client.conversationStarts,
      'route_memory_samples': routeSamples,
      'memory_interpretation':
          'RSS observations only; no forced GC, no physical-device memory-leak or release-performance claim',
    };
    debugPrint('AGENTKIB_BETA_QA_METRICS ${jsonEncode(binding.reportData)}');
    final list = _historyList();
    await tester.drag(list, const Offset(0, 450));
    await _historyStable(tester);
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
    await _drainNavigation(tester, host, client, conversation: true);
    client.ready();
    await _conversationReady(tester);
    client.identity = Access.fromJson({'status': 'ended'});
    host.synchronizeAccess();
    await _pumpUntil(
      tester,
      () =>
          find.byType(MessageCard).evaluate().isEmpty &&
          find.byType(TextField).evaluate().isEmpty,
      description: 'revoked access to remove conversation content',
    );
    expect(find.byType(MessageCard), findsNothing);
    expect(find.byType(TextField), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await _pumpUntil(
      tester,
      () =>
          !client.updates.hasListener &&
          client.conversationListeners == 0 &&
          client.catalogListeners == 0,
      description: 'all disposed conversation and catalog subscriptions',
    );
    expect(client.updates.hasListener, false);
    expect(client.conversationListeners, 0);
    expect(client.catalogListeners, 0);
  });
}
