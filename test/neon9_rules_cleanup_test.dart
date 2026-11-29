import 'dart:convert';
import 'dart:io';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/account/account_repository.dart';
import 'package:agentkib_remote/conversations/conversation_connection_gate.dart';
import 'package:agentkib_remote/core/config.dart';
import 'package:agentkib_remote/core/preferences.dart';
import 'package:agentkib_remote/core/providers.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:agentkib_remote/l10n/app_localizations.dart';
import 'package:agentkib_remote/ui/app_theme.dart';
import 'package:agentkib_remote/ui/chrome.dart';
import 'package:agentkib_remote/ui/common.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'support/fakes.dart';

class _OfflineClient extends FakeHostClient {
  _OfflineClient(super.connection);
  @override
  Future<Access> connect() async => throw const ApiException('network_unknown');
  @override
  Future<Access> access() async => throw const ApiException('network_unknown');
  @override
  Future<ConversationCatalog> catalog() async =>
      throw const ApiException('network_unknown');
}

void main() {
  testWidgets('AppPageHeader hides back button when Navigator.canPop is false', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: Scaffold(
          body: AppPageHeader(
            title: 'Deep-linked conversation',
            actions: (_) => const [],
          ),
        ),
      ),
    );
    expect(
      find.byWidgetPredicate(
        (w) => w is LiquidGlassButton && w.id == 'page-back',
      ),
      findsNothing,
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: ElevatedButton(
                onPressed: () => Navigator.of(context).push<void>(
                  MaterialPageRoute(
                    builder: (_) => Scaffold(
                      body: AppPageHeader(
                        title: 'Pushed page',
                        actions: (_) => const [],
                      ),
                    ),
                  ),
                ),
                child: const Text('Push'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Push'));
    await tester.pumpAndSettle();
    expect(
      find.byWidgetPredicate(
        (w) => w is LiquidGlassButton && w.id == 'page-back',
      ),
      findsOneWidget,
    );
  });

  testWidgets('ErrorNotice uses Retry label instead of Refresh across locales', (
    tester,
  ) async {
    for (final (locale, expected) in [
      (const Locale('zh'), '重试'),
      (const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'), '重試'),
      (const Locale('ja'), '再試行'),
      (const Locale('en'), 'Retry'),
    ]) {
      await tester.pumpWidget(
        MaterialApp(
          locale: locale,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: buildAppTheme(Brightness.light),
          home: Scaffold(
            body: ErrorNotice(StateError('boom'), retry: () {}),
          ),
        ),
      );
      expect(find.text(expected), findsOneWidget);
    }
  });

  test('U37/U49/P2-4 l10n strings drop received-by-computer and refresh advice', () {
    for (final locale in AppLocalizations.supportedLocales) {
      final s = lookupAppLocalizations(locale);
      expect(s.doneAllowed, isNot(contains('电脑已接收')));
      expect(s.doneAllowed, isNot(contains('電腦已接收')));
      expect(s.doneAllowed, isNot(contains('Received by')));
      expect(s.doneAllowed, isNot(contains('コンピュータが受信')));
      expect(s.diffReadOnly('MacBook Pro', '12:06'), isNot(contains('只读查看')));
      expect(s.diffReadOnly('MacBook Pro', '12:06'), isNot(contains('刷新于')));
      expect(s.diffReadOnly('MacBook Pro', '12:06'), isNot(contains('refreshed')));
      expect(s.staleRevision, isNot(contains('刷新')));
      expect(s.requestFailed, isNot(contains('刷新')));
      expect(s.uncertain, isNot(contains('刷新')));
      expect(s.settingsUnknown, isNot(contains('刷新')));
    }
  });

  test(
    'all ARB localization files reject explanatory refresh/verify/reload/no-resend prose',
    () {
      // Short action button labels, compact status words, and factual error
      // labels that legitimately contain the root verb/noun without prose.
      const shortLabelsAndBadges = <String>{
        'refresh',
        'projectAgentRefresh',
        'reconcile',
        'reconcileShort',
        'reconcileManaged',
        'reloadDraft',
        'workerReportVerifyNow',
        'projectAgentAssignReconcile',
        'statusVerify',
        'statusChecking',
        'statusReconcileFailed',
        'projectAgentAssignOutcomeUnknown',
        'pendingRequests',
        'managedConfirmed',
        'managedUnconfirmed',
        'uncertain',
        'networkUnknown',
        'responseUnknown',
        'settingsUnknown',
        'homeSourceRefreshing',
        'workerReportBadgeRestartUnknown',
        'workerReportBadgeControlUnconfirmed',
        'workerReportBadgeInterruptedUnknown',
        'riskUnknownWorkspace',
      };

      // Account registration / login / password reset recovery flows are held
      // separately for product sign-off and excluded from conversation cleanup.
      const accountAuthExemptKeys = <String>{
        'signupUnknown',
        'loginUnknown',
        'resetUnknown',
        'accountRefreshSignInRequired',
      };

      final allowed = <String>{
        ...shortLabelsAndBadges,
        ...accountAuthExemptKeys,
      };

      final forbiddenByFile = <String, RegExp>{
        'app_zh.arb': RegExp(
          r'刷新|核对|重新加载|勿重复|不会自动重|不会再次尝试|请先确认最新状态|本次消息尚未发送|消息尚未发送|本次操作尚未执行',
        ),
        'app_zh_Hant.arb': RegExp(
          r'重新整理|重新載入|核對|勿重複|不會自動重|不會再次嘗試|請先確認最新狀態|訊息尚未傳送|本次操作尚未執行',
        ),
        'app_ja.arb': RegExp(
          r'更新してください|再読み込み|再送しないで|再送信しないで|自動で再送|自動再送信|結果を確認して|状態を確認して|確認してから|先に確認して|メッセージは送信されていません|この操作は実行されていません',
        ),
        'app_en.arb': RegExp(
          r'refresh|reload this form|do not (resend|resubmit|repeat|submit)|will not (be )?(re)?sen[td].*automatically|verify (the|its|this|before)|check the (latest|current|saved|conversation)|so (the message|it) was not sent|so nothing was done',
          caseSensitive: false,
        ),
      };

      final arbFiles = Directory('lib/l10n')
          .listSync()
          .whereType<File>()
          .where((f) => f.path.endsWith('.arb'))
          .toList()
        ..sort((a, b) => a.path.compareTo(b.path));
      expect(
        arbFiles.map((f) => f.uri.pathSegments.last).toSet(),
        equals(forbiddenByFile.keys.toSet()),
      );

      final violations = <String>[];

      for (final file in arbFiles) {
        final name = file.uri.pathSegments.last;
        final pattern = forbiddenByFile[name]!;
        final decoded =
            jsonDecode(file.readAsStringSync()) as Map<String, Object?>;
        for (final entry in decoded.entries) {
          if (entry.key.startsWith('@') || entry.value is! String) continue;
          final text = entry.value! as String;
          if (!pattern.hasMatch(text)) continue;
          if (!allowed.contains(entry.key)) {
            violations.add('$name:${entry.key} => $text');
          }
        }
      }

      expect(
        violations,
        isEmpty,
        reason:
            'Unexpected explanatory refresh/verify/reload/no-resend copy in ARB '
            'files:\n${violations.join('\n')}',
      );
    },
  );

  testWidgets('ConversationConnectionGate uses LiquidGlassButton for offline actions', (
    tester,
  ) async {
    final host = HostRepository(
      MemorySecrets(),
      clientFactory: (conn, _, _) => _OfflineClient(conn),
    );
    host.current = const SavedHost(
      address: 'https://offline.example.test',
      name: 'MacBook Pro',
    );
    final account = AccountRepository(
      config: AppConfig.environment(),
      store: MemorySecrets(),
    );
    final prefs = Preferences()..locale = const Locale('zh');
    final router = GoRouter(
      initialLocation: '/conversation/s-off',
      routes: [
        GoRoute(
          path: '/conversation/:id',
          builder: (_, state) => ConversationConnectionGate(
            sessionId: state.pathParameters['id']!,
          ),
        ),
        GoRoute(path: '/sessions', builder: (_, _) => const Scaffold()),
        GoRoute(path: '/account/computers', builder: (_, _) => const Scaffold()),
      ],
    );
    addTearDown(router.dispose);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          hostProvider.overrideWith((_) => host),
          accountProvider.overrideWith((_) => account),
          preferencesProvider.overrideWith((_) => prefs),
        ],
        child: MaterialApp.router(
          locale: const Locale('zh'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: buildAppTheme(Brightness.light),
          routerConfig: router,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('conversation-retry-connection')),
      findsOneWidget,
    );
    expect(
      tester.widget(find.byKey(const ValueKey('conversation-retry-connection'))),
      isA<LiquidGlassButton>(),
    );
    expect(
      tester.widget(find.byKey(const ValueKey('conversation-connection-back'))),
      isA<LiquidGlassButton>(),
    );
    expect(
      tester.widget(find.byKey(const ValueKey('conversation-switch-computer'))),
      isA<LiquidGlassButton>(),
    );
  });
}
