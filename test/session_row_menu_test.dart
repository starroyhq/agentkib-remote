import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/conversations/catalog_screen.dart';
import 'package:agentkib_remote/core/strings.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:agentkib_remote/ui/session_row.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'support/fakes.dart';

/// 会话行菜单测试用的客户端：可配置管理 features 与下发结果，并记录调用，便于
/// 断言门控、乐观删除与「结果不确定不重发」（AC-8/9）。
class _MenuClient extends FakeHostClient {
  _MenuClient(
    super.connection, {
    required this.sessionJson,
    required this.featureSpec,
    this.outcome,
    this.pinOutcome,
  });

  final JsonMap sessionJson;
  final Map<String, Map<String, Object?>> featureSpec;

  /// null 表示接收成功；否则下发时抛出该异常。
  ApiException? outcome, pinOutcome;
  final pinCalls = <(String, bool)>[];
  int manageCalls = 0;
  String? lastAction, lastName;

  /// 删除成功后，host 的目录不再列出该会话（模拟后端已删除）。
  bool _deleted = false;

  @override
  Future<bool> setSessionPinned(String sessionId, bool pinned) async {
    pinCalls.add((sessionId, pinned));
    if (pinOutcome != null) throw pinOutcome!;
    sessionJson['pinned'] = pinned;
    return pinned;
  }

  @override
  Future<ConversationCatalog> catalog() async => ConversationCatalog.fromJson({
    'sessions': [if (!_deleted) sessionJson],
    'workspaces': [
      {'id': 'ws', 'name': 'Workspace'},
    ],
  });

  @override
  Future<Map<String, FeatureAvailability>> sessionManagementFeatures(
    String sessionId, {
    String agent = 'codex',
  }) async => {
    for (final entry in featureSpec.entries)
      entry.key: FeatureAvailability.fromJson(entry.value),
  };

  @override
  Future<ControlResult> runSessionManagement(
    String sessionId, {
    required String agent,
    required String action,
    String? name,
  }) async {
    manageCalls++;
    lastAction = action;
    lastName = name;
    if (outcome != null) throw outcome!;
    if (action == 'delete') _deleted = true;
    return ControlResult.fromJson({'accepted': true});
  }
}

Future<HostRepository> _mount(
  WidgetTester tester, {
  required JsonMap session,
  required Map<String, Map<String, Object?>> features,
  ApiException? outcome,
  ApiException? pinOutcome,
  bool organize = false,
  bool manage = true,
}) async {
  tester.view.physicalSize = const Size(800, 1400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final host = HostRepository(
    MemorySecrets(),
    clientFactory: (connection, _, _) =>
        _MenuClient(
            connection,
            sessionJson: session,
            featureSpec: features,
            outcome: outcome,
            pinOutcome: pinOutcome,
          )
          ..identity = Access.fromJson({
            ...approvedAccess().json,
            'device': {
              ...approvedAccess().device!.json,
              'organize': organize,
              'manage': manage,
            },
          }),
  );
  await host.connect('https://synthetic.example.test');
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
      overrides: [hostProvider.overrideWith((_) => host)],
      child: MaterialApp.router(
        routerConfig: router,
        theme: ThemeData.light(),
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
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
  return host;
}

JsonMap _session({
  String agent = 'codex',
  String title = 'Synthetic conversation',
  bool archived = false,
}) => {
  'id': 'S1',
  'title': title,
  'workspace_id': 'ws',
  'agent': agent,
  'availability': 'readable',
  'archived': archived,
};

Future<void> _openMenu(WidgetTester tester) async {
  await tester.tap(find.byKey(const ValueKey('session-menu:S1')));
  await tester.pumpAndSettle();
}

void main() {
  final en = lookupAppLocalizations(const Locale('en'));

  testWidgets('pinning follows the host on an agent without other actions', (
    tester,
  ) async {
    final host = await _mount(
      tester,
      session: {
        ..._session(agent: 'deepseek-harness'),
        'pinned': false,
        'pinningAvailable': true,
      },
      features: {},
      organize: true,
    );
    final client = host.client! as _MenuClient;
    const pinKey = ValueKey('session-menu-pin');
    await _openMenu(tester);
    expect(find.byKey(const ValueKey('session-menu-rename')), findsNothing);
    expect(find.text(en.pinSession), findsOneWidget);
    await tester.tap(find.byKey(pinKey));
    await tester.pumpAndSettle();
    expect(client.pinCalls, [('S1', true)]);
    expect(
      tester.widget<SessionRow>(find.byType(SessionRow)).pinnedLabel,
      en.pinnedSession,
    );
    await _openMenu(tester);
    expect(find.text(en.unpinSession), findsOneWidget);
    await tester.tap(find.byKey(pinKey));
    await tester.pumpAndSettle();
    expect(client.pinCalls, [('S1', true), ('S1', false)]);
    expect(
      tester.widget<SessionRow>(find.byType(SessionRow)).pinnedLabel,
      isNull,
    );
  });

  testWidgets(
    'pin is omitted when the host omits pinningAvailable (even if pinned is present)',
    (tester) async {
      final host = await _mount(
        tester,
        session: {..._session(), 'pinned': false},
        features: {
          'rename': {'available': true},
        },
        organize: true,
      );
      await tester.longPress(find.byKey(const ValueKey('session:S1')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('session-menu-rename')), findsOneWidget);
      expect(find.byKey(const ValueKey('session-menu-pin')), findsNothing);
      expect(find.text(en.pinSession), findsNothing);
      expect(find.text(en.unpinSession), findsNothing);
      expect((host.client! as _MenuClient).pinCalls, isEmpty);
    },
  );

  for (final (pinned, expectedLabel) in [
    (false, en.pinSession),
    (true, en.unpinSession),
  ]) {
    testWidgets(
      'pin stays visible and disabled when pinningAvailable is false (pinned=$pinned)',
      (tester) async {
        final host = await _mount(
          tester,
          session: {
            ..._session(),
            'pinned': pinned,
            'pinningAvailable': false,
          },
          features: {
            'rename': {'available': true},
          },
          organize: true,
        );
        await tester.longPress(find.byKey(const ValueKey('session:S1')));
        await tester.pumpAndSettle();
        final pin = find.byKey(const ValueKey('session-menu-pin'));
        expect(pin, findsOneWidget);
        expect(find.text(expectedLabel), findsOneWidget);
        expect(
          tester
              .widget<InkWell>(
                find.descendant(of: pin, matching: find.byType(InkWell)),
              )
              .onTap,
          isNull,
        );
        expect(
          tester
              .widget<Opacity>(
                find.descendant(of: pin, matching: find.byType(Opacity)),
              )
              .opacity,
          lessThan(1),
        );
        await tester.tap(pin);
        await tester.pumpAndSettle();
        expect((host.client! as _MenuClient).pinCalls, isEmpty);
      },
    );
  }

  testWidgets(
    'pin is enabled and clickable via long-press when pinningAvailable is true',
    (tester) async {
      final host = await _mount(
        tester,
        session: {
          ..._session(),
          'pinned': false,
          'pinningAvailable': true,
        },
        features: {
          'rename': {'available': true},
        },
        organize: true,
      );
      final client = host.client! as _MenuClient;
      await tester.longPress(find.byKey(const ValueKey('session:S1')));
      await tester.pumpAndSettle();
      final pin = find.byKey(const ValueKey('session-menu-pin'));
      expect(pin, findsOneWidget);
      expect(find.text(en.pinSession), findsOneWidget);
      expect(
        tester
            .widget<InkWell>(
              find.descendant(of: pin, matching: find.byType(InkWell)),
            )
            .onTap,
        isNotNull,
      );
      await tester.tap(pin);
      await tester.pumpAndSettle();
      expect(client.pinCalls, [('S1', true)]);
    },
  );

  testWidgets(
    'menu stays closed cleanly when no actions are offered and pinningAvailable is absent',
    (tester) async {
      final host = await _mount(
        tester,
        session: _session(agent: 'deepseek-harness'),
        features: {},
        organize: true,
      );
      await tester.longPress(find.byKey(const ValueKey('session:S1')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('session-menu-pin')), findsNothing);
      expect((host.client! as _MenuClient).pinCalls, isEmpty);
    },
  );

  testWidgets('pin remains disabled when organize was not granted', (
    tester,
  ) async {
    await _mount(
      tester,
      session: {..._session(), 'pinningAvailable': true},
      features: {},
    );
    await _openMenu(tester);
    final pin = find.byKey(const ValueKey('session-menu-pin'));
    expect(
      tester
          .widget<InkWell>(
            find.descendant(of: pin, matching: find.byType(InkWell)),
          )
          .onTap,
      isNull,
    );
  });

  testWidgets('an uncertain pin stays as last reported without replay', (
    tester,
  ) async {
    final host = await _mount(
      tester,
      session: {..._session(), 'pinned': false, 'pinningAvailable': true},
      features: {},
      organize: true,
      pinOutcome: const ApiException(
        'outcome_unknown',
        controlOutcome: 'unknown',
      ),
    );
    final client = host.client! as _MenuClient;
    await _openMenu(tester);
    await tester.tap(find.byKey(const ValueKey('session-menu-pin')));
    await tester.pumpAndSettle();
    expect(client.pinCalls, [('S1', true)]);
    expect(
      tester.widget<SessionRow>(find.byType(SessionRow)).pinnedLabel,
      isNull,
    );
    expect(find.byType(SnackBar), findsNothing);
    expect(find.text(en.uncertain), findsOneWidget);
    expect(find.text(en.retry), findsNothing);
  });

  testWidgets(
    'a retryable pin failure shows an in-place row error with retry and no SnackBar',
    (tester) async {
      final host = await _mount(
        tester,
        session: {..._session(), 'pinned': false, 'pinningAvailable': true},
        features: {},
        organize: true,
        pinOutcome: const ApiException('network_failed'),
      );
      final client = host.client! as _MenuClient;
      await _openMenu(tester);
      await tester.tap(find.byKey(const ValueKey('session-menu-pin')));
      await tester.pumpAndSettle();
      expect(find.byType(SnackBar), findsNothing);
      expect(find.text(en.retry), findsOneWidget);
      expect(client.pinCalls, [('S1', true)]);

      client.pinOutcome = null;
      await tester.tap(find.text(en.retry));
      await tester.pumpAndSettle();
      expect(client.pinCalls, [('S1', true), ('S1', true)]);
      expect(find.text(en.retry), findsNothing);
      expect(
        tester.widget<SessionRow>(find.byType(SessionRow)).pinnedLabel,
        en.pinnedSession,
      );
    },
  );

  testWidgets('a blocked delete stays visible and disabled in neutral grey', (
    tester,
  ) async {
    await _mount(
      tester,
      session: _session(),
      features: {
        'rename': {'available': true},
        'delete': {'available': false, 'reason': 'codex-owner-busy'},
      },
    );
    await _openMenu(tester);
    final delete = find.byKey(const ValueKey('session-menu-delete'));
    expect(
      tester
          .widget<InkWell>(
            find.descendant(of: delete, matching: find.byType(InkWell)),
          )
          .onTap,
      isNull,
    );
    final theme = Theme.of(tester.element(delete));
    final deleteTextStyle = tester.widget<DefaultTextStyle>(
      find
          .descendant(of: delete, matching: find.byType(DefaultTextStyle))
          .first,
    );
    expect(deleteTextStyle.style.color, isNot(theme.colorScheme.error));
    expect(deleteTextStyle.style.color, theme.colorScheme.onSurface);
    expect(
      tester
          .widget<Opacity>(
            find.descendant(of: delete, matching: find.byType(Opacity)),
          )
          .opacity,
      lessThan(1),
    );
    expect(find.text(en.deleteOwnerBusy), findsNothing);
  });

  for (final role in ['lead', 'worker']) {
    for (final (organize, manage) in [
      (true, false),
      (false, true),
      (true, true),
    ]) {
      testWidgets('$role delete with organize=$organize and manage=$manage', (
        tester,
      ) async {
        final host = await _mount(
          tester,
          session: {
            ..._session(agent: role == 'lead' ? 'claude-code' : 'codex'),
            'orchestration': {
              'role': role,
              if (role == 'worker') 'leadId': 'lead-1',
            },
          },
          // Model an older host that reports delete available without the
          // additional manage check.
          features: {
            'delete': {'available': true},
          },
          organize: organize,
          manage: manage,
        );
        await _openMenu(tester);
        final delete = find.byKey(const ValueKey('session-menu-delete'));
        final action = tester.widget<InkWell>(
          find.descendant(of: delete, matching: find.byType(InkWell)),
        );
        final theme = Theme.of(tester.element(delete));
        final text = tester.widget<DefaultTextStyle>(
          find
              .descendant(of: delete, matching: find.byType(DefaultTextStyle))
              .first,
        );
        final client = host.client! as _MenuClient;
        if (organize && manage) {
          expect(action.onTap, isNotNull);
          expect(text.style.color, theme.colorScheme.error);
          await tester.tap(delete);
          await tester.pumpAndSettle();
          await tester.tap(find.text(en.deleteConfirm));
          await tester.pumpAndSettle();
          expect(client.manageCalls, 1);
          expect(client.lastAction, 'delete');
        } else {
          expect(action.onTap, isNull);
          expect(text.style.color, theme.colorScheme.onSurface);
          await tester.tap(delete);
          await tester.pumpAndSettle();
          expect(find.text(en.deleteSessionTitle), findsNothing);
          expect(client.manageCalls, 0);
        }
      });
    }
  }

  group('delete confirmation consequences', () {
    final cases = <(String, JsonMap?, String?)>[
      (
        'workers and pending reports',
        {'role': 'lead', 'workers': 3, 'reports': 2},
        'This also stops it from being a Project Agent. 3 workers return to '
            'ordinary sessions (unstarted tasks are withdrawn), and 2 pending '
            'reports are discarded.',
      ),
      (
        'one worker',
        {'role': 'lead', 'workers': 1, 'reports': 0},
        'This also stops it from being a Project Agent. 1 worker returns to '
            'ordinary sessions (unstarted tasks are withdrawn).',
      ),
      (
        'one pending report',
        {'role': 'lead', 'workers': 0, 'reports': 1},
        'This also stops it from being a Project Agent, and 1 pending report '
            'is discarded.',
      ),
      (
        'empty lead',
        {'role': 'lead', 'workers': 0, 'reports': 0},
        'This also stops it from being a Project Agent.',
      ),
      (
        'omitted report count',
        {'role': 'lead', 'workers': 3},
        'This also stops it from being a Project Agent.',
      ),
      (
        'unverified report count',
        {
          'role': 'lead',
          'workers': 3,
          'reports': 2,
          'reportsUnavailable': true,
        },
        'This also stops it from being a Project Agent.',
      ),
      (
        'worker',
        {'role': 'worker', 'leadId': 'lead-1'},
        'It is also removed from its Project Agent.',
      ),
      ('ordinary session', null, null),
    ];
    for (final (label, role, consequence) in cases) {
      testWidgets(label, (tester) async {
        final host = await _mount(
          tester,
          session: {
            ..._session(agent: 'claude-code'),
            'orchestration': ?role,
          },
          features: {
            'delete': {'available': true},
          },
          organize: true,
        );
        await _openMenu(tester);
        await tester.tap(find.byKey(const ValueKey('session-menu-delete')));
        await tester.pumpAndSettle();

        expect(find.text(en.deleteSessionTitle), findsOneWidget);
        expect(find.text(en.deleteClaudeDetail), findsOneWidget);
        expect(
          consequence == null
              ? find.textContaining('Project Agent')
              : find.text(consequence),
          consequence == null ? findsNothing : findsOneWidget,
        );
        expect(find.text(en.deleteConfirm), findsOneWidget);
        await tester.tap(find.text(en.cancel));
        await tester.pumpAndSettle();
        expect((host.client! as _MenuClient).manageCalls, 0);
      });
    }
  });

  testWidgets('delete rechecks the current role before dispatch', (
    tester,
  ) async {
    final session = _session();
    final host = await _mount(
      tester,
      session: session,
      features: {
        'delete': {'available': true},
      },
      organize: true,
      manage: false,
    );
    final client = host.client! as _MenuClient;
    await _openMenu(tester);
    await tester.tap(find.byKey(const ValueKey('session-menu-delete')));
    await tester.pumpAndSettle();
    expect(find.text(en.deleteSessionTitle), findsOneWidget);

    session['orchestration'] = {'role': 'lead'};
    await host.refresh();
    await tester.pumpAndSettle();
    await tester.tap(find.text(en.deleteConfirm));
    await tester.pumpAndSettle();
    expect(client.manageCalls, 0);
    expect(find.byKey(const ValueKey('session:S1')), findsOneWidget);
  });

  testWidgets('a delete retry clears the row error after it becomes a lead', (
    tester,
  ) async {
    final session = _session();
    const failure = ApiException(
      'request_failed',
      controlOutcome: 'not-dispatched',
    );
    final host = await _mount(
      tester,
      session: session,
      features: {
        'delete': {'available': true},
      },
      outcome: failure,
      organize: true,
      manage: false,
    );
    final client = host.client! as _MenuClient;
    final delete = find.byKey(const ValueKey('session-menu-delete'));
    final retry = find.text(en.retry);
    final error = find.text(en.errorText(failure));

    await _openMenu(tester);
    await tester.tap(delete);
    await tester.pumpAndSettle();
    await tester.tap(find.text(en.deleteConfirm));
    await tester.pumpAndSettle();
    expect(client.manageCalls, 1);
    expect(error, findsOneWidget);
    expect(retry, findsOneWidget);

    session['orchestration'] = {'role': 'lead'};
    await host.refresh();
    await tester.pumpAndSettle();
    await tester.tap(retry);
    await tester.pumpAndSettle();
    expect(client.manageCalls, 1);
    expect(error, findsNothing);
    expect(retry, findsNothing);
    expect(find.byKey(const ValueKey('session:S1')), findsOneWidget);

    await _openMenu(tester);
    final action = tester.widget<InkWell>(
      find.descendant(of: delete, matching: find.byType(InkWell)),
    );
    expect(action.onTap, isNull);
  });

  testWidgets('an actionable delete stays destructive red in the menu', (
    tester,
  ) async {
    await _mount(
      tester,
      session: _session(),
      organize: true,
      manage: false,
      features: {
        'rename': {'available': true},
        'delete': {'available': true},
      },
    );
    await _openMenu(tester);
    final delete = find.byKey(const ValueKey('session-menu-delete'));
    expect(
      tester
          .widget<InkWell>(
            find.descendant(of: delete, matching: find.byType(InkWell)),
          )
          .onTap,
      isNotNull,
    );
    final theme = Theme.of(tester.element(delete));
    final deleteTextStyle = tester.widget<DefaultTextStyle>(
      find
          .descendant(of: delete, matching: find.byType(DefaultTextStyle))
          .first,
    );
    expect(deleteTextStyle.style.color, theme.colorScheme.error);
  });

  testWidgets('a Claude session without archive shows no archive item', (
    tester,
  ) async {
    await _mount(
      tester,
      session: _session(agent: 'claude-code'),
      features: {
        'rename': {'available': true},
        'delete': {'available': true},
      },
    );
    await _openMenu(tester);
    expect(find.byKey(const ValueKey('session-menu-rename')), findsOneWidget);
    expect(find.byKey(const ValueKey('session-menu-delete')), findsOneWidget);
    expect(find.byKey(const ValueKey('session-menu-archive')), findsNothing);
  });

  testWidgets('renaming opens an input and runs the rename action', (
    tester,
  ) async {
    final host = await _mount(
      tester,
      session: _session(title: 'Old name'),
      features: {
        'rename': {'available': true},
      },
    );
    final client = host.client! as _MenuClient;
    await _openMenu(tester);
    await tester.tap(find.byKey(const ValueKey('session-menu-rename')));
    await tester.pumpAndSettle();
    // 输入框以当前标题为初值（行标题与输入框各出现一次）。
    expect(find.text('Old name'), findsWidgets);
    await tester.enterText(find.byType(TextField).last, 'New name');
    await tester.pumpAndSettle();
    await tester.tap(find.text(en.confirm));
    await tester.pumpAndSettle();
    expect(client.manageCalls, 1);
    expect(client.lastAction, 'rename');
    expect(client.lastName, 'New name');
  });

  testWidgets('deleting confirms, drops the row and refreshes', (tester) async {
    final host = await _mount(
      tester,
      session: _session(),
      organize: true,
      features: {
        'delete': {'available': true},
      },
    );
    final client = host.client! as _MenuClient;
    await _openMenu(tester);
    await tester.tap(find.byKey(const ValueKey('session-menu-delete')));
    await tester.pumpAndSettle();
    // 删除前确认，确认文案是永久删除。
    expect(find.text(en.deleteSessionTitle), findsOneWidget);
    await tester.tap(find.text(en.deleteConfirm));
    await tester.pumpAndSettle();
    // 乐观围栏立即排除，刷新后后端也不再列出：行从列表消失。
    expect(client.manageCalls, 1);
    expect(find.byKey(const ValueKey('session:S1')), findsNothing);
  });

  testWidgets('an uncertain delete keeps the row and does not resend', (
    tester,
  ) async {
    final host = await _mount(
      tester,
      session: _session(),
      organize: true,
      features: {
        'delete': {'available': true},
      },
      outcome: const ApiException(
        'control_outcome_unconfirmed',
        controlOutcome: 'unknown',
      ),
    );
    final client = host.client! as _MenuClient;
    await _openMenu(tester);
    await tester.tap(find.byKey(const ValueKey('session-menu-delete')));
    await tester.pumpAndSettle();
    await tester.tap(find.text(en.deleteConfirm));
    await tester.pumpAndSettle();
    // 结果不确定：行不移除，绝不自动重发，只提示去核实。
    expect(client.manageCalls, 1);
    expect(host.isSessionExcluded('S1'), isFalse);
    expect(find.byKey(const ValueKey('session:S1')), findsOneWidget);
    expect(find.byType(SnackBar), findsNothing);
    expect(find.text(en.uncertain), findsOneWidget);
    expect(find.text(en.retry), findsNothing);
  });
}
