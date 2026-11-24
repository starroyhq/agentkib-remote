import 'dart:async';
import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'account/account_screen.dart';
import 'conversations/catalog_screen.dart';
import 'conversations/conversation_connection_gate.dart';
import 'conversations/conversation_screen.dart';
import 'conversations/read_state_repository.dart';
import 'conversations/split_view.dart';
import 'core/preferences.dart';
import 'core/providers.dart';
import 'core/diagnostics.dart';
import 'account/account_repository.dart';
import 'account/computer_names.dart';
import 'core/strings.dart';
import 'hosts/computer_details_screen.dart';
import 'hosts/computers_screen.dart';
import 'inbox/inbox_controller.dart';
import 'inbox/inbox_screen.dart';
import 'push/push_platform.dart';
import 'push/push_provider.dart';
import 'search/search_screen.dart';
import 'hosts/host_repository.dart';
import 'files/files_screen.dart';
import 'history/history_search_screen.dart';
import 'ui/adaptive_layout.dart';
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
  final rootObserver = LiquidGlassNavigatorObserver(),
      shellObserver = LiquidGlassNavigatorObserver();
  late final GoRouter router = GoRouter(
    initialLocation: '/inbox',
    observers: [rootObserver],
    routes: [
      ShellRoute(
        observers: [shellObserver],
        builder: (context, state, child) =>
            _AppShell(uri: state.uri, child: child),
        routes: [
          GoRoute(
            path: '/inbox',
            pageBuilder: (_, state) => _tabPage(state, const InboxScreen()),
          ),
          GoRoute(
            path: '/sessions',
            pageBuilder: (_, state) => _tabPage(
              state,
              CatalogScreen(
                createRequest: state.uri.queryParameters['new'],
                createAgent: state.uri.queryParameters['agent'],
                createWorkspace: state.uri.queryParameters['workspace'],
              ),
            ),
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
      GoRoute(
        path: ComputerDetailsScreen.path,
        builder: (_, _) => const ComputerDetailsScreen(),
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
        pageBuilder: (context, state) {
          final launch = state.extra;
          final id = state.pathParameters['id']!;
          final gate = ConversationConnectionGate(
            key: ValueKey('${state.pageKey.value}:$id'),
            sessionId: id,
            initialSession: _routeSession(state),
            reviewState:
                launch is ConversationReviewLaunch && launch.session.id == id
                ? launch.readState
                : null,
            firstMessage:
                launch is ConversationLaunch && launch.session.id == id
                ? launch.firstMessage
                : null,
            firstImages: launch is ConversationLaunch && launch.session.id == id
                ? launch.firstImages
                : const [],
          );
          // A root replacement has no retained page underneath it. Keeping
          // an outgoing shell alive for its entrance animation would reuse
          // the shell's Navigator key if the gate returns before it finishes.
          final pushed = router.routerDelegate.currentConfiguration.matches.any(
            (match) =>
                match is ImperativeRouteMatch && match.pageKey == state.pageKey,
          );
          final page = AppSplitView(selectedSessionId: id, child: gate);
          // Beside the sidebar a conversation takes the place of the page,
          // without sliding the sidebar along with it.
          return pushed && windowLayoutOf(context) == WindowLayout.compact
              ? MaterialPage<void>(
                  key: state.pageKey,
                  name: state.name ?? state.path,
                  arguments: {
                    ...state.pathParameters,
                    ...state.uri.queryParameters,
                  },
                  restorationId: state.pageKey.value,
                  child: page,
                )
              : NoTransitionPage<void>(
                  key: state.pageKey,
                  name: state.name ?? state.path,
                  arguments: {
                    ...state.pathParameters,
                    ...state.uri.queryParameters,
                  },
                  restorationId: state.pageKey.value,
                  child: page,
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
        message: context.strings.requestFailed,
        action: TextButton(
          onPressed: () => context.go('/inbox'),
          child: Text(context.strings.home),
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
    final routed = extra is ConversationLaunch
        ? extra.session
        : extra is ConversationReviewLaunch
        ? extra.session
        : extra;
    return latest ??
        (routed is SessionSummary && routed.id == id ? routed : null);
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
    router.routerDelegate.addListener(_reportVisibleSession);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final push = ref.read(pushProvider)..onOpen = _openNotification;
      unawaited(push.start());
    });
  }

  /// A tapped notification opens its session on its computer, switching to
  /// that computer first; without a session it opens the computer's inbox.
  Future<void> _openNotification(PushOpen open) async {
    final host = ref.read(hostProvider);
    final computer = host.saved
        .where(
          (saved) =>
              Uri.tryParse(saved.address)?.host.startsWith('${open.device}.') ==
              true,
        )
        .firstOrNull;
    router.go('/inbox');
    if (computer == null) return;
    if (host.current?.address != computer.address) {
      try {
        await host.connect(computer.address, name: computer.name);
      } catch (_) {
        // The repository keeps the chosen computer and shows its error.
        return;
      }
    }
    final session = open.sessionId;
    if (!mounted || session == null) return;
    unawaited(router.push('/conversation/${Uri.encodeComponent(session)}'));
  }

  /// Alerts about the session on screen are not shown as banners.
  void _reportVisibleSession() {
    final path = router.routeInformationProvider.value.uri.pathSegments;
    final session = path.length == 2 && path.first == 'conversation'
        ? path.last
        : null;
    final device = session == null
        ? null
        : ref.read(hostProvider).access?.accountLogin?.deviceId;
    unawaited(
      ref
          .read(pushProvider)
          .platform
          .setVisible(
            device: device,
            sessionId: device == null ? null : session,
          )
          .catchError((Object _) {}),
    );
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
      ref.read(hostProvider).setForeground(false);
    }
  }

  Future<void> _restore() async {
    final host = ref.read(hostProvider), account = ref.read(accountProvider);
    await Future.wait([
      host.resume().catchError((Object _) {
        /* HostRepository exposes the error. */
      }),
      if (account.profile != null && !account.busy)
        account.refresh(includeDevices: true).catchError((Object _) {
          /* AccountRepository exposes the error. */
        }),
      // Permission or Live Activities may have changed in Settings.
      ref.read(pushProvider).sync(),
    ]);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    router.routerDelegate.removeListener(_reportVisibleSession);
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
        (account) => (account.sessionGeneration, account.profile?.id),
      ),
      (previous, next) {
        if (previous == null || previous == next) {
          return;
        }
        if (next.$2 != null) {
          unawaited(
            ref.read(accountProvider).devices().then<void>((_) {}).catchError((
              Object _,
            ) {
              // Directory failures remain retryable from the account page.
            }),
          );
        }
        // Restoring a saved account only populates the profile. Accepted
        // sign-in and explicit invalidation advance the session boundary;
        // failed/canceled attempts must retain independent computer pairings.
        if (previous.$1 == next.$1 && previous.$2 == null) {
          return;
        }
        ref.read(hostProvider).disconnect(clearCatalogSnapshots: true);
        ref.read(diagnosticsProvider).clear();
        // Initial sign-in owns its route: registration must keep recovery
        // codes visible, and sign-in returns to the page that opened it.
        // Only invalidate navigation when an existing identity has ended.
        if (previous.$2 != null) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted) return;
            final account = ref.read(accountProvider);
            if ((account.sessionGeneration, account.profile?.id) == next) {
              router.go('/inbox');
            }
          });
        }
      },
    );
    // What this phone asks computers for follows the account, the connected
    // computer and the notification preferences.
    ref.listen(
      accountProvider.select(
        (account) => (account.sessionGeneration, account.profile?.id),
      ),
      (_, _) => unawaited(ref.read(pushProvider).sync()),
    );
    ref.listen(
      hostProvider.select((host) => (host.current?.address, host.access)),
      (_, _) {
        unawaited(ref.read(pushProvider).sync());
        _reportVisibleSession();
      },
    );
    ref.listen(
      preferencesProvider.select(
        (preferences) => (preferences.pushAlerts, preferences.pushLiveActivity),
      ),
      (_, _) => unawaited(ref.read(pushProvider).sync()),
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
      supportedLocales: Preferences.supportedLocales,
      localeListResolutionCallback: Preferences.resolveLocale,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      theme: buildAppTheme(Brightness.light),
      darkTheme: buildAppTheme(Brightness.dark),
      builder: (context, child) => LiquidGlassAppearance(
        mode: preferences.theme,
        child: LiquidGlassTheme(
          // Transparency and motion follow the system: native glass takes
          // Reduce Transparency from UIKit, and Flutter motion takes Reduce
          // Motion from the platform.
          data: LiquidGlassThemeData(
            reduceMotion: MediaQuery.disableAnimationsOf(context),
          ),
          child: AccountComputerNames(
            account: ref.read(accountProvider),
            child: child!,
          ),
        ),
      ),
    );
  }
}

class _AppShell extends ConsumerWidget {
  const _AppShell({required this.uri, required this.child});
  final Uri uri;
  final Widget child;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = context.strings, location = uri.path;
    final regular = windowLayoutOf(context) == WindowLayout.regular;
    // Beside the sidebar its list is the Conversations tab, so the tab's own
    // page gives way to Home, where a location from the phone layout leads.
    final catalog = regular && location.startsWith('/sessions');
    if (catalog) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (context.mounted) context.go('/inbox');
      });
    }
    final index = location.startsWith('/account')
        ? 2
        : location.startsWith('/sessions')
        ? 1
        : 0;
    // Approvals, questions and operations to verify on the current computer.
    final waiting = ref.watch(inboxProvider).count;
    // Home starts a conversation beside the sidebar through the sidebar's
    // list, which then owns the new conversation sheet.
    final create = location == '/inbox' ? uri.queryParameters : const {};
    return Scaffold(
      extendBody: true,
      body: AppSplitView(
        section: location.startsWith('/account')
            ? SidebarSection.account
            : SidebarSection.home,
        createRequest: create['new'],
        createAgent: create['agent'],
        createWorkspace: create['workspace'],
        child: SafeArea(
          bottom: false,
          child: catalog ? const SizedBox.shrink() : child,
        ),
      ),
      bottomNavigationBar: regular
          ? null
          : LiquidGlassTabBar(
              selectedIndex: index,
              onSelected: (value) =>
                  context.go(['/inbox', '/sessions', '/account'][value]),
              items: [
                LiquidGlassTabItem(
                  label: s.home,
                  icon: Icons.home_outlined,
                  selectedIcon: Icons.home,
                  sfSymbol: 'house',
                  badge: waiting == 0 ? null : '$waiting',
                ),
                LiquidGlassTabItem(
                  label: s.sessions,
                  icon: Icons.chat_bubble_outline,
                  selectedIcon: Icons.chat_bubble,
                  sfSymbol: 'bubble.left.and.bubble.right',
                ),
                LiquidGlassTabItem(
                  label: s.account,
                  icon: Icons.person_outline,
                  selectedIcon: Icons.person,
                  sfSymbol: 'person.crop.circle',
                ),
              ],
              // Search covers the current computer; without one the search page
              // says to choose a computer, so the button stays in place.
              trailingAction: LiquidGlassAction(
                id: 'tab-search',
                label: s.search,
                icon: Icons.search,
                sfSymbol: 'magnifyingglass',
                onPressed: () => context.push('/search'),
              ),
            ),
    );
  }
}
