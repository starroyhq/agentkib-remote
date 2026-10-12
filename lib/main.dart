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
import 'hosts/host_repository.dart';
import 'files/files_screen.dart';
import 'history/history_search_screen.dart';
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
    initialLocation: '/computers',
    observers: [rootObserver],
    routes: [
      ShellRoute(
        observers: [shellObserver],
        builder: (context, state, child) =>
            _AppShell(location: state.uri.path, child: child),
        routes: [
          GoRoute(
            path: '/computers',
            pageBuilder: (_, state) => _tabPage(state, const ComputersScreen()),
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
              appBar: AppBar(),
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
      appBar: AppBar(),
      body: EmptyState(
        icon: Icons.error_outline,
        message: context.strings('request_failed'),
        action: TextButton(
          onPressed: () => context.go('/computers'),
          child: Text(context.strings('computers')),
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
              router.go('/computers');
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
      theme: _theme(Brightness.light),
      darkTheme: _theme(Brightness.dark),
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

  ThemeData _theme(Brightness brightness) {
    final dark = brightness == Brightness.dark;
    final foreground = dark ? Colors.white : Colors.black;
    final background = dark ? Colors.black : Colors.white;
    final colors = (dark ? const ColorScheme.dark() : const ColorScheme.light())
        .copyWith(
          primary: foreground,
          onPrimary: background,
          primaryContainer: dark
              ? const Color(0xff303030)
              : const Color(0xffeeeeee),
          onPrimaryContainer: foreground,
          secondary: foreground,
          onSecondary: background,
          secondaryContainer: dark
              ? const Color(0xff262626)
              : const Color(0xfff0f0f0),
          onSecondaryContainer: foreground,
          tertiary: foreground,
          onTertiary: background,
          tertiaryContainer: dark
              ? const Color(0xff303030)
              : const Color(0xffeeeeee),
          onTertiaryContainer: foreground,
          surface: background,
          onSurface: foreground,
          onSurfaceVariant: dark
              ? const Color(0xffa3a3a3)
              : const Color(0xff686868),
          surfaceDim: dark ? Colors.black : const Color(0xffe9e9e9),
          surfaceBright: dark ? const Color(0xff303030) : Colors.white,
          surfaceContainerLowest: background,
          surfaceContainerLow: dark
              ? const Color(0xff111111)
              : const Color(0xfffafafa),
          surfaceContainer: dark
              ? const Color(0xff1b1b1b)
              : const Color(0xfff5f5f5),
          surfaceContainerHigh: dark
              ? const Color(0xff242424)
              : const Color(0xffeeeeee),
          surfaceContainerHighest: dark
              ? const Color(0xff303030)
              : const Color(0xffe5e5e5),
          outline: dark ? const Color(0xff5c5c5c) : const Color(0xffa0a0a0),
          outlineVariant: dark
              ? const Color(0xff2b2b2b)
              : const Color(0xffe7e7e7),
          inverseSurface: foreground,
          onInverseSurface: background,
          inversePrimary: background,
          primaryFixed: foreground,
          primaryFixedDim: foreground,
          onPrimaryFixed: background,
          onPrimaryFixedVariant: background,
          secondaryFixed: foreground,
          secondaryFixedDim: foreground,
          onSecondaryFixed: background,
          onSecondaryFixedVariant: background,
          tertiaryFixed: foreground,
          tertiaryFixedDim: foreground,
          onTertiaryFixed: background,
          onTertiaryFixedVariant: background,
          surfaceTint: Colors.transparent,
        );
    return ThemeData(
      useMaterial3: true,
      colorScheme: colors,
      scaffoldBackgroundColor: background,
      dividerColor: colors.outlineVariant,
      splashFactory: NoSplash.splashFactory,
      inputDecorationTheme: InputDecorationTheme(
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide.none,
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide.none,
        ),
        filled: true,
        fillColor: colors.surfaceContainer,
      ),
      cardTheme: CardThemeData(
        elevation: 0,
        color: colors.surfaceContainer,
        surfaceTintColor: Colors.transparent,
        margin: const EdgeInsets.symmetric(vertical: 6),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
      ),
      appBarTheme: AppBarTheme(
        backgroundColor: background,
        foregroundColor: foreground,
        surfaceTintColor: Colors.transparent,
        centerTitle: false,
        scrolledUnderElevation: 0,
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
    return Scaffold(
      extendBody: true,
      appBar: index == 2 ? LiquidGlassNavigationBar(title: s('account')) : null,
      body: SafeArea(bottom: false, child: child),
      bottomNavigationBar: LiquidGlassTabBar(
        selectedIndex: index,
        onSelected: (value) =>
            context.go(['/computers', '/sessions', '/account'][value]),
        items: [
          LiquidGlassTabItem(
            label: s('computers'),
            icon: Icons.computer_outlined,
            selectedIcon: Icons.computer,
            sfSymbol: 'desktopcomputer',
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
      ),
    );
  }
}
