import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/conversations/catalog_screen.dart';
import 'package:agentkib_remote/conversations/conversation_controller.dart';
import 'package:agentkib_remote/conversations/conversation_screen.dart';
import 'package:agentkib_remote/core/providers.dart';
import 'package:agentkib_remote/core/reason_codes.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:agentkib_remote/l10n/app_localizations.dart';
import 'package:agentkib_remote/search/search_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'files_test_support.dart';
import 'support/fakes.dart';

void main() {
  test(
    'maps all D-group reason codes across 4 locales with phone-available actions and zero U35 desktop prose',
    () {
      const codes = [
        // after-refresh
        ('stale_cursor', ReasonActionKind.refresh, '历史已更新', 'History changed'),
        (
          'TRANSCRIPT_CURSOR_STALE',
          ReasonActionKind.refresh,
          '历史已更新',
          'History changed',
        ),
        (
          'devin-source-changed',
          ReasonActionKind.refresh,
          'Devin 会话来源已变更',
          'Devin conversation source changed',
        ),
        (
          'history-read-missing',
          ReasonActionKind.refresh,
          '会话记录暂时不可用',
          'Conversation record temporarily unavailable',
        ),
        // after-backoff
        (
          'history-read-failed',
          ReasonActionKind.retry,
          '暂时读不到历史',
          'History temporarily unavailable',
        ),
        (
          'runtime_read_timeout',
          ReasonActionKind.retry,
          '历史读取超时',
          'History read timed out',
        ),
        (
          'catalog_read_timeout',
          ReasonActionKind.retry,
          '会话目录读取超时',
          'Conversation list timed out',
        ),
        (
          'TRANSCRIPT_UNREADABLE',
          ReasonActionKind.retry,
          '暂时读不到会话记录',
          'Conversation record temporarily unreadable',
        ),
        (
          'dsh-history-unavailable',
          ReasonActionKind.retry,
          'DeepSeek Harness 历史暂不可用',
          'DeepSeek Harness history temporarily unavailable',
        ),
        (
          'dsh-history-timeout',
          ReasonActionKind.retry,
          'DeepSeek Harness 历史读取超时',
          'DeepSeek Harness history read timed out',
        ),
        (
          'devin-source-busy',
          ReasonActionKind.retry,
          'Devin 会话来源正忙',
          'Devin conversation source busy',
        ),
        (
          'devin-source-unavailable',
          ReasonActionKind.retry,
          '暂时读不到 Devin 的会话',
          'Devin conversations temporarily unavailable',
        ),
        (
          'source-unavailable',
          ReasonActionKind.retry,
          '暂时读不到会话来源',
          'Conversation source temporarily unavailable',
        ),
        (
          'source-partial',
          ReasonActionKind.retry,
          '已读到部分会话',
          'Some conversations could not be read',
        ),
        // after-user-action (no desktop button on phone, U35)
        (
          'devin-source-corrupt',
          ReasonActionKind.none,
          'Devin 会话库已损坏',
          'Devin conversation database is damaged',
        ),
        (
          'devin-source-denied',
          ReasonActionKind.none,
          'Devin 会话库读取权限不足',
          'Cannot access the Devin conversation database',
        ),
        (
          'devin-source-record',
          ReasonActionKind.none,
          'Devin 会话记录无法解析',
          'Cannot parse Devin conversation records',
        ),
        (
          'devin-source-unsafe',
          ReasonActionKind.none,
          'Devin 会话库位置不可用',
          'Devin conversation database location unavailable',
        ),
        (
          'devin-source-unsupported',
          ReasonActionKind.none,
          'Devin 会话库格式不受支持',
          'Devin conversation database format unsupported',
        ),
        // never
        (
          'TRANSCRIPT_CURSOR_INVALID',
          ReasonActionKind.none,
          '历史页位置无效',
          'Invalid history page position',
        ),
        (
          'TRANSCRIPT_SCAN_STATE_LIMIT',
          ReasonActionKind.none,
          '历史读取超出上限',
          'History read exceeds the limit',
        ),
        (
          'devin-source-limit',
          ReasonActionKind.none,
          'Devin 会话库超出读取上限',
          'Devin conversation database exceeds the read limit',
        ),
        // D07 search
        (
          'history-source-stale',
          ReasonActionKind.searchAgain,
          '搜索结果已过期',
          'Search results expired',
        ),
        (
          'history-search-cursor-stale',
          ReasonActionKind.searchAgain,
          '搜索结果已过期',
          'Search results expired',
        ),
        (
          'history-source-changed',
          ReasonActionKind.searchAgain,
          '历史来源已变更',
          'History source changed',
        ),
        (
          'history-search-cache-unavailable',
          ReasonActionKind.retry,
          '搜索索引暂不可用',
          'Search index temporarily unavailable',
        ),
        (
          'history-source-unavailable',
          ReasonActionKind.refresh,
          '当前历史来源不可用',
          'History source unavailable',
        ),
        (
          'history-search-disabled',
          ReasonActionKind.none,
          '历史搜索已停用',
          'History search disabled',
        ),
        (
          'history-search-cursor-invalid',
          ReasonActionKind.searchAgain,
          '搜索页位置无效',
          'Invalid search page position',
        ),
        (
          'history-reference-range-invalid',
          ReasonActionKind.none,
          '引用范围无效或过大',
          'Reference selection is invalid or too large',
        ),
        (
          'history-search-input-invalid',
          ReasonActionKind.none,
          '搜索条件无效',
          'Invalid search criteria',
        ),
        // D09 catalog / general busy
        ('operation_busy', ReasonActionKind.retry, '暂时繁忙', 'Temporarily busy'),
        (
          'rate_limited',
          ReasonActionKind.retry,
          '会话目录正忙',
          'Conversation list busy',
        ),
        (
          'catalog_stale',
          ReasonActionKind.refresh,
          '会话目录已更新',
          'Conversation list changed',
        ),
        (
          'response_too_large',
          ReasonActionKind.none,
          '会话目录超出读取上限',
          'Conversation list exceeds the read limit',
        ),
      ];

      for (final (code, action, zhExpected, enExpected) in codes) {
        final zh = resolveReasonCode(
          ApiException(code),
          const Locale('zh'),
          scope: ReasonScope.general,
        );
        expect(zh.phrase, zhExpected, reason: code);
        expect(zh.action, action, reason: code);
        expect(zh.phrase, isNot(contains('电脑')), reason: code);

        final en = resolveReasonCode(ApiException(code), const Locale('en'));
        expect(en.phrase, enExpected, reason: code);

        for (final locale in [
          const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'),
          const Locale('ja'),
        ]) {
          final localized = resolveReasonCode(ApiException(code), locale);
          expect(localized.phrase, isNotEmpty, reason: '$code ($locale)');
          expect(localized.recognized, isTrue, reason: '$code ($locale)');
        }
      }

      // operation_busy uses desktop-aligned 4-locale short copy.
      const busyByLocale = [
        (Locale('zh'), '暂时繁忙'),
        (Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'), '暫時忙碌'),
        (Locale('ja'), '一時的に混雑しています'),
        (Locale('en'), 'Temporarily busy'),
      ];
      for (final (locale, expected) in busyByLocale) {
        final resolved = resolveReasonCode(
          const ApiException('operation_busy', statusCode: 409),
          locale,
        );
        expect(resolved.phrase, expected, reason: 'operation_busy ($locale)');
        expect(resolved.action, ReasonActionKind.retry);
      }

      // Result phase precedence: unknown outcome yields reconcileOnly with no manual verify button (U118).
      final unknownOutcome = resolveReasonCode(
        const ApiException(
          'runtime_read_timeout',
          statusCode: 504,
          controlOutcome: 'unknown',
        ),
        const Locale('zh'),
      );
      expect(unknownOutcome.outcomeUnknown, isTrue);
      expect(unknownOutcome.retry, ReasonRetryClass.reconcileOnly);
      expect(unknownOutcome.action, ReasonActionKind.none);

      // HTTP 504 outcome_unknown with reason=runtime_read_timeout on GET read.
      final readTimeout = resolveReasonCode(
        const ApiException(
          'outcome_unknown',
          statusCode: 504,
          reason: 'runtime_read_timeout',
        ),
        const Locale('zh'),
        scope: ReasonScope.history,
      );
      expect(readTimeout.phrase, '历史读取超时');
      expect(readTimeout.action, ReasonActionKind.retry);

      // Legacy catalog 504 outcome_unknown maps to catalog_read_timeout (D09).
      final catalog504 = resolveReasonCode(
        const ApiException('outcome_unknown', statusCode: 504),
        const Locale('zh'),
        scope: ReasonScope.catalog,
      );
      expect(catalog504.phrase, '会话目录读取超时');
      expect(catalog504.action, ReasonActionKind.retry);

      // Unknown raw error never leaks exception message.
      final unknown = resolveReasonCode(
        Exception('secret internal path /Users/x/db.sqlite'),
        const Locale('zh'),
      );
      expect(unknown.phrase, '操作未完成');
      expect(unknown.phrase, isNot(contains('sqlite')));
      final unknownCatalog = resolveReasonCode(
        const ApiException('request_failed'),
        const Locale('zh'),
        scope: ReasonScope.catalog,
      );
      expect(unknownCatalog.phrase, '暂时读不到会话目录');
      expect(unknownCatalog.action, ReasonActionKind.retry);
    },
  );

  test('turn-interleaved offers no retry', () {
    final resolved = resolveReasonCode(
      const ApiException(
        'stale_state',
        statusCode: 409,
        reason: 'turn-interleaved',
        controlOutcome: 'not-dispatched',
      ),
      const Locale('en'),
    );

    expect(resolved.code, 'turn-interleaved');
    expect(resolved.retry, ReasonRetryClass.never);
    expect(resolved.action, ReasonActionKind.none);
  });

  test('host-queue-pending requires user action before retry', () {
    final resolved = resolveReasonCode(
      const ApiException('host-queue-pending', statusCode: 409),
      const Locale('zh'),
    );

    expect(resolved.code, 'host-queue-pending');
    expect(resolved.retry, ReasonRetryClass.afterUserAction);
    expect(resolved.action, ReasonActionKind.none);
  });

  test('worker-restart-not-ready requires a refresh before retry', () {
    final resolved = resolveReasonCode(
      const ApiException('worker-restart-not-ready', statusCode: 409),
      const Locale('en'),
    );

    expect(resolved.code, 'worker-restart-not-ready');
    expect(resolved.retry, ReasonRetryClass.afterRefresh);
    expect(resolved.action, ReasonActionKind.refresh);
  });

  test('catalog-stale detail requires a refresh before retry', () {
    final resolved = resolveReasonCode(
      'catalog-stale',
      const Locale('en'),
      scope: ReasonScope.catalog,
    );

    expect(resolved.code, 'catalog-stale');
    expect(resolved.retry, ReasonRetryClass.afterRefresh);
    expect(resolved.action, ReasonActionKind.retry);
  });

  test(
    'D04: ConversationController.more rebuilds only for stale_cursor, never for other read failures',
    () async {
      late FakeHostClient client;
      final host = HostRepository(
        MemorySecrets(),
        clientFactory: (connection, _, _) =>
            client = FakeHostClient(connection),
      );
      addTearDown(host.dispose);
      await host.connect('https://synthetic.example.test');
      client.page = ConversationEventPage.fromJson({
        'events': [
          {'id': 'm1', 'kind': 'user-message', 'content': 'hello'},
        ],
        'next_cursor': 'c1',
      });
      final controller = ConversationController(host, testSession());
      addTearDown(controller.dispose);
      await controller.initialize();

      final cursors = <String?>[];
      client.onEvents = (cursor) async {
        cursors.add(cursor);
        throw const ApiException('history-read-failed', statusCode: 500);
      };
      await controller.more();
      // Must NOT rebuild with cursor == null on a non-stale-cursor failure.
      expect(cursors, ['c1']);
      expect(controller.items.map((e) => e.id), ['m1']);
      expect(controller.error, isA<ApiException>());
      expect((controller.error as ApiException).code, 'history-read-failed');
    },
  );

  testWidgets(
    'D02 & D08: renders catalog sourceIssues notice and DSH cached-history warning with phone actions',
    (tester) async {
      late FakeHostClient client;
      final host = HostRepository(
        MemorySecrets(),
        clientFactory: (connection, _, _) =>
            client = FakeHostClient(connection),
      );
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
      await host.connect('https://synthetic.example.test');
      host.catalog = ConversationCatalog.fromJson({
        'complete': false,
        'incompleteSources': [
          {'workspaceId': 'w1', 'agent': 'devin'},
        ],
        'sourceIssues': [
          {
            'workspaceId': 'w1',
            'agent': 'devin',
            'reasons': ['devin-source-busy'],
          },
          {
            'workspaceId': 'w1',
            'agent': 'antigravity',
            'reasons': ['antigravity-acp-disabled'],
          },
        ],
        'sessions': [
          {
            'id': 'session-test',
            'workspace_id': 'w1',
            'agent': 'deepseek-harness',
            'title': 'DSH 会话',
            'availability': 'readable',
            'archived': false,
            'sidechain': false,
          },
        ],
        'workspaces': [
          {'id': 'w1', 'name': 'App', 'path': '/fixture/app'},
        ],
        'indexEnabled': true,
      });

      final router = GoRouter(
        initialLocation: '/sessions',
        routes: [
          GoRoute(
            path: '/sessions',
            builder: (_, _) => const Scaffold(body: CatalogScreen()),
          ),
        ],
      );
      addTearDown(router.dispose);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            secretStoreProvider.overrideWithValue(MemorySecrets()),
            hostProvider.overrideWith((_) => host),
          ],
          child: MaterialApp.router(
            routerConfig: router,
            locale: const Locale('zh'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: (_, child) => LiquidGlassTheme(
              data: const LiquidGlassThemeData(
                reduceTransparency: true,
                reduceMotion: true,
              ),
              child: child!,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('catalog-source-issues')), findsNothing);
      expect(find.text('Devin 会话来源正忙'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('catalog-agent')));
      await tester.pumpAndSettle();
      expect(find.text('Devin 会话来源正忙'), findsOneWidget);
      expect(find.text('Antigravity'), findsNothing);
      await tester.tap(find.text('Devin').last);
      await tester.pumpAndSettle();
      final sourceNotice = find.byKey(
        const ValueKey('catalog-source-issue:devin'),
      );
      expect(sourceNotice, findsOneWidget);
      expect(find.text('Devin 会话来源正忙'), findsOneWidget);
      expect(find.text('重试'), findsOneWidget);
      // antigravity-acp-disabled must not surface as a failure.
      expect(find.text('Antigravity 仅提供本地历史'), findsNothing);

      // Verify DSH cached-history warning renders on ConversationScreen (D08).
      final dshHost = HostRepository(
        MemorySecrets(),
        clientFactory: (connection, _, _) =>
            client = FakeHostClient(connection),
      );
      await dshHost.connect('https://synthetic.example.test');
      client.page = ConversationEventPage.fromJson({
        'events': [
          {'id': 'm1', 'kind': 'agent-message', 'content': '缓存内容'},
        ],
        'warnings': ['dsh-history-unavailable'],
      });
      await tester.pumpWidget(
        ProviderScope(
          key: const ValueKey('dsh-scope'),
          overrides: [
            secretStoreProvider.overrideWithValue(MemorySecrets()),
            hostProvider.overrideWith((_) => dshHost),
          ],
          child: MaterialApp(
            locale: const Locale('zh'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: ConversationScreen(session: host.catalog!.sessions.single),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('conversation-history-warning')),
        findsOneWidget,
      );
      expect(find.text('正在显示上次读到的历史'), findsOneWidget);
      expect(find.text('重试'), findsOneWidget);
    },
  );

  testWidgets(
    'D07: SearchView shows short reason phrase and phone-appropriate action per search reason code',
    (tester) async {
      final client = ContentClient();
      client.searchHistory = (_) async =>
          throw const ApiException('history-source-stale', statusCode: 409);
      final host = contentHost(client);
      addTearDown(host.dispose);
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));

      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('zh'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: SearchView(
              host: host,
              fullTextOnly: true,
              initialQuery: 'auth',
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('search-error-notice')), findsOneWidget);
      expect(find.text('搜索结果已过期'), findsOneWidget);
      expect(find.text('重新搜索'), findsOneWidget);

      // history-search-disabled has no desktop-only button on phone (U35).
      client.searchHistory = (_) async =>
          throw const ApiException('history-search-disabled', statusCode: 409);
      await tester.tap(find.text('重新搜索'));
      await tester.pumpAndSettle();
      expect(find.text('历史搜索已停用'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('search-error-notice')),
          matching: find.byKey(const ValueKey('error-refresh')),
        ),
        findsNothing,
      );
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
