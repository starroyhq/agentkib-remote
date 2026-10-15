import 'dart:async';
import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'account/account_screen.dart';
import 'conversations/catalog_screen.dart';
import 'conversations/conversation_screen.dart';
import 'core/providers.dart';
import 'core/diagnostics.dart';
import 'account/account_repository.dart';
import 'core/strings.dart';
import 'core/session_visibility.dart';
import 'hosts/computers_screen.dart';
import 'inbox/inbox_screen.dart';
import 'search/search_screen.dart';
import 'hosts/host_repository.dart';
import 'files/files_screen.dart';
import 'history/history_search_screen.dart';
import 'ui/app_theme.dart';
import 'ui/chrome.dart';
import 'ui/common.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  LicenseRegistry.addLicense(() async* {
    yield LicenseEntryWithLineBreaks(const [
      'AgentKib agent icons',
    ], await rootBundle.loadString('assets/agents/NOTICE.txt'));
  });
  final previousFlutterError = FlutterError.onError;
  FlutterError.onError = (details) {
    appDiagnostics.recordError(details.exception);
    (previousFlutterError ?? FlutterError.presentError)(details);
  };
  final previousPlatformError = PlatformDispatcher.instance.onError;
  PlatformDispatcher.instance.onError = (error, stack) {
    appDiagnostics.recordError(error, source: DiagnosticErrorSource.platform);
    return previousPlatformError?.call(error, stack) ?? false;
  };
  runApp(const ProviderScope(child: AgentKibApp()));
}

class AgentKibApp extends ConsumerStatefulWidget {
  const AgentKibApp({super.key});
  @override
  ConsumerState<AgentKibApp> createState() => _AgentKibAppState();
}

class _AgentKibAppState extends ConsumerState<AgentKibApp>
    with WidgetsBindingObserver {
  int _lifecycleEpoch = 0;
  final rootObserver = LiquidGlassNavigatorObserver(),
      shellObserver = LiquidGlassNavigatorObserver();
  late final GoRouter router = GoRouter(
    initialLocation: '/inbox',
    observers: [rootObserver],
    routes: [
      ShellRoute(
        observers: [shellObserver],
        builder: (context, state, child) =>
            _AppShell(location: state.uri.path, child: child),
        routes: [
          GoRoute(
            path: '/inbox',
            pageBuilder: (_, state) => _tabPage(state, const InboxScreen()),
          ),
          GoRoute(
            path: '/sessions',
            pageBuilder: (_, state) => _tabPage(state, const CatalogScreen()),
          ),
          GoRoute(
            path: '/account',
            pageBuilder: (_, state) => _tabPage(state, const AccountScreen()),
          ),
        ],
      ),
      // Computers moved from a tab into Account; old links land on the inbox.
      GoRoute(path: '/computers', redirect: (_, _) => '/inbox'),
      GoRoute(
        path: ComputersScreen.path,
        builder: (_, _) => const ComputersScreen(),
      ),
      GoRoute(path: '/search', builder: (_, _) => const SearchScreen()),
      GoRoute(
        path: '/conversation/:id',
        redirect: (_, state) {
          final host = ref.read(hostProvider);
          final session = _routeSession(state);
          if (host.isSessionExcluded(state.pathParameters['id']!) ||
              session != null && !isSessionVisible(session)) {
            return '/sessions';
          }
          return null;
        },
        builder: (context, state) {
          final host = ref.read(hostProvider);
          final session = _routeSession(state);
          if (session == null ||
              host.client == null ||
              host.access?.approved != true) {
            return Scaffold(
              appBar: appNavigationBar(context, title: ''),
              body: EmptyState(
                icon: Icons.computer,
                message: context.strings('selectComputer'),
              ),
            );
          }
          return ConversationScreen(
            key: ValueKey('${host.generation}:${session.id}'),
            session: session,
          );
        },
      ),
      GoRoute(
        path: '/history',
        builder: (context, _) =>
            HistorySearchScreen(host: ref.read(hostProvider)),
      ),
      GoRoute(
        path: '/files',
        builder: (context, _) => FilesScreen(host: ref.read(hostProvider)),
      ),
      GoRoute(
        path: '/workspace/:id/files',
        builder: (context, state) => FilesScreen(
          host: ref.read(hostProvider),
          workspaceId: state.pathParameters['id']!,
          sessionId: state.uri.queryParameters['session'],
        ),
      ),
    ],
    errorBuilder: (context, _) => Scaffold(
      appBar: appNavigationBar(context, title: ''),
      body: EmptyState(
        icon: Icons.error_outline,
        message: context.strings('request_failed'),
        action: TextButton(
          onPressed: () => context.go('/inbox'),
          child: Text(context.strings('inbox')),
        ),
      ),
    ),
  );

  SessionSummary? _routeSession(GoRouterState state) {
    final id = state.pathParameters['id'];
    // A refreshed catalog takes precedence over a row saved in an old link.
    final latest = ref
        .read(hostProvider)
        .catalog
        ?.sessions
        .where((session) => session.id == id)
        .firstOrNull;
    final extra = state.extra;
    return latest ?? (extra is SessionSummary && extra.id == id ? extra : null);
  }

  // Peer tabs replace one another atomically. A detail-page transition would
  // keep the previous tab painting behind the new tab during its animation.
  NoTransitionPage<void> _tabPage(GoRouterState state, Widget child) =>
      NoTransitionPage<void>(
        key: state.pageKey,
        name: state.name ?? state.path,
        restorationId: state.pageKey.value,
        child: Builder(
          builder: (context) => ColoredBox(
            color: Theme.of(context).scaffoldBackgroundColor,
            child: child,
          ),
        ),
      );

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    ref
        .read(diagnosticsProvider)
        .recordLifecycle(DiagnosticLifecycleState.values.byName(state.name));
    if (state == AppLifecycleState.resumed) {
      unawaited(_restore());
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached ||
        state == AppLifecycleState.hidden) {
      ++_lifecycleEpoch;
      ref.read(hostProvider).setForeground(false);
    }
  }

  Future<void> _restore() async {
    final host = ref.read(hostProvider),
        account = ref.read(accountProvider),
        epoch = ++_lifecycleEpoch;
    await Future.wait([
      host.refresh().catchError((Object _) {
        /* HostRepository exposes the error. */
      }),
      if (account.profile != null && !account.busy)
        account.refresh().catchError((Object _) {
          /* AccountRepository exposes the error. */
        }),
    ]);
    if (mounted && epoch == _lifecycleEpoch) host.setForeground(true);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    router.dispose();
    rootObserver.dispose();
    shellObserver.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(hostProvider.select((host) => host.catalog), (_, next) {
      final path = router.routeInformationProvider.value.uri.pathSegments;
      if (path.length == 2 &&
          path.first == 'conversation' &&
          ref.read(hostProvider).isSessionExcluded(path.last)) {
        router.refresh();
      }
    });
    ref.listen(
      accountProvider.select(
        (account) => (account.identityGeneration, account.profile?.id),
      ),
      (previous, next) {
        if (previous == null ||
            previous == next ||
            previous.$2 == null && next.$2 == null) {
          return;
        }
        ref.read(hostProvider).disconnect();
        ref.read(diagnosticsProvider).clear();
        // Initial sign-in owns its route: registration must keep recovery
        // codes visible, and sign-in returns to the page that opened it.
        // Only invalidate navigation when an existing identity has ended.
        if (previous.$2 != null) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted) return;
            final account = ref.read(accountProvider);
            if ((account.identityGeneration, account.profile?.id) == next) {
              router.go('/inbox');
            }
          });
        }
      },
    );
    ref.listen(accountProvider.select((account) => account.error), (
      previous,
      next,
    ) {
      if (next != null && next != previous) {
        ref
            .read(diagnosticsProvider)
            .recordError(
              AccountException(next),
              source: DiagnosticErrorSource.account,
            );
      }
    });
    final preferences = ref.watch(preferencesProvider);
    return MaterialApp.router(
      title: 'AgentKib',
      debugShowCheckedModeBanner: false,
      routerConfig: router,
      themeMode: preferences.theme,
      locale: preferences.locale,
      supportedLocales: const [
        Locale('en'),
        Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hans'),
        Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'),
        Locale('ja'),
      ],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      theme: buildAppTheme(Brightness.light),
      darkTheme: buildAppTheme(Brightness.dark),
      builder: (context, child) => LiquidGlassAppearance(
        mode: preferences.theme,
        child: LiquidGlassTheme(
          data: LiquidGlassThemeData(
            reduceTransparency: preferences.reduceTransparency,
            reduceMotion:
                preferences.reduceMotion ||
                MediaQuery.disableAnimationsOf(context),
          ),
          child: child!,
        ),
      ),
    );
  }
}

class _AppShell extends ConsumerWidget {
  const _AppShell({required this.location, required this.child});
  final String location;
  final Widget child;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = context.strings;
    final index = location.startsWith('/account')
        ? 2
        : location.startsWith('/sessions')
        ? 1
        : 0;
    final host = ref.watch(hostProvider);
    // Until the inbox lists items (phase 3): conversations the catalog marks
    // as waiting for the person, plus operations awaiting verification.
    final waiting = host.access?.approved != true
        ? 0
        : (host.catalog?.sessions ?? const <SessionSummary>[])
                  .where((v) => isSessionVisible(v) && v.pendingInteraction)
                  .length +
              host.pending.length;
    return Scaffold(
      extendBody: true,
      body: SafeArea(bottom: false, child: child),
      bottomNavigationBar: LiquidGlassTabBar(
        selectedIndex: index,
        onSelected: (value) =>
            context.go(['/inbox', '/sessions', '/account'][value]),
        items: [
          LiquidGlassTabItem(
            label: s('inbox'),
            icon: Icons.inbox_outlined,
            selectedIcon: Icons.inbox,
            sfSymbol: 'tray',
            badge: waiting == 0 ? null : '$waiting',
          ),
          LiquidGlassTabItem(
            label: s('sessions'),
            icon: Icons.chat_bubble_outline,
            selectedIcon: Icons.chat_bubble,
            sfSymbol: 'bubble.left.and.bubble.right',
          ),
          LiquidGlassTabItem(
            label: s('account'),
            icon: Icons.person_outline,
            selectedIcon: Icons.person,
            sfSymbol: 'person.crop.circle',
          ),
        ],
        // Search covers the current computer; without one the search page
        // says to choose a computer, so the button stays in place.
        trailingAction: LiquidGlassAction(
          id: 'tab-search',
          label: s('search'),
          icon: Icons.search,
          sfSymbol: 'magnifyingglass',
          onPressed: () => context.push('/search'),
        ),
      ),
    );
  }
}
