import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/conversations/catalog_screen.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:agentkib_remote/ui/chrome.dart';
import 'package:agentkib_remote/core/strings.dart';
import 'package:agentkib_remote/ui/agent_identity.dart';
import 'package:agentkib_remote/ui/session_row.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'support/fakes.dart';

class _CatalogClient extends FakeHostClient {
  _CatalogClient(super.connection, this.sessions, this.coverage);

  final List<JsonMap> sessions;
  JsonMap coverage;

  @override
  Future<ConversationCatalog> catalog() async => ConversationCatalog.fromJson({
    ...coverage,
    'sessions': sessions,
    'workspaces': [
      {'id': 'public', 'name': 'Public workspace'},
      {'id': 'internal', 'name': 'Internal workspace'},
    ],
  });
}

JsonMap _session(
  String title, {
  String? origin,
  String workspace = 'public',
  String agent = 'codex',
  bool archived = false,
  bool pending = false,
}) => {
  'id': title,
  'title': title,
  'workspace_id': workspace,
  'agent': agent,
  'availability': 'readable',
  'origin': ?origin,
  'archived': archived,
  'pendingInteraction': pending,
};

Future<HostRepository> _mount(
  WidgetTester tester,
  List<JsonMap> sessions, {
  JsonMap? providers,
  JsonMap coverage = const {},
}) async {
  tester.view.physicalSize = const Size(800, 1400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final host = HostRepository(
    MemorySecrets(),
    clientFactory: (connection, _, _) =>
        _CatalogClient(connection, sessions, coverage)
          ..identity = Access.fromJson({
            ...approvedAccess().json,
            'disabledSessionProviders': ?providers,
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

Future<void> _openAgents(WidgetTester tester) async {
  await tester.tap(find.byKey(const ValueKey('catalog-agent')));
  await tester.pumpAndSettle();
}

/// Switches between the conversations and the archived ones; [label] names
/// the list to show and must differ from the one shown.
Future<void> _segment(WidgetTester tester, String label) async {
  final title = find.descendant(
    of: find.byType(AppLargeTitle),
    matching: find.text('Archived'),
  );
  expect(title, label == 'Archived' ? findsNothing : findsOneWidget);
  await tester.tap(
    find.descendant(
      of: find.byKey(const ValueKey('catalog-archive')),
      matching: find.text(label),
    ),
  );
  await tester.pumpAndSettle();
  expect(title, label == 'Archived' ? findsOneWidget : findsNothing);
}

void main() {
  final onboarding = lookupAppLocalizations(const Locale('en'));

  const scanScope = {
    'workspaceId': 'public',
    'agent': 'codex',
    'progressOnly': true,
  };
  const scan = {
    'complete': false,
    'incompleteSources': [scanScope],
  };
  final sourceNotice = find.byKey(const ValueKey('catalog-source-issues'));

  testWidgets('scan-only coverage leaves a usable directory in place', (
    tester,
  ) async {
    final host = await _mount(tester, [_session('Existing conversation')]);
    final client = host.client! as _CatalogClient;
    Future<void> refresh(JsonMap coverage) async {
      client.coverage = coverage;
      await host.refresh();
      await tester.pumpAndSettle();
    }

    await refresh(scan);
    expect(find.text('Existing conversation'), findsOneWidget);
    expect(sourceNotice, findsNothing);
    await refresh({
      ...scan,
      'incompleteSources': [
        scanScope,
        {'workspaceId': 'internal', 'agent': 'devin'},
      ],
      'sourceIssues': [
        {
          'workspaceId': 'internal',
          'agent': 'devin',
          'reasons': ['devin-source-busy'],
        },
      ],
    });
    expect(sourceNotice, findsNothing);
    await refresh({'complete': false});
    expect(sourceNotice, findsOneWidget);
    await refresh({
      'complete': false,
      'incompleteSources': [
        {'workspaceId': 'public', 'agent': 'codex'},
      ],
    });
    expect(sourceNotice, findsOneWidget);
    await refresh({'complete': true});
    expect(sourceNotice, findsNothing);
  });

  for (final hasRows in [false, true]) {
    testWidgets(
      'an unscoped partial directory can retry ${hasRows ? 'with' : 'without'} rows',
      (tester) async {
        const title = 'Existing conversation';
        final host = await _mount(
          tester,
          [if (hasRows) _session(title)],
          coverage: const {'complete': false, 'incompleteSources': []},
        );
        expect(sourceNotice, findsOneWidget);
        expect(
          find.text('Some conversations could not be read'),
          findsOneWidget,
        );
        expect(find.text(title), hasRows ? findsOneWidget : findsNothing);
        final retry = find
            .descendant(of: sourceNotice, matching: find.text('Retry'))
            .hitTestable();
        expect(retry, findsOneWidget);

        (host.client! as _CatalogClient).coverage = const {
          'complete': true,
          'incompleteSources': [],
        };
        await tester.tap(retry);
        await tester.pumpAndSettle();
        expect(host.catalog?.complete, isTrue);
        expect(sourceNotice, findsNothing);
        expect(find.text(title), hasRows ? findsOneWidget : findsNothing);
      },
    );
  }

  testWidgets('an AGY issue stays in its filter even when AGY has no rows', (
    tester,
  ) async {
    final host = await _mount(
      tester,
      [_session('Current Codex conversation')],
      providers: {'devin': 'session-unavailable'},
      coverage: const {
        'complete': false,
        'incompleteSources': [
          {'workspaceId': 'public', 'agent': 'antigravity'},
        ],
        'sourceIssues': [
          {
            'workspaceId': 'public',
            'agent': 'antigravity',
            'reasons': ['antigravity-acp-list'],
          },
        ],
      },
    );
    final agyNotice = find.byKey(
      const ValueKey('catalog-source-issue:antigravity'),
    );
    final status = find.text('Conversation source temporarily unavailable');

    expect(sourceNotice, findsNothing);
    expect(status, findsNothing);
    expect(find.text('Current Codex conversation'), findsOneWidget);
    final client = host.client! as _CatalogClient;
    client.coverage = {...client.coverage, 'incompleteSources': []};
    await host.refresh();
    await tester.pumpAndSettle();
    expect(sourceNotice, findsNothing);

    await _openAgents(tester);
    expect(status, findsOneWidget);
    expect(find.text('Antigravity'), findsOneWidget);
    await tester.tap(find.text('Codex').last);
    await tester.pumpAndSettle();
    expect(status, findsNothing);
    expect(find.text('Current Codex conversation'), findsOneWidget);

    await _openAgents(tester);
    await tester.tap(find.text('Antigravity').last);
    await tester.pumpAndSettle();
    expect(sourceNotice, findsNothing);
    expect(agyNotice, findsOneWidget);
    expect(status, findsOneWidget);

    client.coverage = const {'complete': true, 'incompleteSources': []};
    await tester.tap(
      find.descendant(of: agyNotice, matching: find.text('Retry')),
    );
    await tester.pumpAndSettle();
    expect(agyNotice, findsNothing);
    expect(host.catalog?.complete, true);
    await _openAgents(tester);
    await tester.tap(find.text('All agents').last);
    await tester.pumpAndSettle();
    expect(find.text('Current Codex conversation'), findsOneWidget);
  });

  testWidgets(
    'attribution matches workspace and agent, keeping mixed notices',
    (tester) async {
      final host = await _mount(
        tester,
        [_session('Current conversation')],
        coverage: const {
          'complete': false,
          'incompleteSources': [
            {'workspaceId': 'public', 'agent': 'devin'},
            {'workspaceId': 'internal', 'agent': 'devin'},
          ],
          'sourceIssues': [
            {
              'workspaceId': 'internal',
              'agent': 'devin',
              'reasons': ['devin-source-busy'],
            },
          ],
        },
      );
      final devinNotice = find.byKey(
        const ValueKey('catalog-source-issue:devin'),
      );
      expect(sourceNotice, findsOneWidget);
      expect(find.text('Some conversations could not be read'), findsOneWidget);
      expect(find.text('Devin conversation source busy'), findsNothing);

      await _openAgents(tester);
      await tester.tap(find.text('Devin').last);
      await tester.pumpAndSettle();
      expect(sourceNotice, findsOneWidget);
      expect(devinNotice, findsOneWidget);
      expect(find.text('Devin conversation source busy'), findsOneWidget);

      final client = host.client! as _CatalogClient;
      final issues = client.coverage['sourceIssues'];
      client.coverage = {'complete': false, 'sourceIssues': issues};
      await host.refresh();
      await tester.pumpAndSettle();
      expect(sourceNotice, findsOneWidget);
      expect(devinNotice, findsOneWidget);

      client.coverage = {
        'complete': true,
        'incompleteSources': [],
        'sourceIssues': issues,
      };
      await host.refresh();
      await tester.pumpAndSettle();
      expect(sourceNotice, findsNothing);
      expect(devinNotice, findsOneWidget);
    },
  );

  testWidgets('an initially partial empty directory still shows its notice', (
    tester,
  ) async {
    final host = await _mount(tester, [], coverage: scan);
    expect(sourceNotice, findsOneWidget);

    final client = host.client! as _CatalogClient;
    client.sessions.add(_session('Auxiliary', origin: 'auxiliary'));
    await host.refresh();
    await tester.pumpAndSettle();
    expect(sourceNotice, findsOneWidget);

    client.sessions.clear();
    client.coverage = {'complete': true};
    await host.refresh();
    await tester.pumpAndSettle();
    expect(sourceNotice, findsNothing);

    client.coverage = scan;
    await host.refresh();
    await tester.pumpAndSettle();
    expect(sourceNotice, findsNothing);
  });

  testWidgets('a disabled Agent clears the open filter and disappears', (
    tester,
  ) async {
    final host = await _mount(
      tester,
      [
        _session('Antigravity history', agent: 'antigravity'),
        _session('Devin draft', agent: 'devin'),
        _session('Codex draft'),
      ],
      providers: {'antigravity': 'antigravity-acp-disabled'},
    );
    await _openAgents(tester);
    await tester.tap(find.text('Devin').last);
    await tester.pumpAndSettle();
    expect(find.text('Devin draft'), findsOneWidget);
    expect(find.text('Codex draft'), findsNothing);

    final client = host.client! as _CatalogClient;
    client.identity = Access.fromJson({
      ...approvedAccess().json,
      'disabledSessionProviders': {
        'antigravity': 'antigravity-acp-disabled',
        'devin': 'session-unavailable',
      },
    });
    host.synchronizeAccess();
    await tester.pumpAndSettle();

    expect(find.text('Devin draft'), findsNothing);
    expect(find.text('Antigravity history'), findsOneWidget);
    expect(find.text('Codex draft'), findsOneWidget);
    await _openAgents(tester);
    expect(find.text('Devin'), findsNothing);
    expect(find.text('All agents'), findsWidgets);
  });

  testWidgets(
    'the filter hides with one enabled Agent and all-off is explicit',
    (tester) async {
      final host = await _mount(
        tester,
        [_session('Devin draft', agent: 'devin'), _session('Codex draft')],
        providers: {'devin': 'session-unavailable'},
      );
      expect(find.text('Codex draft'), findsOneWidget);
      expect(find.text('Devin draft'), findsNothing);
      expect(find.byKey(const ValueKey('catalog-agent')), findsNothing);

      final client = host.client! as _CatalogClient;
      client.identity = Access.fromJson({
        ...approvedAccess().json,
        'disabledSessionProviders': {
          for (final agent in [
            'codex',
            'claude-code',
            'deepseek-harness',
            'devin',
            'antigravity',
          ])
            agent: 'session-unavailable',
        },
      });
      host.synchronizeAccess();
      await tester.pumpAndSettle();
      expect(find.text('All Agents disabled'), findsOneWidget);
      expect(find.byKey(const ValueKey('catalog-create')), findsNothing);
      expect(find.text('Codex draft'), findsNothing);
    },
  );

  testWidgets('a pin changes row order without changing workspace recency', (
    tester,
  ) async {
    await _mount(tester, [
      {..._session('Other workspace'), 'updated_at': '2026-11-24T08:08:00Z'},
      {
        ..._session('Recent row', workspace: 'internal'),
        'updated_at': '2026-11-24T08:10:00Z',
      },
      {
        ..._session('Older pinned row', workspace: 'internal'),
        'updated_at': '2026-11-24T08:01:00Z',
        'pinned': true,
        'pinningAvailable': true,
      },
      {
        ..._session('Newest pinned row', workspace: 'internal'),
        'updated_at': '2026-11-24T08:02:00Z',
        'pinned': true,
        'pinningAvailable': true,
      },
    ]);
    expect(
      tester
          .widgetList<SessionRow>(find.byType(SessionRow))
          .map((row) => row.title),
      [
        'Newest pinned row',
        'Older pinned row',
        'Recent row',
        'Other workspace',
      ],
    );
  });

  testWidgets('internal sessions do not create rows, groups or agent filters', (
    tester,
  ) async {
    await _mount(tester, [
      _session('Public Codex conversation', origin: 'interactive'),
      _session('Public Claude conversation', agent: 'claude-code'),
      _session(
        'Internal auxiliary conversation',
        origin: 'auxiliary',
        workspace: 'internal',
        agent: 'auxiliary-only-agent',
      ),
      _session(
        'Internal execution conversation',
        origin: 'execution',
        workspace: 'internal',
        agent: 'execution-only-agent',
      ),
    ]);
    expect(find.text('Public Codex conversation'), findsOneWidget);
    expect(find.text('Public Claude conversation'), findsOneWidget);
    expect(find.text('Public workspace'), findsOneWidget);
    expect(find.text('Internal auxiliary conversation'), findsNothing);
    expect(find.text('Internal execution conversation'), findsNothing);
    expect(find.text('Internal workspace'), findsNothing);

    await _openAgents(tester);
    expect(find.text('Codex'), findsOneWidget);
    expect(find.text('Claude Code'), findsOneWidget);
    expect(find.text('auxiliary-only-agent'), findsNothing);
    expect(find.text('execution-only-agent'), findsNothing);
    expect(tester.takeException(), isNull);
  });
  testWidgets('agent identity stays visible while filters use host agent IDs', (
    tester,
  ) async {
    await _mount(tester, [
      _session('Codex conversation'),
      _session('Claude conversation', agent: 'claude-code'),
      _session('Future conversation', agent: 'future-agent'),
    ]);
    for (final entry in {
      'Codex conversation': 'codex',
      'Claude conversation': 'claude-code',
      'Future conversation': 'future-agent',
    }.entries) {
      final row = find.byKey(ValueKey('session:${entry.key}'));
      expect(tester.widget<SessionRow>(row).agent, entry.value);
      expect(
        tester
            .widget<AgentMark>(
              find.descendant(of: row, matching: find.byType(AgentMark)),
            )
            .agent,
        entry.value,
      );
    }

    await _openAgents(tester);
    await tester.tap(find.text('Claude Code').last);
    await tester.pumpAndSettle();
    expect(find.text('Claude conversation'), findsOneWidget);
    expect(find.text('Codex conversation'), findsNothing);
    expect(find.text('Future conversation'), findsNothing);

    await _openAgents(tester);
    await tester.tap(find.text('future-agent').last);
    await tester.pumpAndSettle();
    expect(find.text('Future conversation'), findsOneWidget);
    expect(find.text('Claude conversation'), findsNothing);
    expect(tester.takeException(), isNull);
  });
  testWidgets('archived and filtered views cannot expose internal sessions', (
    tester,
  ) async {
    await _mount(tester, [
      _session('Public conversation'),
      _session('Public archived conversation', archived: true, pending: true),
      _session(
        'Internal auxiliary conversation',
        origin: 'auxiliary',
        workspace: 'internal',
        archived: true,
        pending: true,
      ),
      _session(
        'Internal execution conversation',
        origin: 'execution',
        workspace: 'internal',
        pending: true,
      ),
    ]);
    await _segment(tester, 'Archived');
    expect(find.text('Public archived conversation'), findsOneWidget);
    expect(find.text('Internal auxiliary conversation'), findsNothing);
    expect(find.text('Internal workspace'), findsNothing);
    // An archived conversation shows no waiting status.
    expect(
      tester
          .widget<SessionRow>(
            find.byKey(const ValueKey('session:Public archived conversation')),
          )
          .status,
      isNull,
    );

    // A filter that leaves this tab empty offers every conversation; the
    // internal ones stay hidden.
    await _segment(tester, 'Active');
    await _openAgents(tester);
    expect(find.text('Claude Code'), findsNothing);
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    expect(find.text('Public conversation'), findsOneWidget);
    expect(find.text('Internal execution conversation'), findsNothing);
  });
  testWidgets('an internal-only catalog uses first-session empty state', (
    tester,
  ) async {
    await _mount(tester, [
      _session(
        'Internal auxiliary conversation',
        origin: 'auxiliary',
        workspace: 'internal',
        agent: 'auxiliary-only-agent',
      ),
      _session(
        'Internal execution conversation',
        origin: 'execution',
        workspace: 'internal',
        agent: 'execution-only-agent',
        archived: true,
      ),
    ]);
    expect(find.text(onboarding.noSessionsTitle), findsOneWidget);
    expect(find.byKey(const ValueKey('catalog-empty-refresh')), findsNothing);
    expect(find.byKey(const ValueKey('catalog-clear-empty')), findsNothing);
    expect(find.text('Internal workspace'), findsNothing);
    // Internal agents never become filter choices.
    expect(find.byKey(const ValueKey('catalog-agent')), findsNothing);
    await _segment(tester, 'Archived');
    expect(find.text(onboarding.noSessionsTitle), findsOneWidget);
    expect(find.byKey(const ValueKey('catalog-clear-empty')), findsNothing);
    expect(find.text('Internal auxiliary conversation'), findsNothing);
    expect(find.text('Internal execution conversation'), findsNothing);
  });
  testWidgets('ordinary, missing, unknown and fork origins remain visible', (
    tester,
  ) async {
    await _mount(tester, [
      _session('Interactive conversation', origin: 'interactive'),
      _session('Unknown conversation', origin: 'unknown'),
      _session('Future-origin conversation', origin: 'future-origin'),
      _session('Legacy conversation'),
      {
        ..._session('Forked conversation', origin: 'interactive'),
        'forked_from_session_id': 'synthetic-parent',
        'spawned_by_session_id': 'synthetic-parent',
        'sidechain': true,
      },
    ]);
    for (final title in [
      'Interactive conversation',
      'Unknown conversation',
      'Future-origin conversation',
      'Legacy conversation',
      'Forked conversation',
    ]) {
      expect(find.text(title), findsOneWidget);
    }
    expect(find.text(onboarding.noSessionsTitle), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
