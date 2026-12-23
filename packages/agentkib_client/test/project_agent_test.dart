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
  test('reads optional Unix millisecond deadlines in the project overview', () {
    const hostNow = 1796370000000;
    final status = ProjectAgentStatus.fromJson({
      'hostNow': hostNow,
      'lead': {
        'workers': [
          {'admissionRetryAt': hostNow + 1000},
          <String, Object?>{},
          {'admissionRetryAt': '1796370001000'},
          {'admissionRetryAt': -1},
        ],
      },
    });
    expect(status.hostNow, hostNow);
    expect(status.lead!.workers.map((worker) => worker.admissionRetryAt), [
      hostNow + 1000,
      null,
      null,
      null,
    ]);
    expect(ProjectAgentStatus.fromJson({}).hostNow, isNull);
  });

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

  test(
    'parses lead/worker eligibility, worker roles, roleChanges, and worker-role mutations',
    () async {
      final sent = <(String, JsonMap?)>[];
      final h = Harness(
        handler: (request) async {
          sent.add((
            request.method,
            request.method == 'POST' ? requestBody(request) : null,
          ));
          return response({
            'capable': true,
            'eligibility': {
              'availability': {'available': true},
              'toolsReady': null,
            },
            'lead': {
              'sessionId': 'lead-1',
              'paused': false,
              'reason': null,
              'scope': {
                'workspaceIds': ['w1'],
                'policies': <String>[],
                'maxLanes': 4,
                'maxAutoTurns': 25,
                'approvals': <String>[],
                'answers': false,
              },
              'pendingReports': 0,
              'roleChanges': [
                {
                  'workerSessionId': 'w-1',
                  'roleLabel': '后端工程师',
                  'updatedAt': '2026-11-28T08:00:00.000Z',
                  'updatedBy': 'user',
                },
                {
                  'workerSessionId': 'w-1',
                  'roleLabel': null,
                  'updatedAt': '2026-11-28T08:05:00.000Z',
                  'updatedBy': 'project-agent',
                },
              ],
              'workers': [
                {
                  'name': 'api',
                  'sessionId': 'w-1',
                  'status': 'running',
                  'stopEnabled': true,
                  'title': 'Refactor auth',
                  'role': {
                    'label': '后端工程师',
                    'description': '负责后台服务、协议和测试；不修改界面。',
                    'updatedAt': '2026-11-28T08:00:00.000Z',
                    'updatedBy': 'user',
                  },
                  'eligibility': {
                    'executionSide': 'terminal',
                    'availability': {
                      'available': false,
                      'reason': 'worker-terminal-disconnected',
                    },
                    'actions': {'stop': false},
                  },
                },
              ],
            },
          });
        },
      );
      addTearDown(h.client.closeAndWait);
      await h.client.connect();

      final status = await h.client.projectAgent('lead-1');
      expect(status.eligibility?.availability.available, isTrue);
      expect(status.eligibility?.toolsReady, isNull);
      expect(status.leadAvailable, isTrue);

      final lead = status.lead!;
      expect(lead.roleChanges, hasLength(2));
      expect(lead.roleChanges![0].roleLabel, '后端工程师');
      expect(lead.roleChanges![0].updatedBy, 'user');
      expect(lead.roleChanges![1].roleLabel, isNull);
      expect(lead.roleChanges![1].updatedBy, 'project-agent');

      final worker = lead.workers.single;
      expect(worker.role?.label, '后端工程师');
      expect(worker.role?.description, '负责后台服务、协议和测试；不修改界面。');
      expect(worker.eligibility?.executionSide, 'terminal');
      expect(worker.eligibility?.availability.available, isFalse);
      expect(
        worker.eligibility?.availability.reason,
        'worker-terminal-disconnected',
      );
      expect(worker.eligibility?.hasAction('stop'), isTrue);
      expect(worker.eligibility?.actions['stop'], isFalse);
      expect(worker.stopEnabled, isFalse);

      await h.client.manageProjectAgent(
        'lead-1',
        'worker-role',
        worker: 'w-1',
        role: const WorkerRoleInput(
          label: '前端工程师',
          description: '负责界面和交互的实现；不修改后台接口和协议。',
        ),
      );
      expect(sent.last.$2, {
        'sessionId': 'lead-1',
        'operation': 'worker-role',
        'worker': 'w-1',
        'role': {
          'label': '前端工程师',
          'description': '负责界面和交互的实现；不修改后台接口和协议。',
        },
      });

      await h.client.manageProjectAgent(
        'lead-1',
        'worker-role',
        worker: 'w-1',
        clearRole: true,
      );
      expect(sent.last.$2!.containsKey('role'), isTrue);
      expect(sent.last.$2, {
        'sessionId': 'lead-1',
        'operation': 'worker-role',
        'worker': 'w-1',
        'role': null,
      });

      await h.client.manageProjectAgent('lead-1', 'pause');
      expect(sent.last.$2!.containsKey('role'), isFalse);
    },
  );

  test(
    'decodes HTTP error reason into ApiException and marks dropped project-agent write as unknown outcome',
    () async {
      var mode = 'reason';
      final h = Harness(
        handler: (request) async {
          if (request.url.path.endsWith('/managed/project-agent') &&
              request.method == 'POST') {
            if (mode == 'reason') {
              return response(
                {
                  'error': 'project_agent_failed',
                  'reason': 'antigravity-acp-disabled',
                  'message': 'Disabled',
                },
                status: 409,
              );
            }
            throw Exception('socket closed mid-flight');
          }
          return response({'capable': true, 'lead': null});
        },
      );
      addTearDown(h.client.closeAndWait);
      await h.client.connect();

      await expectLater(
        () => h.client.manageProjectAgent('lead-1', 'pause'),
        throwsA(
          isA<ApiException>()
              .having((e) => e.code, 'code', 'project_agent_failed')
              .having((e) => e.reason, 'reason', 'antigravity-acp-disabled')
              .having((e) => e.statusCode, 'statusCode', 409),
        ),
      );

      mode = 'drop';
      await expectLater(
        () => h.client.manageProjectAgent('lead-1', 'pause'),
        throwsA(
          isA<ApiException>()
              .having((e) => e.statusCode, 'statusCode', isNull)
              .having((e) => e.reason, 'reason', isNull)
              .having((e) => e.outcomeUnknown, 'outcomeUnknown', isTrue),
        ),
      );
    },
  );

  test('parses optional workerRoleLabel on WorkerReportPart', () {
    final withRole = WorkerReportPart.fromJson({
      'kind': 'turn-ended',
      'workerSessionId': 'w-1',
      'workerName': 'Worker A',
      'workerRoleLabel': 'Validation',
      'agent': 'codex',
      'requiresUser': false,
      'outcome': 'completed',
    });
    expect(withRole.workerRoleLabel, 'Validation');

    final withoutRole = WorkerReportPart.fromJson({
      'kind': 'turn-ended',
      'workerSessionId': 'w-2',
      'workerName': 'Worker B',
      'agent': 'codex',
      'requiresUser': false,
      'outcome': 'completed',
    });
    expect(withoutRole.workerRoleLabel, isNull);
  });
}
