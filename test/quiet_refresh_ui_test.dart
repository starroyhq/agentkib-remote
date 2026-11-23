import 'dart:async';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/account/account_repository.dart';
import 'package:agentkib_remote/core/config.dart';
import 'package:agentkib_remote/core/providers.dart';
import 'package:agentkib_remote/core/strings.dart';
import 'package:agentkib_remote/hosts/computer_switcher_sheet.dart';
import 'package:agentkib_remote/hosts/computers_screen.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:agentkib_remote/inbox/inbox_controller.dart';
import 'package:agentkib_remote/inbox/inbox_screen.dart';
import 'package:agentkib_remote/ui/app_theme.dart';
import 'package:agentkib_remote/ui/common.dart';
import 'package:agentkib_remote/ui/computer_row.dart';
import 'package:agentkib_remote/ui/computer_switcher.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'support/fakes.dart';

class _RefreshClient extends FakeHostClient {
  _RefreshClient(super.connection);

  Completer<Access>? accessGate;
  Completer<ConversationCatalog>? catalogGate;
  ConversationCatalog? catalogOverride;
  final routes = StreamController<ConnectionRouteState>.broadcast(sync: true);
  ConnectionRouteState currentRoute = ConnectionRouteState.public;

  @override
  ConnectionRouteState get routeState => currentRoute;
  @override
  Stream<ConnectionRouteState> get routeChanges => routes.stream;

  void changeRoute(ConnectionRouteState value) {
    currentRoute = value;
    routes.add(value);
  }

  @override
  Future<Access> access() async =>
      accessGate == null ? identity! : await accessGate!.future;

  @override
  Future<ConversationCatalog> catalog() async {
    if (catalogGate case final gate?) return gate.future;
    return catalogOverride ??
        ConversationCatalog.fromJson({
          'sessions': [
            {
              ...testSession().json,
              'title': 'Approve the build',
              'pendingInteraction': true,
            },
            {
              ...testSession().json,
              'id': 'running-session',
              'title': 'Running conversation',
              'pendingInteraction': false,
              'continuation': {'status': 'running'},
            },
          ],
          'workspaces': [
            {'id': 'workspace-test', 'name': 'Synthetic'},
          ],
        });
  }

  @override
  Future<LiveState> live(String sessionId) async => LiveState.fromJson({
    ...idleLive().json,
    'sessionId': sessionId,
    'approvals': [
      {
        'requestId': 'approval-test',
        'turnId': 'turn-test',
        'method': 'item/commandExecution/requestApproval',
        'supported': true,
        'toolName': 'exec_command',
        'command': 'flutter build ios',
        'availableDecisions': ['accept', 'decline'],
      },
    ],
  });

  @override
  void close() {
    if (closed) return;
    routes.close();
    super.close();
  }
}

Future<void> _mount(
  WidgetTester tester,
  HostRepository host, {
  String page = InboxScreen.path,
  bool settle = true,
}) async {
  tester.view.physicalSize = const Size(800, 1400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final router = GoRouter(
    initialLocation: page,
    routes: [
      GoRoute(
        path: InboxScreen.path,
        builder: (_, _) => const Scaffold(body: InboxScreen()),
      ),
      GoRoute(
        path: ComputersScreen.path,
        builder: (_, _) => const ComputersScreen(),
      ),
    ],
  );
  addTearDown(router.dispose);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        hostProvider.overrideWith((_) => host),
        accountProvider.overrideWith(
          (_) => AccountRepository(
            config: AppConfig.environment(),
            store: MemorySecrets(),
          ),
        ),
      ],
      child: MaterialApp.router(
        routerConfig: router,
        locale: const Locale('en'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        theme: buildAppTheme(Brightness.light),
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
  if (settle) {
    await tester.pumpAndSettle();
  } else {
    await tester.pump();
  }
  addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
}

Future<({HostRepository host, _RefreshClient client})> _connected(
  WidgetTester tester, {
  String page = InboxScreen.path,
  ConversationCatalog? catalog,
}) async {
  late _RefreshClient client;
  final host = HostRepository(
    MemorySecrets(),
    clientFactory: (connection, _, _) =>
        client = _RefreshClient(connection)..catalogOverride = catalog,
  );
  await host.connect('https://synthetic.example.test', name: 'Studio');
  await _mount(tester, host, page: page);
  return (host: host, client: client);
}

void _expectQuiet(WidgetTester tester) {
  expect(find.byType(LinearProgressIndicator), findsNothing);
  // Reduced-motion running badges use a fixed ring; only an indeterminate
  // progress indicator would mean the page switched back to loading.
  expect(
    find.byWidgetPredicate(
      (widget) => widget is CircularProgressIndicator && widget.value == null,
    ),
    findsNothing,
  );
  expect(find.byType(ErrorNotice), findsNothing);
  expect(find.byType(SnackBar), findsNothing);
  expect(find.byKey(const ValueKey('computer-retry')), findsNothing);
  expect(tester.takeException(), isNull);
}

void main() {
  testWidgets('background refresh keeps inbox content and layout stable', (
    tester,
  ) async {
    final (:host, :client) = await _connected(tester);
    // The card under Needs you; In progress lists the conversation too.
    final item = find.text('Approve the build').first;
    final running = find.text('Running conversation');
    expect(item, findsOneWidget);
    expect(running, findsOneWidget);
    final itemPosition = tester.getTopLeft(item);
    final runningPosition = tester.getTopLeft(running);
    final inbox = ProviderScope.containerOf(
      tester.element(find.byType(InboxScreen)),
    ).read(inboxProvider);
    final followed = inbox.sessions.single;

    final gate = client.accessGate = Completer<Access>();
    final refresh = host.refresh(background: true);
    await tester.pump();
    expect(tester.getTopLeft(item), itemPosition);
    expect(tester.getTopLeft(running), runningPosition);
    expect(inbox.sessions.single, same(followed));
    expect(
      tester.widget<ComputerSwitcher>(find.byType(ComputerSwitcher)).connection,
      ComputerConnection.online,
    );
    _expectQuiet(tester);

    gate.complete(approvedAccess());
    await refresh;
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(item), itemPosition);
    expect(tester.getTopLeft(running), runningPosition);
    _expectQuiet(tester);
  });

  testWidgets('one failed background refresh keeps inbox online and readable', (
    tester,
  ) async {
    final (:host, :client) = await _connected(tester);
    // The card under Needs you; In progress lists the conversation too.
    final item = find.text('Approve the build').first;
    final position = tester.getTopLeft(item);
    final gate = client.accessGate = Completer<Access>();
    final refresh = host.refresh(background: true).catchError((Object _) {});
    await tester.pump();
    gate.completeError(const ApiException('network_unknown'));
    await refresh;
    await tester.pumpAndSettle();

    expect(tester.getTopLeft(item), position);
    expect(find.text('Running conversation'), findsOneWidget);
    expect(
      tester.widget<ComputerSwitcher>(find.byType(ComputerSwitcher)).connection,
      ComputerConnection.online,
    );
    _expectQuiet(tester);
  });

  testWidgets(
    'empty inbox waits for fresh confirmation after a failed refresh',
    (tester) async {
      final empty = ConversationCatalog.fromJson({'sessions': []});
      final (:host, :client) = await _connected(tester, catalog: empty);
      final allClear = find.byKey(const ValueKey('inbox-all-clear'));
      expect(allClear, findsNothing);
      expect(find.byKey(const ValueKey('inbox-status')), findsOneWidget);
      expect(find.byKey(const ValueKey('review-unsupported')), findsOneWidget);
      final accessGate = client.accessGate = Completer<Access>();
      final failedRefresh = host
          .refresh(background: true)
          .catchError((Object _) {});
      accessGate.completeError(const ApiException('network_unknown'));
      await failedRefresh;
      await tester.pumpAndSettle();
      expect(allClear, findsNothing);
      expect(
        find.byKey(const ValueKey('inbox-check-unconfirmed')),
        findsOneWidget,
      );
      _expectQuiet(tester);

      client.accessGate = null;
      final catalogGate = client.catalogGate = Completer<ConversationCatalog>();
      final recovery = host.refresh(background: true);
      await tester.pump();
      // Access has recovered, but the replacement catalog has not arrived.
      expect(host.catalogIsCached, isTrue);
      expect(allClear, findsNothing);
      expect(
        find.byKey(const ValueKey('inbox-check-unconfirmed')),
        findsOneWidget,
      );
      _expectQuiet(tester);

      catalogGate.complete(empty);
      await recovery;
      await tester.pumpAndSettle();
      expect(allClear, findsNothing);
      expect(find.byKey(const ValueKey('inbox-status')), findsOneWidget);
      expect(find.byKey(const ValueKey('review-unsupported')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('inbox-check-unconfirmed')),
        findsNothing,
      );
      _expectQuiet(tester);
    },
  );

  testWidgets('background refresh does not move or interrupt computers page', (
    tester,
  ) async {
    final (:host, :client) = await _connected(
      tester,
      page: ComputersScreen.path,
    );
    final row = find.byKey(const ValueKey('current-computer'));
    final position = tester.getTopLeft(row);
    final gate = client.accessGate = Completer<Access>();
    final refresh = host.refresh(background: true).catchError((Object _) {});
    await tester.pump();
    expect(tester.getTopLeft(row), position);
    expect(tester.widget<ComputerRow>(row).state, 'Online');
    _expectQuiet(tester);

    gate.completeError(const ApiException('network_unknown'));
    await refresh;
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(row), position);
    expect(tester.widget<ComputerRow>(row).state, 'Online');
    _expectQuiet(tester);
  });

  testWidgets('brief route recovery retains inbox cards and running rows', (
    tester,
  ) async {
    final (:host, :client) = await _connected(tester);
    // The card under Needs you; In progress lists the conversation too.
    final item = find.text('Approve the build').first;
    final running = find.text('Running conversation');
    final position = tester.getTopLeft(running);
    client.changeRoute(ConnectionRouteState.recovering);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(item, findsOneWidget);
    expect(tester.getTopLeft(running), position);
    expect(computerConnection(host), ComputerConnection.online);
    _expectQuiet(tester);

    client.changeRoute(ConnectionRouteState.public);
    await tester.pumpAndSettle();
    expect(item, findsOneWidget);
    expect(tester.getTopLeft(running), position);
    _expectQuiet(tester);
  });

  testWidgets('route recovery feedback waits for a sustained interruption', (
    tester,
  ) async {
    final (:host, :client) = await _connected(
      tester,
      page: ComputersScreen.path,
    );
    final row = find.byKey(const ValueKey('current-computer'));
    final position = tester.getTopLeft(row);
    expect(find.text('Public relay'), findsOneWidget);

    client.changeRoute(ConnectionRouteState.recovering);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Public relay'), findsOneWidget);
    expect(find.text('Restoring connection'), findsNothing);
    expect(tester.widget<ComputerRow>(row).state, 'Online');
    expect(tester.getTopLeft(row), position);
    _expectQuiet(tester);

    client.changeRoute(ConnectionRouteState.public);
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Restoring connection'), findsNothing);

    client.changeRoute(ConnectionRouteState.recovering);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1100));
    expect(host.showConnectionRecovery, isTrue);
    expect(find.text('Restoring connection'), findsOneWidget);
    expect(tester.widget<ComputerRow>(row).state, 'Connecting');
    expect(tester.getTopLeft(row), position);
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(find.byKey(const ValueKey('computer-retry')), findsNothing);

    client.changeRoute(ConnectionRouteState.public);
    await tester.pumpAndSettle();
    _expectQuiet(tester);
  });

  testWidgets('pull to refresh retains visible foreground feedback', (
    tester,
  ) async {
    final (:host, :client) = await _connected(tester);
    final gate = client.accessGate = Completer<Access>();
    await tester.drag(find.byType(ListView), const Offset(0, 400));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(host.busy, isTrue);
    // The pull-to-refresh spinner is the feedback; the inbox has no bar.
    expect(find.byType(RefreshProgressIndicator), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(find.text('Approve the build'), findsWidgets);

    gate.complete(approvedAccess());
    await tester.pumpAndSettle();
    _expectQuiet(tester);
  });

  testWidgets('first connection still displays loading until content arrives', (
    tester,
  ) async {
    final gate = Completer<Access>();
    final host = HostRepository(
      MemorySecrets(),
      clientFactory: (connection, _, _) =>
          _RefreshClient(connection)..onConnect = () => gate.future,
    );
    final connecting = host.connect(
      'https://synthetic.example.test',
      name: 'Studio',
    );
    await _mount(tester, host, settle: false);
    // The inbox shows no progress bar while the first connection loads.
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(find.text('Approve the build'), findsNothing);
    expect(find.byKey(const ValueKey('inbox-all-clear')), findsNothing);

    gate.complete(approvedAccess());
    await connecting;
    await tester.pumpAndSettle();
    expect(find.text('Approve the build'), findsWidgets);
    _expectQuiet(tester);
  });

  testWidgets(
    'confirmed revocation replaces content during an active refresh',
    (tester) async {
      final (:host, :client) = await _connected(tester);
      final gate = client.accessGate = Completer<Access>();
      final refresh = host.refresh();
      await tester.pump();
      client.identity = Access.fromJson({'status': 'ended'});
      host.synchronizeAccess();
      await tester.pump();

      expect(find.text('Approve the build'), findsNothing);
      expect(find.text('Running conversation'), findsNothing);
      expect(find.byKey(const ValueKey('computer-revoked')), findsOneWidget);
      expect(
        tester
            .widget<ComputerSwitcher>(find.byType(ComputerSwitcher))
            .connection,
        ComputerConnection.revoked,
      );
      gate.complete(client.identity!);
      await refresh;
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );
}
