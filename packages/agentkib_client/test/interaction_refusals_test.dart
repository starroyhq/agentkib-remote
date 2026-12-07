import 'dart:convert';
import 'dart:io';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:test/test.dart';

import 'support.dart';

JsonMap _questionJson() => {
  'requestId': 'q-refusal',
  'turnId': 'turn-r',
  'method': 'claude/AskUserQuestion',
  'supported': true,
  'questions': [
    {
      'id': 'q1',
      'header': 'Gate',
      'question': 'Continue?',
      'multiSelect': false,
      'allowCustom': false,
      'options': [
        {'label': 'Continue'},
        {'label': 'Pause'},
      ],
    },
  ],
};

void main() {
  final source = jsonObject(
    jsonDecode(File('fixtures/interaction-refusals.json').readAsStringSync()),
  );
  final scenarios = (source['scenarios']! as List).map(jsonObject).toList();
  final registeredCodes = AgentKibRemoteContract.remoteErrorCodes.values.toSet();
  final registeredOutcomes =
      AgentKibRemoteContract.remoteControlOutcomes.values.toSet();

  test('every refusal fixture entry uses registered remote-contract values', () {
    expect(scenarios, isNotEmpty);
    for (final scenario in scenarios) {
      final res = jsonObject(scenario['response']);
      final error = res['error']! as String;
      final reason = res['reason'] as String?;
      final outcome = res['controlOutcome']! as String;
      expect(
        registeredCodes,
        contains(error),
        reason: '${scenario['id']} error "$error" is not in remote_protocol.g.dart',
      );
      if (reason != null) {
        expect(
          registeredCodes,
          contains(reason),
          reason: '${scenario['id']} reason "$reason" is not in remote_protocol.g.dart',
        );
      }
      expect(
        registeredOutcomes,
        contains(outcome),
        reason: '${scenario['id']} controlOutcome "$outcome" is not registered',
      );
    }
  });

  for (final scenario in scenarios) {
    test('client parses ${scenario['id']} without automatic retries', () async {
      final res = jsonObject(scenario['response']);
      final expected = jsonObject(scenario['expected']);
      final questionJson = _questionJson();
      final question = UserQuestionRequest.fromJson(questionJson);
      var posts = 0;
      String? sentRequestId;

      final h = Harness(
        live: {
          ...fixture('live'),
          'status': 'waiting-input',
          'turnId': 'turn-r',
          'questions': [questionJson],
        },
        handler: (request) async {
          expect(endpoint(request), 'answer');
          posts++;
          sentRequestId = requestBody(request)['requestId'] as String?;
          return response(
            {
              'error': res['error'],
              if (res['reason'] != null) 'reason': res['reason'],
              'controlOutcome': res['controlOutcome'],
            },
            status: res['httpStatus']! as int,
          );
        },
      );
      addTearDown(h.client.close);

      final context = await h.ready();
      h.requests.clear();

      ApiException? caught;
      try {
        await h.client.answer(
          context,
          question: question,
          answers: const {
            'q1': ['Continue'],
          },
        );
      } on ApiException catch (error) {
        caught = error;
      }

      expect(caught, isNotNull);
      expect(caught!.code, res['error']);
      expect(caught.reason, res['reason']);
      expect(caught.controlOutcome, res['controlOutcome']);
      expect(caught.statusCode, res['httpStatus']);
      expect(sentRequestId, isNotNull);
      expect(caught.requestId, sentRequestId);
      expect(caught.outcomeUnknown, expected['reconcileOnly'] == true);
      expect(posts, 1 + (expected['automaticRetries']! as int));
    });
  }
}
