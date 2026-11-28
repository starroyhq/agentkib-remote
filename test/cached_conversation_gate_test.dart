import 'dart:async';
import 'dart:convert';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/account/account_repository.dart';
import 'package:agentkib_remote/conversations/conversation_screen.dart';
import 'package:agentkib_remote/conversations/conversation_status.dart';
import 'package:agentkib_remote/core/config.dart';
import 'package:agentkib_remote/core/preferences.dart';
import 'package:agentkib_remote/core/providers.dart';
import 'package:agentkib_remote/hosts/computer_details_screen.dart';
import 'package:agentkib_remote/hosts/computers_screen.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:agentkib_remote/inbox/inbox_screen.dart';
import 'package:agentkib_remote/main.dart';
import 'package:agentkib_remote/push/push_controller.dart';
import 'package:agentkib_remote/push/push_platform.dart';
import 'package:agentkib_remote/push/push_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'support/fakes.dart';

const _address = 'https://cached.example.test';
const _computerName = 'Synthetic computer';

SessionSummary _session({String title = 'Cached title', String? origin}) =>
    SessionSummary.fromJson({
      ...testSession().json,
      'title': title,
      'origin': ?origin,
    });

// The computer reports the row as not waiting, so the inbox leaves it alone
// and every read counted here comes from the route under test.
ConversationCatalog _catalog(SessionSummary? session) =>
    ConversationCatalog.fromJson({
      'sessions': [
        if (session != null) {...session.json, 'pendingInteraction': false},
      ],
      'workspaces': [
        {'id': 'workspace-test', 'name': 'Synthetic'},
      ],
    });

class _GateClient extends FakeHostClient {
  _GateClient(super.connection) {
    identity = null;
  }

  ConversationCatalog listing = _catalog(_session());
  Future<Access> Function()? authorization;

  /// 目录读取等它完成后才返回。
  Future<void>? catalogGate;
  bool offline = false;
  int connections = 0, accessReads = 0, catalogReads = 0;

  Future<Access> _readAccess() async {
    if (offline) throw const ApiException('network_unknown');
    return identity =
        await (authorization?.call() ??
            Future<Access>.value(identity ?? approvedAccess()));
  }

  @override
  Future<Access> connect() {
    ++connections;
    return _readAccess();
  }

  @override
  Future<Access> access() {
    ++accessReads;
    return _readAccess();
  }

  @override
  Future<ConversationCatalog> catalog() async {
    ++catalogReads;
    if (offline) throw const ApiException('network_unknown');
    if (catalogGate case final gate?) await gate;
    return listing;
  }
}

AppConfig _accountConfig() => AppConfig(
  apiOrigin: Uri.https('api.example.test'),
  accountOrigin: Uri.https('account.example.test'),
  clientId: 'agentkib-remote-ios',
);

AccountRepository _account(
  MemorySecrets store, {
  Future<http.Response> Function(http.Request)? respond,
}) => AccountRepository(
  config: _accountConfig(),
  store: store,
  client: MockClient(
    respond ?? (_) async => throw StateError('Unexpected account request'),
  ),
);

Future<void> _seed(MemorySecrets store) async {
  final connection = HostRepository.connection(_address);
  await SecureHostCredentials(store).write(
    connection.storageKey,
    HostCredentials(bearerToken: 'synthetic-cached-credential'),
  );
  final host = HostRepository(
    store,
    clientFactory: (connection, _, _) => _GateClient(connection),
  );
  try {
    await host.connect(_address, name: _computerName);
  } finally {
    host.dispose();
  }
}

Future<void> _pump(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  await tester.pump();
}

Future<GoRouter> _mount(
  WidgetTester tester,
  HostRepository host, {
  AccountRepository? account,
}) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });
  final secrets = host.store as MemorySecrets;
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        hostProvider.overrideWith((_) => host),
        accountProvider.overrideWith((_) => account ?? _account(secrets)),
        preferencesProvider.overrideWith(
          (_) => Preferences()
            ..locale = const Locale('en')
            ..reduceMotion = true
            ..reduceTransparency = true,
        ),
        secretStoreProvider.overrideWithValue(secrets),
      ],
      child: const AgentKibApp(),
    ),
  );
  await _pump(tester);
  return GoRouter.of(tester.element(find.byType(InboxScreen)));
}

Future<void> _open(
  WidgetTester tester,
  GoRouter router, {
  Object? extra,
}) async {
  router.go('/conversation/session-test', extra: extra ?? _session());
  await _pump(tester);
}

void _expectNoConversationReads(_GateClient client) {
  expect(client.eventReads, 0);
  expect(client.liveReads, 0);
  expect(client.sends, 0);
}

void main() {
  testWidgets(
    'an explicit online launch survives delayed catalog propagation and child navigation',
    (tester) async {
      late _GateClient client;
      final host = HostRepository(
        MemorySecrets(),
        clientFactory: (connection, _, _) =>
            client = _GateClient(connection)..listing = _catalog(null),
      );
      await host.connect(_address, name: _computerName);
      final router = await _mount(tester, host);
      await _open(
        tester,
        router,
        extra: ConversationLaunch(
          _session(),
          firstMessage: 'Explicit new turn',
        ),
      );
      final screen = tester.widget<ConversationScreen>(
        find.byType(ConversationScreen),
      );
      expect(screen.session.title, 'Cached title');
      expect(screen.firstMessage, 'Explicit new turn');
      client.ready();
      await _pump(tester);
      expect(client.sends, 1);

      unawaited(router.push<void>(ComputerDetailsScreen.path));
      await _pump(tester);
      router.pop();
      await _pump(tester);
      expect(find.byType(ConversationScreen), findsOneWidget);
      expect(client.eventReads, 1);
      expect(client.sends, 1);
      expect(tester.takeException(), isNull);
    },
  );

  for (final openWhileCached in [false, true]) {
    testWidgets(
      'cold cached selection waits for shared authorization and fresh metadata '
      '(opened ${openWhileCached ? 'after' : 'before'} access is confirmed)',
      (tester) async {
        final secrets = MemorySecrets();
        await _seed(secrets);
        final authorization = Completer<Access>();
        final fresh = Completer<void>();
        late _GateClient client;
        final host = HostRepository(
          secrets,
          clientFactory: (connection, _, _) => client = _GateClient(connection)
            ..authorization = (() => authorization.future)
            ..catalogGate = fresh.future
            ..listing = _catalog(_session(title: 'Current title')),
        );
        await host.initialize();
        final router = await _mount(tester, host);
        expect(host.hasCatalogSnapshot, isTrue);
        expect(host.catalogIsStale, isTrue);
        expect(host.catalog!.sessions.single.title, 'Cached title');
        // connect() 返回之前，收件箱照旧显示正在连接。
        expect(find.text('Connecting to Synthetic computer'), findsOneWidget);
        if (!openWhileCached) {
          await _open(tester, router);
          // Cached row enters the conversation view immediately instead of
          // showing a full-page computer connecting gate.
          expect(find.text('Cached title'), findsOneWidget);
          expect(find.text('Connecting to Synthetic computer'), findsNothing);
          expect(
            find.descendant(
              of: find.byKey(const ValueKey('conversation-status')),
              matching: find.text('Connecting'),
            ),
            findsOneWidget,
          );
          expect(
            find.byKey(const ValueKey('conversation-switch-computer')),
            findsNothing,
          );
          expect(find.byType(ConversationScreen), findsNothing);
          expect(client.connections, 1);
          _expectNoConversationReads(client);
        }

        authorization.complete(approvedAccess());
        await _pump(tester);
        // 同一 boot 和设备获批：缓存目录可用，新目录还在读。
        expect(host.catalogIsStale, isFalse);
        expect(host.catalogIsCached, isTrue);
        if (openWhileCached) {
          // 收件箱照常显示，电脑在线，不再是连接中的卡片。
          expect(find.text('· Online'), findsOneWidget);
          expect(find.text('Connecting to Synthetic computer'), findsNothing);
          expect(find.text('All caught up'), findsNothing);
          await _open(tester, router);
        }
        // 缓存行仍在会话壳内等待新目录，不切整页加载态。
        expect(find.text('Cached title'), findsOneWidget);
        expect(find.text('Loading conversation…'), findsNothing);
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('conversation-status')),
            matching: find.text('Connecting'),
          ),
          findsOneWidget,
        );
        expect(find.byType(ConversationScreen), findsNothing);
        _expectNoConversationReads(client);

        fresh.complete();
        await _pump(tester);
        final screen = tester.widget<ConversationScreen>(
          find.byType(ConversationScreen),
        );
        expect(screen.session.title, 'Current title');
        expect(host.catalogIsStale, isFalse);
        expect(host.catalogIsCached, isFalse);
        expect(client.connections, 1);
        expect(client.eventReads, 1);
        expect(client.sends, 0);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'offline cached selection creates no controller and retry uses fresh catalog',
    (tester) async {
      final secrets = MemorySecrets();
      await _seed(secrets);
      late _GateClient client;
      final host = HostRepository(
        secrets,
        clientFactory: (connection, _, _) =>
            client = _GateClient(connection)..offline = true,
      );
      await host.initialize();
      final router = await _mount(tester, host);
      expect(host.catalogIsStale, isTrue);
      expect(find.byType(SnackBar), findsNothing);
      await _open(
        tester,
        router,
        extra: ConversationLaunch(_session(), firstMessage: 'Do not replay'),
      );
      expect(find.text('Cached title'), findsOneWidget);
      expect(find.text('Synthetic computer is offline'), findsNothing);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('conversation-status')),
          matching: find.text('Offline'),
        ),
        findsOneWidget,
      );
      expect(find.byType(ConversationScreen), findsNothing);
      _expectNoConversationReads(client);
      expect(
        find.byKey(const ValueKey('conversation-switch-computer')),
        findsNothing,
      );
      // Draft typed while offline in the conversation view survives promotion.
      await tester.enterText(find.byType(TextField), 'Keep draft across connect');
      await tester.pump();

      client.offline = false;
      client.listing = _catalog(_session(title: 'Fresh retry title'));
      await tester.tap(
        find.byKey(const ValueKey('conversation-retry-connection')),
      );
      await _pump(tester);
      final screen = tester.widget<ConversationScreen>(
        find.byType(ConversationScreen),
      );
      expect(screen.session.title, 'Fresh retry title');
      expect(screen.firstMessage, isNull);
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        'Keep draft across connect',
      );
      client.ready();
      await _pump(tester);
      expect(client.sends, 0);
      expect(tester.takeException(), isNull);
    },
  );

  for (final origin in [null, 'auxiliary']) {
    testWidgets(
      'recovered cached row cannot open a missing or hidden session ($origin)',
      (tester) async {
        final secrets = MemorySecrets();
        await _seed(secrets);
        final authorization = Completer<Access>();
        late _GateClient client;
        final host = HostRepository(
          secrets,
          clientFactory: (connection, _, _) => client = _GateClient(connection)
            ..authorization = (() => authorization.future)
            ..listing = _catalog(
              origin == null ? null : _session(origin: origin),
            ),
        );
        await host.initialize();
        final router = await _mount(tester, host);
        await _open(tester, router);
        authorization.complete(approvedAccess());
        await _pump(tester);
        expect(router.routeInformationProvider.value.uri.path, '/sessions');
        expect(find.byType(ConversationScreen), findsNothing);
        _expectNoConversationReads(client);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'ended authorization offers authorization again without an offline error',
    (tester) async {
      final secrets = MemorySecrets();
      await _seed(secrets);
      final authorization = Completer<Access>();
      late _GateClient client;
      final host = HostRepository(
        secrets,
        clientFactory: (connection, _, _) =>
            client = _GateClient(connection)
              ..authorization = () => authorization.future,
      );
      await host.initialize();
      final router = await _mount(tester, host);
      await _open(tester, router);
      authorization.complete(Access.fromJson({'status': 'ended'}));
      await _pump(tester);
      expect(
        find.text('This computer needs authorization again'),
        findsOneWidget,
      );
      expect(find.text('Synthetic computer is offline'), findsNothing);
      expect(
        find.byKey(const ValueKey('conversation-retry-connection')),
        findsNothing,
      );
      _expectNoConversationReads(client);
      await tester.tap(find.byKey(const ValueKey('conversation-reauthorize')));
      await _pump(tester);
      expect(
        router.routeInformationProvider.value.uri.path,
        ComputersScreen.path,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'leaving the gate retires navigation while safe catalog recovery completes',
    (tester) async {
      final secrets = MemorySecrets();
      await _seed(secrets);
      final authorization = Completer<Access>();
      late _GateClient client;
      final host = HostRepository(
        secrets,
        clientFactory: (connection, _, _) =>
            client = _GateClient(connection)
              ..authorization = () => authorization.future,
      );
      await host.initialize();
      final router = await _mount(tester, host);
      await _open(tester, router);
      router.go('/sessions');
      await _pump(tester);
      authorization.complete(approvedAccess());
      await _pump(tester);
      expect(router.routeInformationProvider.value.uri.path, '/sessions');
      expect(host.catalogIsStale, isFalse);
      expect(client.closed, isFalse);
      expect(find.byType(ConversationScreen), findsNothing);
      _expectNoConversationReads(client);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'a pushed cached detail can return before its entrance animation completes',
    (tester) async {
      final secrets = MemorySecrets();
      await _seed(secrets);
      final authorization = Completer<Access>();
      late _GateClient client;
      final host = HostRepository(
        secrets,
        clientFactory: (connection, _, _) =>
            client = _GateClient(connection)
              ..authorization = () => authorization.future,
      );
      await host.initialize();
      final router = await _mount(tester, host);
      unawaited(
        router.push<void>('/conversation/session-test', extra: _session()),
      );
      await tester.pump();
      await tester.pump();
      router.pop();
      authorization.complete(approvedAccess());
      await _pump(tester);
      expect(router.routeInformationProvider.value.uri.path, '/inbox');
      expect(host.catalogIsStale, isFalse);
      expect(find.byType(ConversationScreen), findsNothing);
      _expectNoConversationReads(client);
      expect(tester.takeException(), isNull);
    },
  );

  for (final background in [false, true]) {
    testWidgets(
      'temporary lifecycle interruption preserves cached connection intent (background=$background)',
      (tester) async {
        final secrets = MemorySecrets();
        await _seed(secrets);
        final authorization = Completer<Access>();
        late _GateClient client;
        final host = HostRepository(
          secrets,
          clientFactory: (connection, _, _) =>
              client = _GateClient(connection)
                ..authorization = () => authorization.future,
        );
        await host.initialize();
        final router = await _mount(tester, host);
        await _open(tester, router);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        if (background) {
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.hidden,
          );
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.paused,
          );
        }
        authorization.complete(approvedAccess());
        await _pump(tester);
        expect(
          find.text(
            'Computer disconnected or changed. Return to the conversation list',
          ),
          findsNothing,
        );
        if (background) {
          expect(find.byType(ConversationScreen), findsNothing);
          _expectNoConversationReads(client);
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.hidden,
          );
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.inactive,
          );
        }
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await _pump(tester);
        expect(
          router.routeInformationProvider.value.uri.path,
          '/conversation/session-test',
        );
        expect(find.byType(ConversationScreen), findsOneWidget);
        expect(client.sends, 0);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'a late old-host connection cannot reopen its route extra on another host',
    (tester) async {
      final secrets = MemorySecrets();
      await _seed(secrets);
      final authorization = Completer<Access>();
      final clients = <_GateClient>[];
      final host = HostRepository(
        secrets,
        clientFactory: (connection, _, _) {
          final client = _GateClient(connection);
          if (clients.isEmpty) {
            client.authorization = () => authorization.future;
          }
          clients.add(client);
          return client;
        },
      );
      await host.initialize();
      final router = await _mount(tester, host);
      await _open(tester, router);
      final next = host.connect('https://second.example.test');
      await _pump(tester);
      await next;
      authorization.complete(approvedAccess());
      await _pump(tester);
      expect(host.current?.address, 'https://second.example.test');
      expect(find.byType(ConversationScreen), findsNothing);
      for (final client in clients) {
        _expectNoConversationReads(client);
      }
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('account invalidation retires an in-flight cached conversation', (
    tester,
  ) async {
    final secrets = MemorySecrets();
    await _seed(secrets);
    final authorization = Completer<Access>();
    late _GateClient client;
    final host = HostRepository(
      secrets,
      clientFactory: (connection, _, _) =>
          client = _GateClient(connection)
            ..authorization = () => authorization.future,
    );
    final account = _account(secrets);
    await host.initialize();
    final router = await _mount(tester, host, account: account);
    await _open(tester, router);
    await account.forgetLocalLogin();
    await _pump(tester);
    authorization.complete(approvedAccess());
    await _pump(tester);
    expect(host.current, isNull);
    expect(host.catalog, isNull);
    expect(find.byType(ConversationScreen), findsNothing);
    _expectNoConversationReads(client);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'restored account profile preserves startup host and catalog recovery',
    (tester) async {
      final secrets = MemorySecrets();
      await _seed(secrets);
      final tokens = {
        'accessToken': 'a' * 43,
        'refreshToken': 'r' * 43,
        'expiresIn': 600,
        'account': {
          'id': 'synthetic-account',
          'username': 'synthetic_user',
          'deviceCount': 0,
          'deviceLimit': 3,
          'totpEnabled': false,
        },
      };
      http.Response response() => http.Response(
        jsonEncode(tokens),
        200,
        headers: {'content-type': 'application/json'},
      );
      final seededAccount = _account(secrets, respond: (_) async => response());
      await seededAccount.login(
        username: 'synthetic_user',
        password: 'synthetic',
      );
      seededAccount.dispose();
      final accountResponse = Completer<http.Response>();
      final account = _account(
        secrets,
        respond: (request) => request.url.path == '/v1/auth/token'
            ? accountResponse.future
            : Future.value(
                http.Response(
                  jsonEncode(tokens['account']),
                  200,
                  headers: {'content-type': 'application/json'},
                ),
              ),
      );
      final restoringAccount = account.initialize();
      final authorization = Completer<Access>();
      late _GateClient client;
      final host = HostRepository(
        secrets,
        clientFactory: (connection, _, _) =>
            client = _GateClient(connection)
              ..authorization = () => authorization.future,
      );
      await host.initialize();
      final router = await _mount(tester, host, account: account);
      final generation = host.generation;
      await _open(tester, router);
      accountResponse.complete(response());
      await _pump(tester);
      await restoringAccount;
      expect(account.profile?.id, 'synthetic-account');
      expect(account.identityGeneration, 0);
      expect(host.generation, generation);
      expect(host.hasCatalogSnapshot, isTrue);
      expect(host.current?.address, _address);
      authorization.complete(approvedAccess());
      await _pump(tester);
      expect(find.byType(ConversationScreen), findsOneWidget);
      expect(client.sends, 0);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'first connection without any cached session row keeps the full-page connecting gate',
    (tester) async {
      final authorization = Completer<Access>();
      final host = HostRepository(
        MemorySecrets(),
        clientFactory: (connection, _, _) =>
            _GateClient(connection)..authorization = () => authorization.future,
      );
      unawaited(
        host.connect(_address, name: _computerName).catchError((Object _) {}),
      );
      final router = await _mount(tester, host);
      router.go('/conversation/unknown-session');
      await _pump(tester);
      expect(find.text('Connecting to Synthetic computer'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('conversation-connection-back')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('conversation-switch-computer')),
        findsOneWidget,
      );
      expect(find.byType(ConversationScreen), findsNothing);
      authorization.complete(approvedAccess());
      await _pump(tester);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'entered conversation stays in place through disconnect, background resume, and recovery',
    (tester) async {
      late _GateClient client;
      final host = HostRepository(
        MemorySecrets(),
        clientFactory: (connection, _, _) => client = _GateClient(connection)
          ..page = ConversationEventPage.fromJson({
            'events': [
              {
                'id': 'm1',
                'kind': 'agent-message',
                'content': 'Loaded transcript body stays visible',
                'turn_id': 't1',
              },
            ],
            'next_cursor': null,
          }),
      );
      await host.connect(_address, name: _computerName);
      final router = await _mount(tester, host);
      await _open(tester, router);
      client.ready();
      await _pump(tester);
      expect(find.byType(ConversationScreen), findsOneWidget);
      expect(find.text('Cached title'), findsOneWidget);
      expect(find.text('Loaded transcript body stays visible'), findsOneWidget);

      await tester.enterText(find.byType(TextField), 'Keep my unsent draft');
      await tester.pump();

      // Network drops: stay on ConversationScreen with concise Reconnecting
      // status in the status strip, never a full-page connecting gate.
      client.offline = true;
      client.updates.add(
        ConversationUpdate(
          state: ConversationState(
            sessionId: 'session-test',
            live: client.state,
            ready: false,
          ),
          connected: false,
          event: const HostEvent(type: 'disconnected'),
        ),
      );
      await tester.pump();
      await tester.pump(ConversationStatusStrip.settleDelay);
      await tester.pump();

      expect(find.byType(ConversationScreen), findsOneWidget);
      expect(find.text('Connecting to Synthetic computer'), findsNothing);
      expect(
        find.byKey(const ValueKey('conversation-switch-computer')),
        findsNothing,
      );
      expect(find.text('Cached title'), findsOneWidget);
      expect(find.text('Loaded transcript body stays visible'), findsOneWidget);
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        'Keep my unsent draft',
      );
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('conversation-status')),
          matching: find.text('Reconnecting'),
        ),
        findsOneWidget,
      );
      expect(
        tester
            .widget<LiquidGlassButton>(
              find.byKey(const ValueKey('composer-send')),
            )
            .onPressed,
        isNull,
      );

      // Background -> foreground resume also stays on the conversation page.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      client.offline = false;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await _pump(tester);
      client.ready();
      await _pump(tester);

      expect(find.byType(ConversationScreen), findsOneWidget);
      expect(find.text('Reconnecting'), findsNothing);
      expect(find.text('Loaded transcript body stays visible'), findsOneWidget);
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        'Keep my unsent draft',
      );
      expect(
        tester
            .widget<LiquidGlassButton>(
              find.byKey(const ValueKey('composer-send')),
            )
            .onPressed,
        isNotNull,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'push notification enters cached conversation in place and never tears down the same open session',
    (tester) async {
      final secrets = MemorySecrets();
      const relayAddress = 'https://dev-1.control.remote.agentkib.com';
      final seedConn = HostRepository.connection(relayAddress);
      await SecureHostCredentials(secrets).write(
        seedConn.storageKey,
        HostCredentials(bearerToken: 'synthetic-relay-credential'),
      );
      final seeder = HostRepository(
        secrets,
        clientFactory: (connection, _, _) => _GateClient(connection),
      );
      try {
        await seeder.connect(relayAddress, name: _computerName);
      } finally {
        seeder.dispose();
      }
      final authorization = Completer<Access>();
      late _GateClient client;
      final host = HostRepository(
        secrets,
        clientFactory: (connection, _, _) => client = _GateClient(connection)
          ..authorization = () => authorization.future,
      );
      await host.initialize();
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final pushPlatform = _FakePushPlatform();
      final push = PushController(
        platform: pushPlatform,
        preferences: Preferences(),
        apiOrigin: Uri.https('api.example.test'),
        accountId: () => null,
        register: (_) async => 'reg-1',
        unregister: () async {},
        computer: () => null,
      );
      addTearDown(pushPlatform.dispose);
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      });
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            hostProvider.overrideWith((_) => host),
            accountProvider.overrideWith((_) => _account(secrets)),
            pushProvider.overrideWith((_) => push),
            preferencesProvider.overrideWith(
              (_) => Preferences()
                ..locale = const Locale('en')
                ..reduceMotion = true
                ..reduceTransparency = true,
            ),
            secretStoreProvider.overrideWithValue(secrets),
          ],
          child: const AgentKibApp(),
        ),
      );
      await _pump(tester);

      // Opening from a notification while connecting with a cached catalog row
      // lands directly in the conversation shell, never a full-page gate.
      pushPlatform.emitOpen(
        const PushOpen(device: 'dev-1', sessionId: 'session-test'),
      );
      await _pump(tester);
      // Let the pushed conversation route finish its transition so InboxScreen
      // moves offstage.
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump();
      expect(find.byType(InboxScreen), findsNothing);
      expect(find.text('Cached title'), findsOneWidget);
      expect(find.text('Connecting to Synthetic computer'), findsNothing);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('conversation-status')),
          matching: find.text('Connecting'),
        ),
        findsOneWidget,
      );

      authorization.complete(approvedAccess());
      await _pump(tester);
      client.ready();
      await _pump(tester);
      expect(find.byType(ConversationScreen), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'Draft kept on push');
      await tester.pump();

      // Another notification for the same active session stays in place.
      pushPlatform.emitOpen(
        const PushOpen(device: 'dev-1', sessionId: 'session-test'),
      );
      await _pump(tester);
      expect(find.byType(ConversationScreen), findsOneWidget);
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        'Draft kept on push',
      );
      expect(tester.takeException(), isNull);
    },
  );
}

class _FakePushPlatform implements PushPlatform {
  final _events = StreamController<PushEvent>.broadcast();
  void emitOpen(PushOpen open) => _events.add(PushOpened(open));
  void dispose() => unawaited(_events.close());

  @override
  Stream<PushEvent> get events => _events.stream;
  @override
  Future<PushDeviceState?> state() async => const PushDeviceState(
    permission: 'granted',
    environment: 'production',
    bundleId: 'ai.agentkib.remote',
    publicKey: 'B6N8vBQgk8i3VdwbEOhstCY3StFqqFPtC9_AsrhtHHw',
    reportKey: 'r',
    alertToken: 'aa',
    activityStartToken: 'bb',
    liveActivitiesSupported: false,
    liveActivitiesEnabled: false,
  );
  @override
  Future<bool> requestPermission() async => false;
  @override
  Future<void> configureReporter({
    required Uri apiOrigin,
    required String registration,
  }) async {}
  @override
  Future<void> signedOut() async {}
  @override
  Future<PushOpen?> takeOpen() async => null;
  @override
  Future<PushApprovalAction?> takeApproval() async => null;
  @override
  Future<void> finishApproval(String deliveryId, {required bool open}) async {}
  @override
  Future<void> setVisible({String? device, String? sessionId}) async {}
}
