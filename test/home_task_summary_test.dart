import 'dart:async';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/core/preferences.dart';
import 'package:agentkib_remote/core/providers.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:agentkib_remote/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

JsonMap _entry(String session, String title) => {
  'sessionId': session,
  'agent': 'codex',
  'workspaceId': 'workspace-test',
  'time': '2026-10-15T08:00:00Z',
  'summary': title,
};

JsonMap _summary(
  String version,
  Map<TaskKind, List<JsonMap>> tasks, {
  bool complete = true,
  List<String> sourceReasons = const ['not-scanned', 'source-partial'],
  List<String>? coverageReasons,
}) => {
  'version': version,
  'groups': {
    for (final kind in TaskKind.values)
      kind.name: {
        'count': tasks[kind]?.length ?? 0,
        'entries': tasks[kind] ?? const <JsonMap>[],
      },
  },
  'coverage': {
    'complete': complete,
    'reasons': ?coverageReasons,
    'sources': [
      if (!complete)
        {
          'workspaceId': 'workspace-test',
          'agent': 'codex',
          'complete': false,
          'reasons': sourceReasons,
        },
    ],
  },
};

JsonMap _partialCatalog({bool empty = false, bool? progressOnly}) => {
  'complete': false,
  'sessions': [if (!empty) testSession().json],
  'workspaces': [
    {'id': 'workspace-test', 'name': 'Synthetic'},
  ],
  'incompleteSources': [
    {
      'workspaceId': 'workspace-test',
      'agent': 'codex',
      'progressOnly': ?progressOnly,
    },
  ],
};

class _HomeSummaryClient extends FakeHostClient {
  _HomeSummaryClient(super.connection, this.snapshot, this.catalogResponse) {
    identity = Access.fromJson({...identity!.json, 'taskSummaryVersion': 1});
  }

  JsonMap snapshot;
  final JsonMap? catalogResponse;
  Completer<TaskSummary?>? summaryGate;
  final approvalResult = Completer<ControlResult>();
  int approvals = 0, catalogReads = 0, summaryReads = 0;

  @override
  Future<ConversationCatalog> catalog() async {
    ++catalogReads;
    return ConversationCatalog.fromJson(
      catalogResponse ??
          {
            'sessions': [
              {...testSession().json, 'pendingInteraction': false},
            ],
            'workspaces': [
              {'id': 'workspace-test', 'name': 'Synthetic'},
            ],
          },
    );
  }

  @override
  Future<TaskSummary?> taskSummary({CancellationToken? cancellation}) async {
    ++summaryReads;
    final gate = summaryGate;
    return gate != null ? await gate.future : TaskSummary.tryFromJson(snapshot);
  }

  @override
  Future<ControlResult> approve(
    ControlContext context, {
    required Approval approval,
    String? decision,
    Object? nativeDecision,
    bool confirmExtendedScope = false,
  }) {
    ++approvals;
    return approvalResult.future;
  }

  void emit(String type, [JsonMap data = const {}]) => updates.add(
    ConversationUpdate(
      state: ConversationState(sessionId: ''),
      event: HostEvent(type: type, data: data),
    ),
  );
}

Future<_HomeSummaryClient> _mount(
  WidgetTester tester,
  JsonMap initial, {
  LiveState? live,
  JsonMap? disabledProviders,
  JsonMap? catalogResponse,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(390, 844);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final secrets = MemorySecrets();
  late _HomeSummaryClient client;
  final host = HostRepository(
    secrets,
    clientFactory: (connection, _, _) {
      client = _HomeSummaryClient(connection, initial, catalogResponse);
      if (disabledProviders != null) {
        client.identity = Access.fromJson({
          ...client.identity!.json,
          'disabledSessionProviders': disabledProviders,
        });
      }
      if (live != null) client.state = live;
      return client;
    },
  );
  await host.connect('https://synthetic.example.test', name: 'Studio');
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        secretStoreProvider.overrideWithValue(secrets),
        preferencesProvider.overrideWith(
          (_) => Preferences()
            ..locale = const Locale('en')
            ..reduceTransparency = true
            ..reduceMotion = true,
        ),
        hostProvider.overrideWith((_) => host),
      ],
      child: const AgentKibApp(),
    ),
  );
  await tester.pumpAndSettle();
  addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
  return client;
}

Finder _badge(String value) => find.descendant(
  of: find.byType(LiquidGlassTabBar),
  matching: find.text(value),
);

void main() {
  testWidgets('Home shows coverage on its first empty scanning catalog', (
    tester,
  ) async {
    await _mount(
      tester,
      _summary(
        'first-scan',
        {},
        complete: false,
        sourceReasons: ['refreshing'],
      ),
      catalogResponse: _partialCatalog(empty: true, progressOnly: true),
    );
    expect(find.text('Incomplete catalog'), findsOneWidget);
    expect(find.byKey(const ValueKey('inbox-all-clear')), findsNothing);
  });

  testWidgets('Home shows coverage when the host omits the progress hint', (
    tester,
  ) async {
    await _mount(
      tester,
      _summary(
        'legacy-scan',
        {},
        complete: false,
        sourceReasons: ['refreshing'],
      ),
      catalogResponse: _partialCatalog(),
    );
    expect(find.text('Incomplete catalog'), findsOneWidget);
    expect(find.byKey(const ValueKey('inbox-all-clear')), findsNothing);
  });

  testWidgets('Home hides pure scan progress but keeps mixed and global gaps', (
    tester,
  ) async {
    final running = {
      TaskKind.running: [_entry('running-one', 'Building release')],
    };
    final client = await _mount(
      tester,
      _summary('ready', running),
      catalogResponse: _partialCatalog(progressOnly: true),
    );
    final notice = find.byKey(const ValueKey('home-task-coverage'));
    Future<void> replaceSummary(
      String version,
      List<String> reasons, {
      List<String>? coverageReasons,
    }) async {
      client.snapshot = _summary(
        version,
        running,
        complete: false,
        sourceReasons: reasons,
        coverageReasons: coverageReasons,
      );
      client.emit('catalog-invalidated', {'taskSummaryVersion': version});
      await tester.pumpAndSettle();
    }

    await replaceSummary('scan', [
      'not-scanned',
      'refreshing',
      'classification-pending',
    ]);
    expect(find.text('Building release'), findsOneWidget);
    expect(notice, findsNothing);
    await replaceSummary('interrupted-first-scan', ['not-scanned']);
    expect(notice, findsOneWidget);
    await replaceSummary('mixed', ['refreshing', 'read-state-stale']);
    expect(notice, findsOneWidget);
    await replaceSummary(
      'truncated',
      ['refreshing'],
      coverageReasons: ['source-partial'],
    );
    expect(notice, findsOneWidget);
    await replaceSummary('unknown', []);
    expect(notice, findsOneWidget);
  });

  testWidgets('Home only shows the short all-off status when declared', (
    tester,
  ) async {
    await _mount(
      tester,
      _summary('all-disabled', {
        TaskKind.running: [_entry('session-test', 'Synthetic pending work')],
      }),
      disabledProviders: {
        for (final provider in [
          'codex', 'claude-code', 'deepseek-harness', 'devin', 'antigravity',
        ])
          provider: 'session-unavailable',
      },
    );
    expect(find.text('All Agents disabled'), findsOneWidget);
    expect(find.text('Synthetic pending work'), findsNothing);
    expect(find.byKey(const ValueKey('home-create')), findsNothing);
    expect(find.byKey(const ValueKey('inbox-all-clear')), findsNothing);
  });

  testWidgets('a control-only settlement clears Home without a directory GET', (
    tester,
  ) async {
    final client = await _mount(
      tester,
      _summary('waiting', {
        TaskKind.pendingApproval: [_entry('session-test', 'Review build')],
        TaskKind.pendingAnswer: [_entry('session-test', 'Choose a target')],
      }),
    );
    expect(_badge('2'), findsOneWidget);
    final summaryReads = client.summaryReads,
        catalogReads = client.catalogReads;

    client.snapshot = _summary('settled', {});
    client.emit('control-changed');
    client.emit('control-changed');
    await tester.pumpAndSettle();
    expect(_badge('2'), findsNothing);
    expect(client.summaryReads, summaryReads + 1);
    expect(client.catalogReads, catalogReads);
  });

  testWidgets(
    'a retained partial summary does not leave a stale header badge',
    (tester) async {
      final running = {
        TaskKind.running: [_entry('running-one', 'Building release')],
      };
      final client = await _mount(
        tester,
        _summary('old-partial', running, complete: false),
      );
      final coverage = find.byKey(const ValueKey('home-task-coverage'));
      expect(coverage, findsOneWidget);
      expect(find.text('Building release'), findsOneWidget);

      final gate = client.summaryGate = Completer<TaskSummary?>();
      client.emit('catalog-invalidated', {'taskSummaryVersion': 'new-partial'});
      await tester.pumpAndSettle();
      expect(coverage, findsNothing);
      expect(find.text('Building release'), findsOneWidget);

      gate.complete(
        TaskSummary.tryFromJson(
          _summary('new-partial', running, complete: false),
        ),
      );
      await tester.pumpAndSettle();
      expect(coverage, findsOneWidget);
    },
  );

  testWidgets('Home uses host counts and updates the badge after SSE', (
    tester,
  ) async {
    final initial = _summary('opaque-z', {
      TaskKind.pendingApproval: [_entry('session-test', 'Review build access')],
      TaskKind.running: [
        _entry('running-one', 'Building release'),
        _entry('running-two', 'Checking layout'),
      ],
    }, complete: false);
    final client = await _mount(tester, initial);

    // The same session is not marked pending by the legacy catalog.
    expect(_badge('1'), findsOneWidget);
    expect(find.text('Needs you  1', findRichText: true), findsOneWidget);
    expect(find.text('Review build access'), findsOneWidget);
    expect(find.text('In progress  2', findRichText: true), findsOneWidget);
    expect(find.text('Building release'), findsOneWidget);
    expect(find.text('Checking layout'), findsOneWidget);
    final coverage = find.byKey(const ValueKey('home-task-coverage'));
    expect(coverage, findsOneWidget);
    await tester.tap(coverage);
    await tester.pumpAndSettle();
    final reason = find.text(
      'Source not scanned yet · Some records are unavailable',
    );
    expect(reason, findsOneWidget);
    Navigator.of(tester.element(reason)).pop();
    await tester.pumpAndSettle();

    // Summary versions are equality tokens. A lexically smaller version is new.
    client.snapshot = _summary('opaque-a', {
      TaskKind.pendingAnswer: [
        _entry('session-test', 'Choose a build target'),
        _entry('another-question', 'Confirm the release notes'),
      ],
    });
    client.emit('catalog-invalidated', {'taskSummaryVersion': 'opaque-a'});
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();

    expect(_badge('1'), findsNothing);
    expect(_badge('2'), findsOneWidget);
    expect(find.text('Needs you  2', findRichText: true), findsOneWidget);
    expect(find.text('Choose a build target'), findsOneWidget);
    expect(find.text('Confirm the release notes'), findsOneWidget);
    expect(find.text('Review build access'), findsNothing);
    expect(coverage, findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Home shows an approval receipt after SSE removes its task', (
    tester,
  ) async {
    final client = await _mount(
      tester,
      _summary('before', {
        TaskKind.pendingApproval: [
          _entry('session-test', 'Review build access'),
        ],
      }),
      live: LiveState.fromJson({
        ...idleLive(3).json,
        'approvals': [
          {
            'requestId': 'approval-test',
            'turnId': 'turn-test',
            'method': 'item/commandExecution/requestApproval',
            'supported': true,
            'command': 'flutter build ios',
            'availableDecisions': ['accept', 'decline'],
          },
        ],
      }),
    );
    final receipt = find.text('Allowed');
    final allow = find.text('Allow once');
    expect(_badge('1'), findsOneWidget);
    expect(find.textContaining('Run a command'), findsOneWidget);
    expect(
      find.textContaining('item/commandExecution/requestApproval'),
      findsNothing,
    );
    await tester.tap(allow);
    await tester.pump();
    expect(client.approvals, 1);

    client.snapshot = _summary('after', {});
    client.state = idleLive(4);
    client.emit('catalog-invalidated', {'taskSummaryVersion': 'after'});
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(_badge('1'), findsNothing);
    expect(receipt, findsNothing);

    client.approvalResult.complete(ControlResult.fromJson({'accepted': true}));
    await tester.pumpAndSettle();
    expect(receipt, findsOneWidget);
    expect(allow, findsNothing);
    expect(find.byKey(const ValueKey('inbox-verify')), findsNothing);
    expect(find.byType(SnackBar), findsNothing);
    expect(client.approvals, 1);
    expect(tester.takeException(), isNull);
  });
}
