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
