import 'dart:convert';
import 'dart:io';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:test/test.dart';

// 合成目录 fixture，形状源自 TS session-catalog 的分组用例。
final _catalog = jsonObject(
  jsonDecode(File('fixtures/session_catalog.json').readAsStringSync()),
);
// 旧 host 远端 fixture，用来校验 worktree/checkout 的 wire 解析。
final _remote = jsonObject(
  jsonDecode(File('fixtures/remote.json').readAsStringSync()),
);

List<SessionSummary> _sessions(Object? value) => (value as List)
    .map((v) => SessionSummary.fromJson(jsonObject(v)))
    .toList();
List<WorkspaceSummary> _workspaces(Object? value) => (value as List)
    .map((v) => WorkspaceSummary.fromJson(jsonObject(v)))
    .toList();

void main() {
  test('catalog preserves optional completeness on older hosts', () {
    final legacy = ConversationCatalog.fromJson({'sessions': []});
    expect(legacy.complete, isNull);
    expect(legacy.incompleteSources, isNull);
    expect(legacy.sourceIssues, isNull);

    final unknownCoverage = ConversationCatalog.fromJson({
      'sessions': [],
      'complete': false,
    });
    expect(unknownCoverage.complete, isFalse);
    expect(unknownCoverage.incompleteSources, isNull);

    final knownCoverage = ConversationCatalog.fromJson({
      'sessions': [],
      'complete': true,
      'incompleteSources': [],
    });
    expect(knownCoverage.complete, isTrue);
    expect(knownCoverage.incompleteSources, isEmpty);
  });

  test('catalog exposes registered source issues for visible workspaces', () {
    final catalog = ConversationCatalog.fromJson({
      'sessions': [],
      'workspaces': [
        {'id': 'visible'},
      ],
      'complete': false,
      'incompleteSources': [
        {'workspaceId': 'visible', 'agent': 'devin'},
        {'workspaceId': 'outside', 'agent': 'devin'},
        {'workspaceId': 'visible', 'agent': ''},
      ],
      'sourceIssues': [
        {
          'workspaceId': 'visible',
          'agent': 'devin',
          'reasons': [
            'devin-source-busy',
            'devin-source-busy',
            'devin-source-corrupt',
            'unknown-source-error',
            'Native exception: synthetic detail',
            5,
          ],
        },
        {
          'workspaceId': 'outside',
          'agent': 'devin',
          'reasons': ['devin-source-busy'],
        },
        {
          'workspaceId': 'visible',
          'agent': 'antigravity',
          'reasons': ['antigravity-acp-disabled'],
        },
        {'workspaceId': 'visible', 'agent': 'codex', 'reasons': 'invalid'},
        {
          'workspaceId': 'visible',
          'reasons': ['source-unavailable'],
        },
        null,
      ],
    });

    expect(catalog.sessions, isEmpty);
    expect(catalog.complete, isFalse);
    final incomplete = catalog.incompleteSources!.single;
    expect(incomplete.workspaceId, 'visible');
    expect(incomplete.agent, 'devin');
    final issue = catalog.sourceIssues!.single;
    expect(issue.workspaceId, 'visible');
    expect(issue.agent, 'devin');
    expect(issue.reasons, ['devin-source-busy', 'devin-source-corrupt']);
  });

  test(
    'catalog omits unscoped source entries without breaking session reads',
    () {
      final catalog = ConversationCatalog.fromJson({
        'sessions': [
          {'id': 'session'},
        ],
        'sourceIssues': [
          {
            'workspaceId': 'missing',
            'agent': 'devin',
            'reasons': ['devin-source-busy'],
          },
        ],
        'incompleteSources': 'invalid',
      });
      expect(catalog.sessions.single.id, 'session');
      expect(catalog.sourceIssues, isEmpty);
      expect(catalog.incompleteSources, isNull);
    },
  );

  test('displaySessionTitle unwraps internal titles and falls back', () {
    final untitled = _catalog['untitled'] as String;
    for (final entry in (_catalog['titles'] as List).map(jsonObject)) {
      expect(
        displaySessionTitle(entry['input'] as String?, untitled),
        entry['expected'],
        reason: '${entry['input']}',
      );
    }
    expect(displaySessionTitle(null, untitled), untitled);
  });

  test('sortSessions orders by timestamp descending and keeps ties stable', () {
    SessionSummary make(String id, {String? updated, String? created}) =>
        SessionSummary.fromJson({
          'id': id,
          'workspace_id': 'w',
          'agent': 'codex',
          'updated_at': ?updated,
          'created_at': ?created,
        });
    final sorted = sortSessions([
      make('a', updated: '2026-09-01T00:00:00Z'),
      make('b', updated: '2026-09-03T00:00:00Z'),
      // updated_at absent -> created_at is used.
      make('c', created: '2026-09-02T00:00:00Z'),
      make('tie1'),
      make('tie2'),
    ]);
    expect(sorted.map((s) => s.id).toList(), [
      'b',
      'c',
      'a',
      'tie1',
      'tie2',
    ]);
  });

  test('groupSessions merges repository checkouts and marks worktrees', () {
    final data = jsonObject(_catalog['merge']);
    final groups = groupSessions(
      _sessions(data['sessions']),
      _workspaces(data['workspaces']),
    );
    final expected = (data['expectedGroups'] as List).map(jsonObject).toList();
    expect(groups.map((g) => g.id).toList(), expected.map((e) => e['id']));
    for (var i = 0; i < expected.length; i++) {
      final group = groups[i];
      final want = expected[i];
      expect(group.label, want['label']);
      expect(group.sessions.map((s) => s.id).toList(), want['sessionIds']);
      expect(group.workspaceIds, want['workspaceIds']);
      expect(group.worktrees, want['worktrees']);
      expect(group.worktree, want['worktree']);
      expect(group.workspace.id, want['workspaceId']);
      if (want.containsKey('path')) expect(group.path, want['path']);
    }
  });

  test('sessionGroupLabels names each session after its repository', () {
    final data = jsonObject(_catalog['merge']);
    final labels = sessionGroupLabels(
      _sessions(data['sessions']),
      _workspaces(data['workspaces']),
    );
    expect(labels, jsonObject(data['expectedLabels']));
  });

  test('groupSessions names an unregistered repository after its folder', () {
    final data = jsonObject(_catalog['registeredWorktree']);
    final group = groupSessions(
      _sessions(data['sessions']),
      _workspaces(data['workspaces']),
    ).single;
    final want = jsonObject(data['expected']);
    expect(group.name, want['name']);
    expect(group.path, want['path']);
    expect(group.worktree, want['worktree']);
    expect(group.workspaceIds, want['workspaceIds']);
    expect(group.id, isNot('wt'));
    expect(group.id, startsWith('repository:'));
  });

  test('groupSessions marks a bare worktree without a known main checkout', () {
    final data = jsonObject(_catalog['bareWorktree']);
    final group = groupSessions(
      _sessions(data['sessions']),
      _workspaces(data['workspaces']),
    ).single;
    final want = jsonObject(data['expected']);
    expect(group.name, want['name']);
    expect(group.path, want['path']);
    expect(group.worktree, want['worktree']);
  });

  test('groupSessions disambiguates project names by shortest suffix', () {
    final data = jsonObject(_catalog['disambiguation']);
    final groups = groupSessions(
      _sessions(data['sessions']),
      _workspaces(data['workspaces']),
    );
    final expected = (data['expectedGroups'] as List).map(jsonObject).toList();
    expect(
      groups.map((g) => g.workspace.id).toList(),
      expected.map((e) => e['workspaceId']),
    );
    expect(groups.map((g) => g.label).toList(), expected.map((e) => e['label']));
    for (var i = 0; i < expected.length; i++) {
      expect(groups[i].sessions.map((s) => s.id).toList(), expected[i]['sessionIds']);
    }
  });

  test('isSessionListed and groupSessions honor the execution flag', () {
    final data = jsonObject(_catalog['execution']);
    final sessions = _sessions(data['sessions']);
    final workspaces = _workspaces(data['workspaces']);
    expect(
      groupSessions(sessions, workspaces).single.sessions.map((s) => s.id).toList(),
      data['expectedListed'],
    );
    expect(
      groupSessions(sessions, workspaces, execution: true)
          .single
          .sessions
          .map((s) => s.id)
          .toList(),
      data['expectedListedWithExecution'],
    );
    final byId = {for (final s in sessions) s.id: s};
    expect(isSessionListed(byId['ordinary']!), isTrue);
    expect(isSessionListed(byId['pen']!), isFalse);
    expect(isSessionListed(byId['pen']!, execution: true), isTrue);
    expect(isSessionListed(byId['helper']!), isFalse);
    expect(isSessionListed(byId['helper']!, execution: true), isFalse);
    expect(isAuxiliarySession(byId['helper']!), isTrue);
    expect(isExecutionSession(byId['pen']!), isTrue);
    expect(isSessionVisible(byId['ordinary']!), isTrue);
  });

  test('SessionSummary.worktree and WorkspaceSummary.checkout parse wire fields', () {
    final catalog = ConversationCatalog.fromJson(jsonObject(_remote['catalog']));
    final worktree = catalog.sessions.single.worktree!;
    expect(worktree.repositoryGroupId, 'repo-fixture');
    expect(worktree.name, 'feature-wt');
    expect(worktree.path, '/repo/fixture-wt');
    expect(worktree.branch, 'feature');
    expect(worktree.status, 'present');
    final checkout = catalog.workspaces!.single.checkout!;
    expect(checkout.repositoryGroupId, 'repo-fixture');
    expect(checkout.kind, 'primary');
    expect(checkout.primaryPath, '/repo/fixture');
    expect(checkout.name, 'Fixture workspace');
    expect(checkout.branch, 'main');
    expect(checkout.status, 'present');
  });

  test('missing worktree/checkout parse to null and status defaults to unknown', () {
    final session = SessionSummary.fromJson({
      'id': 's',
      'workspace_id': 'w',
      'agent': 'codex',
    });
    expect(session.worktree, isNull);
    final workspace = WorkspaceSummary.fromJson({'id': 'w', 'name': 'n'});
    expect(workspace.checkout, isNull);
    expect(
      CatalogWorktree.fromJson({'name': 'w', 'path': '/p'}).status,
      'unknown',
    );
    expect(
      CatalogCheckout.fromJson({
        'repository_group_id': 'g',
        'kind': 'primary',
      }).status,
      'unknown',
    );
  });
}
