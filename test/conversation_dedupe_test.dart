import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/conversations/conversation_screen.dart';
import 'package:agentkib_remote/core/preferences.dart';
import 'package:agentkib_remote/core/providers.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:agentkib_remote/l10n/app_localizations.dart';
import 'package:agentkib_remote/ui/app_theme.dart';
import 'package:agentkib_remote/ui/tool_activity.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fakes.dart';

class _DedupeClient extends FakeHostClient {
  _DedupeClient(super.connection);

  final Map<String?, ConversationEventPage> pages = {};
  final List<String?> eventCursors = [];

  @override
  Future<ConversationEventPage> events(
    String sessionId, {
    String? cursor,
    int limit = 100,
  }) async {
    eventCursors.add(cursor);
    return pages[cursor] ?? page;
  }
}

SessionStreamEvent _streamEvent(
  int seq,
  String type,
  JsonMap payload, {
  String sessionId = 'session-test',
}) => SessionStreamEvent.fromJson({
  'protocolVersion': 2,
  'subscriptionId': 'sub-1',
  'sessionId': sessionId,
  'runtimeBootId': 'boot-1',
  'epoch': 'epoch-1',
  'seq': seq,
  'cursor': 'c$seq',
  'type': type,
  'payload': payload,
});

JsonMap _toolJson(
  String id, {
  required String turnId,
  required String command,
  String status = 'completed',
  bool ephemeral = false,
}) => {
  'id': id,
  'kind': 'tool-summary',
  'turn_id': turnId,
  'tool_name': 'Bash',
  'tool_status': status,
  'content': command,
  'attachment_count': 0,
  'truncated': false,
  if (ephemeral) 'ephemeral': true,
  'tool': {
    'kind': 'execute',
    'title': command,
    'content': [
      {'type': 'terminal', 'command': command},
    ],
  },
};

void main() {
  var seq = 0;

  Future<_DedupeClient> openScreen(
    WidgetTester tester, {
    required List<JsonMap> initialEvents,
    String? nextCursor,
    Map<String?, ConversationEventPage>? extraPages,
    LiveState? initialLive,
    Locale locale = const Locale('zh'),
  }) async {
    seq++;
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    SharedPreferences.setMockInitialValues({});
    final secrets = MemorySecrets();
    late _DedupeClient client;
    final host = HostRepository(
      secrets,
      clientFactory: (connection, _, _) {
        client = _DedupeClient(connection)
          ..identity = approvedAccess()
          ..state = initialLive ?? idleLive()
          ..page = ConversationEventPage.fromJson({
            'events': initialEvents,
            'next_cursor': nextCursor,
            'warnings': <String>[],
          });
        if (extraPages != null) client.pages.addAll(extraPages);
        return client;
      },
    );
    await host.connect('https://dedupe-$seq.example.test', name: 'Dev Mac');
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      ProviderScope(
        key: ValueKey('dedupe-scope-$seq'),
        overrides: [
          secretStoreProvider.overrideWithValue(secrets),
          hostProvider.overrideWith((_) => host),
          preferencesProvider.overrideWith(
            (_) => Preferences()..locale = locale,
          ),
        ],
        child: MaterialApp(
          locale: locale,
          theme: buildAppTheme(Brightness.light),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(disableAnimations: true),
            child: child!,
          ),
          home: ConversationScreen(
            key: ValueKey('dedupe-conv-$seq'),
            session: testSession(agent: 'claude-code'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return client;
  }

  for (final arrivalOrder in ['live-first', 'history-first']) {
    testWidgets(
      'deduplicates terminal streaming prefix and tool previews when $arrivalOrder',
      (tester) async {
        final runningLive = {
          ...idleLive().json,
          'status': 'running',
          'revision': 2,
          'turnId': 'bridge-turn-1',
          'transcriptTurnId': 'native-turn-1',
          'executionMode': 'claude-follower',
          'executionLocation': 'terminal',
          'sendEnabled': false,
          'stopEnabled': true,
          'streamText': '先检查代码状态。接下来继续验证测试。',
        };
        final historyEvents = <JsonMap>[
          {
            'id': 'u-1',
            'kind': 'user-message',
            'turn_id': 'native-turn-1',
            'content': '跑一遍检查',
            'attachment_count': 0,
            'truncated': false,
          },
          _toolJson(
            'toolu_1',
            turnId: 'native-turn-1',
            command: 'git status --short',
          ),
          {
            'id': 'msg-commentary-1',
            'kind': 'agent-message',
            'turn_id': 'native-turn-1',
            'message_phase': 'commentary',
            'content': '先检查代码状态。',
            'attachment_count': 0,
            'truncated': false,
          },
          _toolJson(
            'toolu_2',
            turnId: 'native-turn-1',
            command: 'flutter test',
          ),
        ];
        final previewTool = _toolJson(
          '${claudeFollowerToolPrefix}toolu_1',
          turnId: 'bridge-turn-1',
          command: 'git status --short',
          status: 'running',
          ephemeral: true,
        );

        final client = await openScreen(
          tester,
          initialEvents: arrivalOrder == 'history-first'
              ? historyEvents
              : const [],
          initialLive: LiveState.fromJson(runningLive),
        );

        var streamState = ConversationState(sessionId: 'session-test');
        void emit(int seqNum, String type, JsonMap payload) {
          final event = _streamEvent(seqNum, type, payload);
          streamState = reduceSessionEvent(streamState, event);
          client.updates.add(
            ConversationUpdate(
              state: streamState.copyWith(ready: true),
              event: HostEvent(type: 'session-event', data: event.json),
            ),
          );
        }

        if (arrivalOrder == 'live-first') {
          emit(0, 'snapshot', {'live': runningLive, 'items': [previewTool]});
          await tester.pumpAndSettle();
          // Preview tool and full stream text are visible before history lands.
          expect(find.text('git status --short'), findsOneWidget);
          expect(find.text('先检查代码状态。接下来继续验证测试。'), findsOneWidget);

          // Now history arrives via invalidate -> events().
          client.page = ConversationEventPage.fromJson({
            'events': historyEvents,
            'warnings': <String>[],
          });
          emit(1, 'invalidate', {'domains': ['history']});
          await tester.pumpAndSettle();
        } else {
          // History was already loaded on mount; now live snapshot + late preview arrive.
          emit(0, 'snapshot', {'live': runningLive, 'items': const []});
          emit(1, 'item-upsert', previewTool);
          await tester.pumpAndSettle();
        }

        // Only the unpersisted trailing suffix stays in the live stream area;
        // the persisted prefix is folded inside the single process card.
        expect(find.byType(ToolActivityGroup), findsOneWidget);
        expect(find.text('flutter test'), findsOneWidget);
        expect(find.text('git status --short'), findsNothing);
        expect(
          tester
              .widget<ToolActivityGroup>(find.byType(ToolActivityGroup))
              .items
              .where(isToolItem)
              .map((item) => item.id),
          ['toolu_1', 'toolu_2'],
        );
        expect(find.text('接下来继续验证测试。'), findsOneWidget);
        expect(find.text('先检查代码状态。接下来继续验证测试。'), findsNothing);

        // Final reply lands and snapshot retires the preview wire ID.
        client.page = ConversationEventPage.fromJson({
          'events': [
            ...historyEvents,
            {
              'id': 'msg-final-1',
              'kind': 'agent-message',
              'turn_id': 'native-turn-1',
              'message_phase': 'final_answer',
              'content': '检查全部通过。',
              'attachment_count': 0,
              'truncated': false,
            },
          ],
          'warnings': <String>[],
        });
        emit(2, 'snapshot', {
          'live': {
            ...idleLive().json,
            'revision': 3,
            'turnId': 'bridge-turn-1',
            'transcriptTurnId': null,
            'streamText': '',
          },
          'items': const [],
          'replaceItems': true,
          'preserveItemsOutsideCoverage': true,
          'removedItemIds': ['${claudeFollowerToolPrefix}toolu_1'],
        });
        emit(3, 'invalidate', {'domains': ['history']});
        await tester.pumpAndSettle();

        expect(find.byType(ToolActivityGroup), findsOneWidget);
        expect(find.text('过程'), findsOneWidget);
        expect(find.text('flutter test'), findsNothing);
        expect(find.text('检查全部通过。'), findsOneWidget);
        expect(find.text('接下来继续验证测试。'), findsNothing);
        // Process card stays strictly above the final reply.
        expect(
          tester.getBottomLeft(find.byType(ToolActivityGroup)).dy,
          lessThanOrEqualTo(tester.getTopLeft(find.text('检查全部通过。')).dy),
        );

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  testWidgets(
    'folds interleaved commentary and late tools into one process card before final reply',
    (tester) async {
      await openScreen(
        tester,
        initialEvents: [
          {
            'id': 'u-1',
            'kind': 'user-message',
            'turn_id': 'turn-1',
            'content': '运行完整检查',
            'attachment_count': 0,
            'truncated': false,
          },
          _toolJson('t1', turnId: 'turn-1', command: 'echo batch-1'),
          {
            'id': 'c1',
            'kind': 'agent-message',
            'turn_id': 'turn-1',
            'message_phase': 'commentary',
            'content': '第一批检查完成，继续第二批。',
            'attachment_count': 0,
            'truncated': false,
          },
          _toolJson('t2', turnId: 'turn-1', command: 'echo batch-2'),
          {
            'id': 'final-1',
            'kind': 'agent-message',
            'turn_id': 'turn-1',
            'message_phase': 'final_answer',
            'content': '全部三批检查已完成。',
            'attachment_count': 0,
            'truncated': false,
          },
          // Late tool recorded after the final answer in the same turn.
          _toolJson('t3', turnId: 'turn-1', command: 'echo batch-3'),
        ],
      );

      // All 3 tools + commentary fold into ONE process card before the final reply.
      expect(find.byType(ToolActivityGroup), findsOneWidget);
      expect(find.text('过程'), findsOneWidget);
      expect(find.text('全部三批检查已完成。'), findsOneWidget);
      expect(find.text('第一批检查完成，继续第二批。'), findsNothing);
      expect(
        tester.getBottomLeft(find.byType(ToolActivityGroup)).dy,
        lessThanOrEqualTo(tester.getTopLeft(find.text('全部三批检查已完成。')).dy),
      );

      // Expanding reveals the commentary note and all 3 tools in order.
      await tester.tap(find.byType(ToolActivityGroup));
      await tester.pumpAndSettle();
      expect(find.text('echo batch-1'), findsOneWidget);
      expect(find.text('第一批检查完成，继续第二批。'), findsOneWidget);
      expect(find.text('echo batch-2'), findsOneWidget);
      expect(find.text('echo batch-3'), findsOneWidget);
      expect(
        tester.getTopLeft(find.text('echo batch-1')).dy,
        lessThan(tester.getTopLeft(find.text('第一批检查完成，继续第二批。')).dy),
      );
      expect(
        tester.getTopLeft(find.text('第一批检查完成，继续第二批。')).dy,
        lessThan(tester.getTopLeft(find.text('echo batch-2')).dy),
      );

      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'preserves repeated identical inputs across turns and keeps order across paginated history',
    (tester) async {
      final olderPage = ConversationEventPage.fromJson({
        'events': [
          {
            'id': 'u-turn-1',
            'kind': 'user-message',
            'turn_id': 'turn-1',
            'content': '重复指令',
            'attachment_count': 0,
            'truncated': false,
          },
          _toolJson('t-turn-1-a', turnId: 'turn-1', command: 'echo t1-a'),
          _toolJson('t-turn-1-b', turnId: 'turn-1', command: 'echo t1-b'),
          {
            'id': 'a-turn-1',
            'kind': 'agent-message',
            'turn_id': 'turn-1',
            'message_phase': 'final_answer',
            'content': '同样的回复',
            'attachment_count': 0,
            'truncated': false,
          },
        ],
        'next_cursor': null,
        'warnings': <String>[],
      });

      final client = await openScreen(
        tester,
        nextCursor: 'cursor-older',
        extraPages: {'cursor-older': olderPage},
        initialEvents: [
          {
            'id': 'u-turn-2',
            'kind': 'user-message',
            'turn_id': 'turn-2',
            'content': '重复指令',
            'attachment_count': 0,
            'truncated': false,
          },
          _toolJson('t-turn-2-a', turnId: 'turn-2', command: 'echo t2-a'),
          _toolJson('t-turn-2-b', turnId: 'turn-2', command: 'echo t2-b'),
          {
            'id': 'a-turn-2',
            'kind': 'agent-message',
            'turn_id': 'turn-2',
            'message_phase': 'final_answer',
            'content': '同样的回复',
            'attachment_count': 0,
            'truncated': false,
          },
        ],
      );

      expect(find.text('重复指令'), findsOneWidget);
      expect(find.text('同样的回复'), findsOneWidget);

      await tester.tap(find.text('加载更早消息'));
      await tester.pumpAndSettle();
      expect(client.eventCursors, contains('cursor-older'));

      // Both turns keep their own identical input, process card, and identical reply.
      expect(find.text('重复指令'), findsNWidgets(2));
      expect(find.text('同样的回复'), findsNWidgets(2));
      expect(find.byType(ToolActivityGroup), findsNWidgets(2));

      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
