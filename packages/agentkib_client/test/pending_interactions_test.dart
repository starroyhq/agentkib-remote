import 'dart:async';
import 'dart:convert';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:http/http.dart' as http;
import 'package:test/test.dart';

import 'support.dart';

const accessProjection = {'version': 1};

JsonMap decision({
  String id = 'choice:decline',
  String kind = 'deny',
  String scope = 'once',
  String? label,
  String? verification,
  bool available = true,
}) => {
  'id': id,
  'kind': kind,
  'scope': scope,
  'label': ?label,
  'verification': ?verification,
  'available': available,
};

JsonMap descriptor({
  String kind = 'approval',
  Object requestId = 12,
  int revision = 7,
  String boot = 'runtime-1',
  String risk = 'file-modification',
  List<JsonMap>? decisions,
  List<Object?>? questions,
}) => {
  'version': 1,
  'kind': kind,
  'binding': {
    'sessionId': 's1',
    'runtimeBootId': boot,
    'turnId': 'turn-1',
    'requestId': requestId,
    'revision': revision,
  },
  'summary': 'Synthetic explanation',
  'toolName': 'Shell',
  'cwd': '/workspace/example',
  'command': ['example', 'two words'],
  'parameters': {'path': 'notes.txt'},
  'risk': {
    'level': risk,
    'reason': risk == 'high' ? 'deletion' : 'workspace-write',
  },
  'decisions': decisions ?? [decision()],
  'questions': ?questions,
};

JsonMap liveWith(List<Object?> projections) => {
  ...fixture('live'),
  'runtimeBootId': 'runtime-1',
  'pendingInteractions': projections,
};

Harness hostWith(
  List<Object?> projections, {
  JsonMap? live,
  JsonMap? access,
  Future<http.Response> Function(http.Request)? handler,
}) => Harness(
  live: live ?? liveWith(projections),
  access:
      access ?? {...fixture('access'), 'pendingInteractions': accessProjection},
  handler: handler,
);

void main() {
  test('optional projection preserves evidence and exact live binding', () {
    expect(Access.fromJson(fixture('access')).pendingInteractions, isNull);
    expect(
      Access.fromJson({
        'pendingInteractions': accessProjection,
      }).pendingInteractions,
      isNotNull,
    );
    expect(
      Access.fromJson({
        'pendingInteractions': {
          ...accessProjection,
          'deviceVerification': false,
        },
      }).pendingInteractions,
      isNotNull,
    );
    expect(LiveState.fromJson(fixture('live')).pendingInteractions, isEmpty);
    final state = LiveState.fromJson(
      liveWith([
        null,
        descriptor(),
        {...descriptor(), 'version': 2},
      ]),
    );
    expect(state.pendingInteractions, hasLength(1));
    final entry = state.interactionFor(InteractionKind.approval, 12, 'turn-1')!;
    expect(entry.summary, 'Synthetic explanation');
    expect(entry.toolName, 'Shell');
    expect(entry.cwd, '/workspace/example');
    expect(entry.command, ['example', 'two words']);
    expect(entry.parameters, {'path': 'notes.txt'});
    expect(entry.risk?.level, InteractionRiskLevel.fileModification);
    expect(entry.risk?.reason, 'workspace-write');
    expect(entry.decisions.single.kind, InteractionDecisionKind.deny);
    expect(
      state.interactionFor(InteractionKind.approval, '12', 'turn-1'),
      isNull,
    );
    expect(
      state
          .merge({'status': 'working'})
          .interactionFor(InteractionKind.approval, 12, 'turn-1'),
      isNotNull,
    );
    for (final patch in [
      {'revision': 8},
      {'runtimeBootId': 'runtime-2'},
      {'turnId': 'turn-2'},
      {'pendingInteractions': <JsonMap>[]},
      {
        'pendingInteractions': [descriptor(), descriptor()],
      },
    ]) {
      expect(
        state
            .merge(patch)
            .interactionFor(InteractionKind.approval, 12, 'turn-1'),
        isNull,
      );
    }
  });

  test('malformed and duplicate choices confer no authority', () {
    final entry = PendingInteraction.fromJson(
      descriptor(
        risk: 'future',
        decisions: [
          {...decision(), 'verification': 'future-verification'},
          decision(),
          {...decision(id: 'bad-flag'), 'available': 'true'},
          decision(id: 'wrong-kind', kind: 'answer'),
        ],
      ),
    )!;
    expect(entry.risk, isNull);
    expect(entry.decisions, isEmpty);
  });

  test(
    'approval envelope has no legacy decision and accepts only once',
    () async {
      final started = Completer<void>();
      final accepted = Completer<http.Response>();
      final h = hostWith(
        [descriptor()],
        handler: (_) {
          started.complete();
          return accepted.future;
        },
      );
      addTearDown(h.client.close);
      final context = await h.ready();
      final live = await h.client.live('s1');
      final approval = live.approvals.single;
      final selection = live
          .interactionFor(InteractionKind.approval, 12, 'turn-1')!
          .decisions
          .single;
      Future<ControlResult> submit() => h.client.approveInteraction(
        context,
        approval: approval,
        interactionDecision: selection,
      );
      final first = submit();
      await started.future;
      await expectLater(
        submit(),
        throwsA(apiError('control_in_flight', outcome: 'not-dispatched')),
      );
      accepted.complete(response({'accepted': true}));
      expect((await first).accepted, isTrue);
      await expectLater(
        submit(),
        throwsA(
          apiError('interaction_already_submitted', outcome: 'not-dispatched'),
        ),
      );
      final posts = h.requests.where(
        (request) => endpoint(request) == 'approve',
      );
      expect(posts, hasLength(1));
      expect(requestBody(posts.single), {
        'sessionId': 's1',
        'bootId': 'boot-fixture',
        'expectedRevision': 7,
        'turnId': 'turn-1',
        'approvalId': 12,
        'interactionDecisionId': 'choice:decline',
        'interactionRuntimeBootId': 'runtime-1',
        'requestId': '00000000-0000-4000-8000-000000000001',
      });
    },
  );

  test('legacy approval retains the original receipt envelope', () async {
    final h = Harness();
    addTearDown(h.client.close);
    final context = await h.ready();
    final approval = (await h.client.live('s1')).approvals.single;
    final decision = {'accept': <String, Object?>{}};
    Future<ControlResult> submit() =>
        h.client.approve(context, approval: approval, nativeDecision: decision);
    expect((await submit()).accepted, isTrue);
    await expectLater(
      submit(),
      throwsA(
        apiError('interaction_already_submitted', outcome: 'not-dispatched'),
      ),
    );
    final posts = h.requests.where((request) => endpoint(request) == 'approve');
    expect(posts, hasLength(1));
    expect(requestBody(posts.single), {
      'sessionId': 's1',
      'bootId': 'boot-fixture',
      'expectedRevision': 7,
      'turnId': 'turn-1',
      'approvalId': 12,
      'nativeDecision': decision,
      'requestId': '00000000-0000-4000-8000-000000000001',
    });
  });

  for (final verification in [
    null,
    'device-user-verification',
    'future-verification',
  ]) {
    test(
      'high-risk host allow remains available with ${verification ?? 'no'} verification metadata',
      () async {
        final offered = decision(
          id: 'choice:accept',
          kind: 'allow',
          verification: verification,
        );
        final high = descriptor(risk: 'high', decisions: [offered]);
        final h = hostWith([high]);
        addTearDown(h.client.close);
        final context = await h.ready();
        final live = await h.client.live('s1');
        final interaction = live.pendingInteractions.single;
        expect(interaction.risk?.level, InteractionRiskLevel.high);
        expect(interaction.decisions.single.available, isTrue);

        // Advisory metadata can differ from the snapshot used to select it.
        final selection = PendingInteraction.fromJson(
          descriptor(
            risk: 'high',
            decisions: [
              {...offered, 'verification': 'updated-metadata'},
            ],
          ),
        )!.decisions.single;
        final result = await h.client.approveInteraction(
          context,
          approval: live.approvals.single,
          interactionDecision: selection,
        );
        expect(result.accepted, isTrue);
        final body = requestBody(h.requests.last);
        expect(body['interactionDecisionId'], 'choice:accept');
        expect(body.containsKey('verification'), isFalse);
      },
    );
  }

  test(
    'new approvals reject unavailable choices and foreign bindings',
    () async {
      final high = descriptor(
        risk: 'high',
        decisions: [
          decision(id: 'choice:accept', kind: 'allow', available: false),
        ],
      );
      final h = hostWith([high]);
      addTearDown(h.client.close);
      final context = await h.ready();
      final live = await h.client.live('s1');
      Future<ControlResult> submit(InteractionDecision selection) =>
          h.client.approveInteraction(
            context,
            approval: live.approvals.single,
            interactionDecision: selection,
          );
      final denied = live.pendingInteractions.single.decisions.single;
      final staleAvailable = PendingInteraction.fromJson(
        descriptor(
          risk: 'high',
          decisions: [decision(id: 'choice:accept', kind: 'allow')],
        ),
      )!.decisions.single;
      for (final choice in [denied, staleAvailable]) {
        expect(
          () => submit(choice),
          throwsA(
            apiError(
              'interaction_decision_unavailable',
              outcome: 'not-dispatched',
            ),
          ),
        );
      }
      expect(
        () => submit(
          PendingInteraction.fromJson(
            descriptor(boot: 'other-boot'),
          )!.decisions.single,
        ),
        throwsA(apiError('interaction_expired', outcome: 'not-dispatched')),
      );
      expect(
        h.requests.where((request) => endpoint(request) == 'approve'),
        isEmpty,
      );
    },
  );

  test(
    'projected broad approval uses host availability and manual scope confirmation',
    () async {
      final choice = decision(
        id: 'choice:acceptForSession',
        kind: 'allow',
        scope: 'session',
      );
      final h = hostWith(
        [
          descriptor(risk: 'high', decisions: [choice]),
        ],
        access: {
          ...fixture('access'),
          'pendingInteractions': accessProjection,
          'device': {
            ...jsonObject(fixture('access')['device']),
            'extendedApproval': false,
          },
        },
      );
      addTearDown(h.client.close);
      final context = await h.ready();
      final live = await h.client.live('s1');
      Future<ControlResult> submit({bool confirmed = false}) =>
          h.client.approveInteraction(
            context,
            approval: live.approvals.single,
            interactionDecision:
                live.pendingInteractions.single.decisions.single,
            confirmExtendedScope: confirmed,
          );
      expect(
        submit,
        throwsA(
          apiError(
            'extended_scope_confirmation_required',
            outcome: 'not-dispatched',
          ),
        ),
      );
      expect(
        h.requests.where((request) => endpoint(request) == 'approve'),
        isEmpty,
      );
      expect((await submit(confirmed: true)).accepted, isTrue);
    },
  );

  test('an opaque native choice keeps its label and unknown scope', () async {
    const label = 'Resume with a note';
    final native = decision(
      id: 'choice:resume_with_note',
      kind: 'native',
      scope: 'unknown',
      label: label,
    );
    final h = hostWith([
      descriptor(decisions: [native]),
    ]);
    addTearDown(h.client.close);
    final context = await h.ready();
    final live = await h.client.live('s1');
    final choice = live.pendingInteractions.single.decisions.single;
    expect(choice.kind, InteractionDecisionKind.native);
    expect(choice.scope, InteractionScope.unknown);
    expect(choice.label, label);
    expect(choice.expandsScope, isFalse);
    final staleLabel = PendingInteraction.fromJson(
      descriptor(
        decisions: [
          {...native, 'label': 'A different operation'},
        ],
      ),
    )!.decisions.single;
    expect(
      () => h.client.approveInteraction(
        context,
        approval: live.approvals.single,
        interactionDecision: staleLabel,
      ),
      throwsA(
        apiError('interaction_decision_unavailable', outcome: 'not-dispatched'),
      ),
    );
    expect(
      h.requests.where((request) => endpoint(request) == 'approve'),
      isEmpty,
    );
    final result = await h.client.approveInteraction(
      context,
      approval: live.approvals.single,
      interactionDecision: choice,
    );
    expect(result.accepted, isTrue);
    final body = requestBody(h.requests.last);
    expect(body['interactionDecisionId'], 'choice:resume_with_note');
    expect(body.containsKey('label'), isFalse);
    expect(body.containsKey('scope'), isFalse);
  });

  test(
    'a definite expired response leaves the new snapshot actionable',
    () async {
      var posts = 0;
      final h = hostWith(
        [descriptor()],
        handler: (_) async {
          if (++posts == 1) {
            return response({
              'code': 'interaction_expired',
              'controlOutcome': 'not-dispatched',
            }, status: 409);
          }
          return response({'accepted': true});
        },
      );
      addTearDown(h.client.close);
      final context = await h.ready();
      final live = await h.client.live('s1');
      Future<ControlResult> submit() => h.client.approveInteraction(
        context,
        approval: live.approvals.single,
        interactionDecision: live.pendingInteractions.single.decisions.single,
      );
      await expectLater(
        submit(),
        throwsA(apiError('interaction_expired', outcome: 'not-dispatched')),
      );
      expect(posts, 1);
      expect(await h.client.pendingControls(), isEmpty);
      h.liveValue = {
        ...liveWith([descriptor(revision: 8)]),
        'revision': 8,
      };
      final refreshed = await h.client.live('s1');
      final result = await h.client.approveInteraction(
        ControlContext.from(h.client.accessState!, refreshed),
        approval: refreshed.approvals.single,
        interactionDecision:
            refreshed.pendingInteractions.single.decisions.single,
      );
      expect(result.accepted, isTrue);
      expect(requestBody(h.requests.last)['expectedRevision'], 8);
      expect(posts, 2);
    },
  );

  test(
    'unknown answer resolves by receipt with no secret stored or replay',
    () async {
      final questions = [
        {
          'id': 'secret',
          'question': 'Synthetic private question',
          'options': <JsonMap>[],
          'multiSelect': false,
          'allowCustom': true,
          'isSecret': true,
        },
      ];
      final questionDescriptor = descriptor(
        kind: 'question',
        requestId: 'q1',
        risk: 'low',
        questions: questions,
        decisions: [decision(id: 'answer', kind: 'answer')],
      );
      final h = hostWith(
        [questionDescriptor],
        live: {
          ...liveWith([questionDescriptor]),
          'questions': [
            {
              'requestId': 'q1',
              'turnId': 'turn-1',
              'supported': true,
              'questions': questions,
            },
          ],
        },
        handler: (request) async {
          if (endpoint(request) == 'answer') {
            return response({
              'code': 'outcome_unknown',
              'controlOutcome': 'unknown',
            }, status: 502);
          }
          return response({
            'found': true,
            'requestId': endpoint(request).split('/').last,
            'operation': 'answer',
            'sessionId': 's1',
            'status': 'accepted',
          });
        },
      );
      addTearDown(h.client.close);
      final context = await h.ready();
      final live = await h.client.live('s1');
      final entry = live.interactionFor(
        InteractionKind.question,
        'q1',
        'turn-1',
      )!;
      expect(entry.questions.single.isSecret, isTrue);
      Future<ControlResult> submit() => h.client.answerInteraction(
        context,
        question: live.questions.single,
        answers: {
          'secret': ['synthetic-sensitive-answer'],
        },
        interactionDecision: entry.decisions.single,
      );
      await expectLater(
        submit(),
        throwsA(apiError('outcome_unknown', outcome: 'unknown')),
      );
      final pending = await h.client.pendingControls();
      expect(pending, hasLength(1));
      expect(
        jsonEncode(pending.single.toJson()),
        isNot(contains('synthetic-sensitive-answer')),
      );
      await expectLater(
        submit(),
        throwsA(
          apiError('control_outcome_unconfirmed', outcome: 'not-dispatched'),
        ),
      );
      expect(await h.client.reconcilePending(), isEmpty);
      await expectLater(
        submit(),
        throwsA(
          apiError('interaction_already_submitted', outcome: 'not-dispatched'),
        ),
      );
      final posts = h.requests.where(
        (request) => endpoint(request) == 'answer',
      );
      expect(posts, hasLength(1));
      expect(requestBody(posts.single)['interactionDecisionId'], 'answer');
      expect(
        requestBody(posts.single)['interactionRuntimeBootId'],
        'runtime-1',
      );
    },
  );
}
