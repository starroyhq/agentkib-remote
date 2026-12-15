import 'dart:async';
import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'account/account_screen.dart';
import 'conversations/app_sidebar.dart';
import 'conversations/catalog_screen.dart';
import 'conversations/conversation_connection_gate.dart';
import 'conversations/conversation_screen.dart';
import 'conversations/read_state_repository.dart';
import 'core/preferences.dart';
import 'core/providers.dart';
import 'core/diagnostics.dart';
import 'core/system_reduce_transparency.dart';
import 'account/account_repository.dart';
import 'account/computer_names.dart';
import 'core/strings.dart';
import 'hosts/computer_details_screen.dart';
import 'hosts/computers_screen.dart';
import 'hosts/catalog_visibility.dart';
import 'inbox/inbox_controller.dart';
import 'inbox/inbox_screen.dart';
import 'push/push_platform.dart';
import 'push/push_provider.dart';
import 'search/search_screen.dart';
import 'hosts/host_repository.dart';
import 'files/files_screen.dart';
import 'history/history_search_screen.dart';
import 'conversations/photo_copies.dart';
import 'ui/adaptive_layout.dart';
import 'ui/app_theme.dart';
import 'ui/chrome.dart';
import 'ui/common.dart';
import 'ui/duo_layout.dart';
import 'ui/motion_visibility.dart';

Future<void> main() async {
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
  unawaited(appDiagnostics.initialize());
  unawaited(PhotoCopies.sweep());
  await appDiagnostics.readInstalledBuildInfo();
  runApp(const ProviderScope(child: AgentKibApp()));
}

class AgentKibApp extends ConsumerStatefulWidget {
  const AgentKibApp({super.key});
  @override
  ConsumerState<AgentKibApp> createState() => _AgentKibAppState();
}

class _AgentKibAppState extends ConsumerState<AgentKibApp>
    with WidgetsBindingObserver {
  int _liveActivityOpenEpoch = 0;
  final rootObserver = LiquidGlassNavigatorObserver(),
      shellObserver = LiquidGlassNavigatorObserver();
  late final GoRouter router = GoRouter(
    initialLocation: '/inbox',
    observers: [rootObserver],
    routes: [
      ShellRoute(
        observers: [shellObserver],
        builder: (context, state, child) => MotionPauseScope(
          paused: ModalRoute.isCurrentOf(context) == false,
          child: _AppShell(location: state.uri.path, child: child),
        ),
        routes: [
          GoRoute(
            path: '/inbox',
            pageBuilder: (_, state) => _tabPage(
              state,
              const CatalogVisibility(home: true, child: InboxScreen()),
            ),
          ),
          GoRoute(
            path: '/sessions',
            pageBuilder: (_, state) => _tabPage(
              state,
              const CatalogVisibility(child: CatalogScreen()),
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
            focusInteraction:
                state.uri.queryParameters['focus'] == 'interaction',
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
          // A size change only updates the split view, never the Page type.
          final detail = AppSplitView(
            sidebar: AppSidebar(location: state.uri.path, sessionId: id),
            child: gate,
          );
          return pushed
              ? MaterialPage<void>(
                  key: state.pageKey,
                  name: state.name ?? state.path,
                  arguments: {
                    ...state.pathParameters,
                    ...state.uri.queryParameters,
                  },
                  restorationId: state.pageKey.value,
                  child: detail,
                )
              : NoTransitionPage<void>(
                  key: state.pageKey,
                  name: state.name ?? state.path,
                  arguments: {
                    ...state.pathParameters,
                    ...state.uri.queryParameters,
                  },
                  restorationId: state.pageKey.value,
                  child: detail,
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
      _syncActivityComputerCount(ref.read(hostProvider).saved);
    });
  }

  /// Notifications can open a computer's inbox or a session. The task center
  /// widget keeps the current computer selected.
  Future<void> _openNotification(PushOpen open) async {
    final epoch = ++_liveActivityOpenEpoch;
    if (open.liveActivity) {
      await _openLiveActivity(open, epoch);
      return;
    }
    final device = open.device;
    final session = open.sessionId;
    if (device == null) {
      router.go('/inbox');
      return;
    }
    final host = ref.read(hostProvider);
    final computer = host.saved
        .where(
          (saved) =>
              Uri.tryParse(saved.address)?.host.startsWith('$device.') == true,
        )
        .firstOrNull;
    if (computer == null) {
      router.go('/inbox');
      return;
    }
    final config = router.routerDelegate.currentConfiguration;
    final top = config.matches.isEmpty ? null : config.matches.last;
    final currentPath =
        (top is ImperativeRouteMatch ? top.matches.uri : config.uri)
            .pathSegments;
    if (session != null &&
        host.current?.address == computer.address &&
        currentPath.length == 2 &&
        currentPath.first == 'conversation' &&
        currentPath.last == session) {
      return;
    }
    router.go('/inbox');
    if (host.current?.address != computer.address) {
      // Begin connecting immediately without blocking navigation: connect()
      // publishes current and generation synchronously, and the conversation
      // gate enters the conversation view as soon as a cached row is present.
      unawaited(
        host.connect(computer.address, name: computer.name).catchError((
          Object _,
        ) {
          // The repository keeps the chosen computer and shows its error.
        }),
      );
    }
    if (!mounted || session == null) return;
    final cached = host.catalog?.sessions
        .where((item) => item.id == session)
        .firstOrNull;
    unawaited(
      router.push(
        '/conversation/${Uri.encodeComponent(session)}',
        extra: cached,
      ),
    );
  }

  Future<void> _openLiveActivity(PushOpen open, int epoch) async {
    final host = ref.read(hostProvider);
    final account = ref.read(accountProvider);
    final accountGeneration = account.identityGeneration;
    bool current() =>
        mounted &&
        _liveActivityOpenEpoch == epoch &&
        account.identityGeneration == accountGeneration;
    try {
      await Future.wait([
        host.savedComputersReady,
        awaitPushAccountRestoration(account),
      ]);
    } on TimeoutException {
      return;
    }
    if (!current()) return;
    final login = await host.accountLogin?.call();
    if (!current() || login == null) return;
    final computer = host.saved.where((saved) {
      final origin = Uri.tryParse(saved.address);
      return saved.authorized &&
          saved.login == login &&
          origin != null &&
          HostRepository.isOfficialRelay(origin) &&
          origin.host == '${open.device}.control.remote.agentkib.com';
    }).firstOrNull;
    if (computer == null) return;

    try {
      if (host.current?.address != computer.address) {
        await host.connect(computer.address, name: computer.name);
      } else if (open.refreshInbox || open.sessionId != null) {
        await host.ensureConnected();
      }
    } catch (_) {
      // The inbox shows its own reconnect or pairing state.
      if (current() && host.current?.address == computer.address) {
        router.go('/inbox');
      }
      return;
    }
    if (!current() || host.current?.address != computer.address) return;
    router.go('/inbox');
    final session = host.catalog?.sessions
        .where((row) => row.id == open.sessionId && isSessionVisible(row))
        .firstOrNull;
    if (session == null ||
        !session.readable ||
        host.isSessionExcluded(session.id) ||
        host.access?.approved != true) {
      return;
    }
    if (open.focusInteraction) {
      final generation = host.generation;
      try {
        final live = await host.client?.live(session.id);
        if (live == null ||
            live.sessionId != session.id ||
            live.approvals.isEmpty && live.questions.isEmpty) {
          return;
        }
      } catch (_) {
        return;
      }
      if (!current() ||
          host.generation != generation ||
          host.access?.approved != true ||
          host.isSessionExcluded(session.id)) {
        return;
      }
    }
    unawaited(
      router.push(
        '/conversation/${Uri.encodeComponent(session.id)}'
        '${open.focusInteraction ? '?focus=interaction' : ''}',
        extra: session,
      ),
    );
  }

  void _syncActivityComputerCount(List<SavedHost> saved) {
    unawaited(
      MethodChannelPushPlatform().setLiveActivityComputerCount(
        saved.where((host) => host.authorized).length,
      ),
    );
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
    ref.listen(hostProvider.select((host) => host.saved), (_, next) {
      _syncActivityComputerCount(next);
    });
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
    final systemReduceTransparency = ref.watch(
      systemReduceTransparencyProvider,
    );
    final opaque = preferences.reduceTransparency || systemReduceTransparency;
    return MaterialApp.router(
      title: 'AgentKib',
      debugShowCheckedModeBanner: false,
      routerConfig: router,
      themeMode: preferences.theme,
      locale: preferences.locale,
      supportedLocales: Preferences.supportedLocales,
      localeListResolutionCallback: Preferences.resolveLocale,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      theme: buildAppTheme(Brightness.light, opaque: opaque),
      darkTheme: buildAppTheme(Brightness.dark, opaque: opaque),
      highContrastTheme: buildHighContrastAppTheme(Brightness.light),
      highContrastDarkTheme: buildHighContrastAppTheme(Brightness.dark),
      builder: (context, child) => NonNegativeViewInsets(
        child: LiquidGlassWindowGeometryScope(
          child: LiquidGlassAppearance(
            mode: preferences.theme,
            child: LiquidGlassTheme(
              data: LiquidGlassThemeData(
                // The native tab bar keeps its UIKit interaction but needs the
                // merged flag to put an opaque surface behind it.
                reduceTransparency:
                    opaque || MediaQuery.highContrastOf(context),
                reduceMotion:
                    preferences.reduceMotion ||
                    MediaQuery.disableAnimationsOf(context),
              ),
              child: AccountComputerNames(
                account: ref.read(accountProvider),
                child: child!,
              ),
            ),
          ),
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
    final regular = usesSidebar(context);
    final duo = DuoWindowLayout.of(context);
    final index = location.startsWith('/account')
        ? 2
        : location.startsWith('/sessions')
        ? 1
        : 0;
    // Approvals and questions on the current computer.
    final waiting = ref.watch(inboxProvider).count;
    final tabItems = [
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
    ];
    void selectTab(int value) =>
        context.go(['/inbox', '/sessions', '/account'][value]);
    // Search covers the current computer; without one the search page
    // says to choose a computer, so the button stays in place.
    final searchAction = LiquidGlassAction(
      id: 'tab-search',
      label: s.search,
      icon: Icons.search,
      sfSymbol: 'magnifyingglass',
      onPressed: () => context.push('/search'),
    );
    return Scaffold(
      extendBody: true,
      body: AppSplitView(
        sidebar: AppSidebar(location: location),
        verticalTabs: !regular && duo.hasVerticalBar
            ? DuoVerticalTabs(
                selectedIndex: index,
                items: tabItems,
                onSelected: selectTab,
                searchAction: searchAction,
              )
            : null,
        child: SafeArea(
          bottom: false,
          child: Center(
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: regular ? 720 : double.infinity,
              ),
              child: child,
            ),
          ),
        ),
      ),
      bottomNavigationBar:
          regular || usesAndroidNavigationRail(context) || duo.hasVerticalBar
          ? null
          : LiquidGlassTabBar(
              selectedIndex: index,
              onSelected: selectTab,
              items: tabItems,
              trailingAction: searchAction,
            ),
    );
  }
}
