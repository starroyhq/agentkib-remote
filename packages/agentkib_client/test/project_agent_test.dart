import 'package:agentkib_client/agentkib_client.dart';
import 'package:test/test.dart';

import 'support.dart';

// A Project Agent (a Claude Code conversation that directs Codex workers), as
// the computer reports it: in the catalog, and on `/managed/project-agent`.

JsonMap _session(Object? orchestration) => {
  'id': 's1',
  'workspace_id': 'w1',
  'agent': 'claude-code',
  'title': 'Release',
  'availability': 'readable',
  'archived': false,
  'sidechain': false,
  'orchestration': ?orchestration,
};

void main() {
  test('reads a Project Agent and its Workers from the catalog', () {
    expect(SessionSummary.fromJson(_session(null)).orchestration, isNull);
    final lead = SessionSummary.fromJson(
      _session({
        'role': 'lead',
        'workers': 2,
        'paused': true,
        'reason': 'auto-turn-limit',
        'reports': 1,
      }),
    ).orchestration!;
    expect(
      (lead.isLead, lead.workers, lead.paused, lead.reports, lead.needsPerson),
      (true, 2, true, 1, true),
    );
    // A pause the person chose waits for nobody.
    expect(
      SessionOrchestration.fromJson({
        'role': 'lead',
        'paused': true,
        'reason': 'user-paused',
      }).needsPerson,
      isFalse,
    );
    final worker = SessionSummary.fromJson(
      _session({'role': 'worker', 'leadId': 'lead-1', 'name': 'api'}),
    ).orchestration!;
    expect(
      (worker.isWorker, worker.leadId, worker.name, worker.needsPerson),
      (true, 'lead-1', 'api', false),
    );
  });

  test('auto-recovering delegation does not need the person', () {
    final lead = {
      'role': 'lead',
      'paused': true,
      'reason': 'report-undelivered',
    };
    expect(SessionOrchestration.fromJson(lead).needsPerson, isTrue);
    expect(
      SessionOrchestration.fromJson({...lead, 'recovering': true}).needsPerson,
      isFalse,
    );
  });

  test(
    'reads, sets up and manages a Project Agent in this device\'s name',
    () async {
      final sent = <(String, String, JsonMap?)>[];
      final h = Harness(
        handler: (request) async {
          sent.add((
            request.method,
            request.url.toString(),
            request.method == 'POST' ? requestBody(request) : null,
          ));
          return response({
            'lead': {
              'sessionId': 's1',
              'paused': false,
              'reason': null,
              'scope': {
                'workspaceIds': ['w1'],
                'policies': ['workspace-write-on-request'],
                'maxLanes': 4,
                'maxAutoTurns': 25,
                'approvals': ['command'],
                'answers': true,
              },
              'pendingReports': 0,
              'workers': [
                {
                  'name': 'api',
                  'sessionId': 'codex-1',
                  'status': 'running',
                  'stopEnabled': true,
                  'title': 'Fix login',
                  'lastReportAt': '2026-11-13T08:00:00.000Z',
                },
              ],
            },
            'capable': true,
          });
        },
      );
      addTearDown(h.client.closeAndWait);
      await h.client.connect();
      final status = await h.client.projectAgent('s1');
      expect(status.capable, isTrue);
      final lead = status.lead!;
      expect(lead.scope.approvals, ['command']);
      expect(lead.scope.answers, isTrue);
      expect(lead.workers.single.name, 'api');
      expect(lead.workers.single.lastReportAt, isNotNull);
      expect(lead.workers.single.stopEnabled, isTrue);
      expect(sent.last.$1, 'GET');
      expect(sent.last.$2, contains('managed/project-agent?sessionId=s1'));
      await h.client.manageProjectAgent(
        's1',
        'designate',
        scope: {
          'workspaceIds': ['w1'],
        },
      );
      expect(sent.last.$1, 'POST');
      expect(sent.last.$3, {
        'sessionId': 's1',
        'operation': 'designate',
        'scope': {
          'workspaceIds': ['w1'],
        },
      });
      await h.client.manageProjectAgent('s1', 'pause');
      expect(sent.last.$3, {'sessionId': 's1', 'operation': 'pause'});
      // One worker, by its session.
      await h.client.manageProjectAgent(
        's1',
        'remove-worker',
        worker: 'codex-1',
      );
      expect(sent.last.$3, {
        'sessionId': 's1',
        'operation': 'remove-worker',
        'worker': 'codex-1',
      });
    },
  );

  test(
    'an older computer that does not say whether it could lead offers it',
    () {
      expect(ProjectAgentStatus.fromJson({'lead': null}).capable, isTrue);
      expect(
        ProjectAgentStatus.fromJson({'lead': null, 'capable': false}).capable,
        isFalse,
      );
    },
  );

  test('parses optional Worker model, reasoning effort, and speed settings', () {
    final status = ProjectAgentStatus.fromJson({
      'capable': true,
      'lead': {
        'sessionId': 'lead-1',
        'paused': false,
        'reason': null,
        'scope': {'workspaceIds': ['w1'], 'policies': <String>[]},
        'pendingReports': 0,
        'workers': [
          {
            'name': 'codex-fast',
            'sessionId': 'w-1',
            'status': 'running',
            'settings': {
              'model': {'id': 'gpt-5.4', 'label': 'GPT-5.4'},
              'reasoningEffort': 'high',
              'speed': {'id': 'fast', 'label': 'Fast'},
              'editable': true,
            },
          },
          {
            'name': 'claude-max',
            'sessionId': 'w-2',
            'status': 'idle',
            'settings': {
              'model': {'id': 'claude-opus-4-6', 'label': 'Opus 4.6'},
              'reasoningEffort': 'max',
              'speed': null,
              'editable': false,
              'reason': 'worker-busy',
            },
          },
          {
            'name': 'codex-default-speed',
            'sessionId': 'w-3',
            'status': 'idle',
            'settings': {
              'model': {'id': 'o3'},
              'reasoningEffort': null,
              'speed': {'id': null},
              'editable': true,
            },
          },
          {
            'name': 'legacy-worker',
            'sessionId': 'w-4',
            'status': 'idle',
          },
        ],
      },
    });
    final workers = status.lead!.workers;
    expect(workers[0].settings?.model?.id, 'gpt-5.4');
    expect(workers[0].settings?.model?.label, 'GPT-5.4');
    expect(workers[0].settings?.reasoningEffort, 'high');
    expect(workers[0].settings?.speed?.id, 'fast');
    expect(workers[0].settings?.speed?.label, 'Fast');
    expect(workers[0].settings?.editable, isTrue);

    expect(workers[1].settings?.model?.label, 'Opus 4.6');
    expect(workers[1].settings?.reasoningEffort, 'max');
    expect(workers[1].settings?.speed, isNull);
    expect(workers[1].settings?.editable, isFalse);
    expect(workers[1].settings?.reason, 'worker-busy');

    expect(workers[2].settings?.model?.id, 'o3');
    expect(workers[2].settings?.model?.label, isNull);
    expect(workers[2].settings?.reasoningEffort, isNull);
    expect(workers[2].settings?.speed, isNotNull);
    expect(workers[2].settings?.speed?.id, isNull);

    expect(workers[3].settings, isNull);
  });
}
