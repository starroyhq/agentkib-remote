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

  test(
    'same-boot replacement question is not blocked by pending or accepted original question',
    () async {
      JsonMap makeQuestion(String prompt) => {
        'requestId': 'q1',
        'turnId': 'turn-1',
        'method': 'item/tool/requestUserInput',
        'supported': true,
        'questions': [
          {
            'id': 'choice',
            'question': prompt,
            'options': [
              {'label': 'Yes'},
              {'label': 'No'},
            ],
            'multiSelect': false,
            'allowCustom': false,
          },
        ],
      };

      JsonMap liveForQuestion(JsonMap question, int revision) {
        final d = descriptor(
          kind: 'question',
          requestId: 'q1',
          revision: revision,
          risk: 'low',
          questions: question['questions']! as List<Object?>,
          decisions: [decision(id: 'answer', kind: 'answer')],
        );
        return {
          ...liveWith([d]),
          'revision': revision,
          'questions': [question],
        };
      }

      final qOld = makeQuestion('Original question?');
      final qNew = makeQuestion('Replacement question?');
      final qThird = makeQuestion('Third replacement question?');

      var answerCalls = 0;
      final h = hostWith(
        const [],
        live: liveForQuestion(qOld, 7),
        handler: (request) async {
          if (endpoint(request) == 'answer') {
            answerCalls++;
            if (answerCalls == 1) {
              return response({
                'code': 'outcome_unknown',
                'controlOutcome': 'unknown',
              }, status: 502);
            }
            return response({'accepted': true});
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

      // 1. Original question returns outcome_unknown -> pending in client store.
      await h.ready();
      final liveOld = await h.client.live('s1');
      final entryOld = liveOld.interactionFor(
        InteractionKind.question,
        'q1',
        'turn-1',
      )!;
      await expectLater(
        h.client.answerInteraction(
          ControlContext.from(h.client.accessState!, liveOld),
          question: liveOld.questions.single,
          answers: const {
            'choice': ['Yes'],
          },
          interactionDecision: entryOld.decisions.single,
        ),
        throwsA(apiError('outcome_unknown', outcome: 'unknown')),
      );
      expect(answerCalls, 1);

      // Duplicate submission of the SAME original question stays blocked.
      await expectLater(
        h.client.answerInteraction(
          ControlContext.from(h.client.accessState!, liveOld),
          question: liveOld.questions.single,
          answers: const {
            'choice': ['Yes'],
          },
          interactionDecision: entryOld.decisions.single,
        ),
        throwsA(
          apiError('control_outcome_unconfirmed', outcome: 'not-dispatched'),
        ),
      );
      expect(answerCalls, 1);

      // 2. Same-boot replacement question reuses (runtimeBootId, turnId,
      // requestId, method) with a different body. While qOld is STILL pending,
      // qNew MUST be allowed to submit a real POST /answer.
      h.liveValue = liveForQuestion(qNew, 8);
      final liveNew = await h.client.live('s1');
      final entryNew = liveNew.interactionFor(
        InteractionKind.question,
        'q1',
        'turn-1',
      )!;
      final newResult = await h.client.answerInteraction(
        ControlContext.from(h.client.accessState!, liveNew),
        question: liveNew.questions.single,
        answers: const {
          'choice': ['No'],
        },
        interactionDecision: entryNew.decisions.single,
      );
      expect(newResult.accepted, isTrue);
      expect(answerCalls, 2);

      // 3. Reconcile qOld as accepted. Re-submitting qOld must stay blocked as
      // interaction_already_submitted, while a third distinct replacement body
      // on the same IDs MUST still submit a real POST /answer.
      expect(await h.client.reconcilePending(), isEmpty);

      h.liveValue = liveForQuestion(qOld, 9);
      final liveOldAgain = await h.client.live('s1');
      final entryOldAgain = liveOldAgain.interactionFor(
        InteractionKind.question,
        'q1',
        'turn-1',
      )!;
      await expectLater(
        h.client.answerInteraction(
          ControlContext.from(h.client.accessState!, liveOldAgain),
          question: liveOldAgain.questions.single,
          answers: const {
            'choice': ['Yes'],
          },
          interactionDecision: entryOldAgain.decisions.single,
        ),
        throwsA(
          apiError('interaction_already_submitted', outcome: 'not-dispatched'),
        ),
      );
      expect(answerCalls, 2);

      h.liveValue = liveForQuestion(qThird, 10);
      final liveThird = await h.client.live('s1');
      final entryThird = liveThird.interactionFor(
        InteractionKind.question,
        'q1',
        'turn-1',
      )!;
      final thirdResult = await h.client.answerInteraction(
        ControlContext.from(h.client.accessState!, liveThird),
        question: liveThird.questions.single,
        answers: const {
          'choice': ['Yes'],
        },
        interactionDecision: entryThird.decisions.single,
      );
      expect(thirdResult.accepted, isTrue);
      expect(answerCalls, 3);
    },
  );

  test(
    'same-boot replacement approval is not blocked by pending or accepted original approval',
    () async {
      JsonMap liveForApproval(String command, int revision) {
        final baseLive = fixture('live');
        final baseApproval = jsonObject(
          (baseLive['approvals']! as List<Object?>).single,
        );
        final approval = {...baseApproval, 'command': command};
        final d = descriptor(
          kind: 'approval',
          requestId: 12,
          revision: revision,
          decisions: [decision()],
        );
        return {
          ...liveWith([d]),
          'revision': revision,
          'approvals': [approval],
        };
      }

      var approveCalls = 0;
      final h = hostWith(
        const [],
        live: liveForApproval('echo old', 7),
        handler: (request) async {
          if (endpoint(request) == 'approve') {
            approveCalls++;
            if (approveCalls == 1) {
              return response({
                'code': 'outcome_unknown',
                'controlOutcome': 'unknown',
              }, status: 502);
            }
            return response({'accepted': true});
          }
          return response({
            'found': true,
            'requestId': endpoint(request).split('/').last,
            'operation': 'approve',
            'sessionId': 's1',
            'status': 'accepted',
          });
        },
      );
      addTearDown(h.client.close);

      await h.ready();
      final liveOld = await h.client.live('s1');
      await expectLater(
        h.client.approveInteraction(
          ControlContext.from(h.client.accessState!, liveOld),
          approval: liveOld.approvals.single,
          interactionDecision:
              liveOld.pendingInteractions.single.decisions.single,
        ),
        throwsA(apiError('outcome_unknown', outcome: 'unknown')),
      );
      expect(approveCalls, 1);

      // Same-boot replacement approval with different payload succeeds while
      // original approval receipt is pending.
      h.liveValue = liveForApproval('echo replacement', 8);
      final liveNew = await h.client.live('s1');
      final result = await h.client.approveInteraction(
        ControlContext.from(h.client.accessState!, liveNew),
        approval: liveNew.approvals.single,
        interactionDecision:
            liveNew.pendingInteractions.single.decisions.single,
      );
      expect(result.accepted, isTrue);
      expect(approveCalls, 2);

      // Reconcile original approval as accepted; original stays blocked while a
      // third distinct approval succeeds.
      expect(await h.client.reconcilePending(), isEmpty);
      h.liveValue = liveForApproval('echo third', 9);
      final liveThird = await h.client.live('s1');
      final thirdResult = await h.client.approveInteraction(
        ControlContext.from(h.client.accessState!, liveThird),
        approval: liveThird.approvals.single,
        interactionDecision:
            liveThird.pendingInteractions.single.decisions.single,
      );
      expect(thirdResult.accepted, isTrue);
      expect(approveCalls, 3);
    },
  );

  test(
    'reconcilePending retains failed receipt for retry and continues reconciling other pending controls',
    () async {
      final questions = [
        {
          'requestId': 'q-a',
          'turnId': 'turn-1',
          'method': 'item/tool/requestUserInput',
          'supported': true,
          'questions': [
            {
              'id': 'a',
              'question': 'First?',
              'options': [
                {'label': 'Yes'},
              ],
              'multiSelect': false,
              'allowCustom': false,
            },
          ],
        },
        {
          'requestId': 'q-b',
          'turnId': 'turn-1',
          'method': 'item/tool/requestUserInput',
          'supported': true,
          'questions': [
            {
              'id': 'b',
              'question': 'Second?',
              'options': [
                {'label': 'No'},
              ],
              'multiSelect': false,
              'allowCustom': false,
            },
          ],
        },
      ];

      var failFirstReceipt = true;
      final receiptRequests = <String>[];
      late String firstRequestId;
      late String secondRequestId;
      final h = Harness(
        live: {...fixture('live'), 'runtimeBootId': 'runtime-1', 'questions': questions},
        handler: (request) async {
          if (endpoint(request) == 'answer') {
            return response({
              'code': 'outcome_unknown',
              'controlOutcome': 'unknown',
            }, status: 502);
          }
          if (endpoint(request).startsWith('requests/')) {
            final id = endpoint(request).split('/').last;
            receiptRequests.add(id);
            if (id == firstRequestId && failFirstReceipt) {
              return response({'code': 'server_busy'}, status: 503);
            }
            return response({
              'found': true,
              'requestId': id,
              'operation': 'answer',
              'sessionId': 's1',
              'status': 'accepted',
            });
          }
          return response({'accepted': true});
        },
      );
      addTearDown(h.client.close);

      final context = await h.ready();
      final live = await h.client.live('s1');
      await expectLater(
        h.client.answer(
          context,
          question: live.questions[0],
          answers: const {
            'a': ['Yes'],
          },
        ),
        throwsA(apiError('outcome_unknown', outcome: 'unknown')),
      );
      await expectLater(
        h.client.answer(
          context,
          question: live.questions[1],
          answers: const {
            'b': ['No'],
          },
        ),
        throwsA(apiError('outcome_unknown', outcome: 'unknown')),
      );
      final pendingBefore = await h.client.pendingControls();
      expect(pendingBefore, hasLength(2));
      firstRequestId = pendingBefore[0].requestId;
      secondRequestId = pendingBefore[1].requestId;

      // First receipt fails with 503; second receipt MUST still be reconciled,
      // and first MUST remain in pendingControls for later retry.
      final remaining = await h.client.reconcilePending();
      expect(receiptRequests, [firstRequestId, secondRequestId]);
      expect(remaining.map((entry) => entry.requestId), [firstRequestId]);

      // Once the host recovers, retrying reconcilePending settles the retained
      // receipt cleanly.
      failFirstReceipt = false;
      expect(await h.client.reconcilePending(), isEmpty);
    },
  );
}
