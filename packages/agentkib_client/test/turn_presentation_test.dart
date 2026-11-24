import 'package:agentkib_client/agentkib_client.dart';
import 'package:test/test.dart';

SessionCapabilities _capabilities({
  String sessionId = 's',
  bool declared = true,
}) => SessionCapabilities.fromJson({
  'sessionId': sessionId,
  if (declared) 'planProgress': {'live': true},
});

LiveState _live({
  String? turn = 't1',
  String? completedTurn,
  String status = 'running',
}) => LiveState.fromJson({
  'sessionId': 's',
  'revision': 1,
  'status': status,
  'turnId': turn,
  'completedTurnId': completedTurn,
  'planProgress': {
    'turnId': 't1',
    'steps': [
      {'id': '1', 'text': 'Read source', 'status': 'completed'},
      {'id': '2', 'text': 'Run tests', 'status': 'in_progress'},
    ],
    'currentStepId': '2',
  },
});

void main() {
  test('live steps require a declared capability and the active turn', () {
    final live = _live();
    final plan = TurnPlanProgress.fromLive(_capabilities(), live)!;
    expect(plan.completed, 1);
    expect(plan.steps.map((step) => step.text), ['Read source', 'Run tests']);
    expect(plan.currentStepId, '2');
    expect(plan.truncated, isFalse);
    expect(TurnPlanProgress.fromLive(null, live), isNull);
    expect(
      TurnPlanProgress.fromLive(_capabilities(declared: false), live),
      isNull,
    );
    expect(
      TurnPlanProgress.fromLive(_capabilities(sessionId: 'old'), live),
      isNull,
    );
    expect(
      TurnPlanProgress.fromLive(_capabilities(), live.merge({'turnId': 't2'})),
      isNull,
    );
    expect(
      TurnPlanProgress.fromLive(
        _capabilities(),
        live.merge({'planProgress': null}),
      ),
      isNull,
    );
  });

  test('an idle plan has to match known history or the completed turn', () {
    final unknown = _live(turn: null, status: 'idle');
    final finished = _live(turn: null, status: 'idle', completedTurn: 't1');
    expect(TurnPlanProgress.fromLive(_capabilities(), unknown), isNull);
    expect(
      TurnPlanProgress.fromLive(_capabilities(), unknown, historyTurnId: 't1'),
      isNotNull,
    );
    expect(TurnPlanProgress.fromLive(_capabilities(), finished), isNotNull);
    expect(
      TurnPlanProgress.fromLive(
        _capabilities(),
        finished.merge({'completedTurnId': 't2'}),
        historyTurnId: 't1',
      ),
      isNull,
    );
  });

  test('an absent or malformed step list cannot report progress', () {
    final live = _live();
    for (final patch in <Map<String, Object?>?>[
      null,
      {},
      {'turnId': 't1', 'steps': <Object?>[]},
      {
        'turnId': 't1',
        'steps': [
          {'id': '1', 'text': 'Run tests', 'status': 'unknown'},
        ],
      },
      {
        'turnId': 't1',
        'steps': [
          {'id': '1', 'text': 'Run tests', 'status': 'completed'},
        ],
        'currentStepId': 'absent',
      },
    ]) {
      expect(
        TurnPlanProgress.fromLive(
          _capabilities(),
          live.merge({'planProgress': patch}),
        ),
        isNull,
      );
    }
  });

  test('R30 summaries keep authoritative and missing fields distinct', () {
    final report = TurnSummaryReport.fromJson({
      'files': [
        {'path': 'lib/a.dart', 'added': 4},
        {'path': 'lib/b.dart', 'added': -1, 'removed': 0},
      ],
      'checks': [
        {'name': 'swift test', 'status': 'passed', 'exit_code': 0},
        {'name': 'swift test', 'status': 'failed', 'exit_code': 1},
        {'name': 'git diff --check', 'status': 'unknown'},
      ],
      'partial': true,
    })!;
    expect(report.partial, isTrue);
    expect(report.files?.first.additions, 4);
    expect(report.files?.first.deletions, isNull);
    expect(report.files?.last.additions, isNull);
    expect(report.files?.last.deletions, 0);
    expect(report.checks?.map((check) => check.status), TurnCheckStatus.values);
    expect(report.checks?.map((check) => check.exitCode), [0, 1, null]);
    expect(TurnSummaryReport.fromJson({'files': <Object?>[]})?.files, isEmpty);
    expect(TurnSummaryReport.fromJson({'checks': <Object?>[]})?.files, isNull);
    expect(TurnSummaryReport.fromJson({'files': 'malformed'}), isNull);
  });
}
