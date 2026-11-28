import 'dart:convert';
import 'dart:io';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:http/http.dart' as http;
import 'package:test/test.dart';

import 'support.dart';

void main() {
  final contractFixture = jsonObject(
    jsonDecode(File('fixtures/remote-contract.json').readAsStringSync()),
  );
  final sample = jsonObject(contractFixture['projectAgentAssignment']);

  test(
    'gates Worker assignment on access projectAgentAssignmentVersion == 1 and device grants',
    () {
      final absent = Access.fromJson({
        'status': 'approved',
        'protocolVersion': 2,
        'csrfToken': 'csrf',
        'bootId': 'boot',
        'device': {
          'id': 'phone',
          'name': 'Phone',
          'accessMode': 'full',
          'send': true,
          'manage': true,
          'advancedControl': true,
          'settings': true,
          'approve': true,
        },
      });
      expect(absent.projectAgentAssignmentVersion, isNull);
      expect(absent.supportsProjectAgentAssignment, isFalse);
      expect(mayAssignProjectAgentWorkers(absent), isFalse);

      final futureVersion = Access.fromJson({
        ...absent.toJson(),
        'projectAgentAssignmentVersion': 2,
      });
      expect(futureVersion.projectAgentAssignmentVersion, 2);
      expect(futureVersion.supportsProjectAgentAssignment, isFalse);
      expect(mayAssignProjectAgentWorkers(futureVersion), isFalse);

      final enabled = Access.fromJson({
        ...absent.toJson(),
        'projectAgentAssignmentVersion': 1,
      });
      expect(enabled.supportsProjectAgentAssignment, isTrue);
      expect(mayAssignProjectAgentWorkers(enabled), isTrue);

      final missingSettings = Access.fromJson({
        ...enabled.toJson(),
        'device': {
          ...enabled.device!.toJson(),
          'settings': false,
        },
      });
      expect(mayAssignProjectAgentWorkers(missingSettings), isFalse);

      final scopedMode = Access.fromJson({
        ...enabled.toJson(),
        'device': {
          ...enabled.device!.toJson(),
          'accessMode': 'scoped',
        },
      });
      expect(mayAssignProjectAgentWorkers(scopedMode), isFalse);

      final missingApprove = Access.fromJson({
        ...enabled.toJson(),
        'device': {
          ...enabled.device!.toJson(),
          'approve': false,
        },
      });
      final leadWithoutApprovals = ProjectAgent.fromJson({
        'sessionId': 'lead',
        'scope': {'approvals': <String>[]},
      });
      final leadWithApprovals = ProjectAgent.fromJson({
        'sessionId': 'lead',
        'scope': {'approvals': ['command']},
      });
      expect(
        mayAssignProjectAgentWorkers(
          missingApprove,
          lead: leadWithoutApprovals,
        ),
        isTrue,
      );
      expect(
        mayAssignProjectAgentWorkers(missingApprove, lead: leadWithApprovals),
        isFalse,
      );
    },
  );

  test(
    'lists candidates via GET and assigns via POST with protocol header and query operation',
    () async {
      final requests = <(String, Uri, Map<String, String>, JsonMap?)>[];
      final h = Harness(
        access: {
          ...fixture('access'),
          'projectAgentAssignmentVersion': 1,
        },
        handler: (request) async {
          requests.add((
            request.method,
            request.url,
            request.headers,
            request.method == 'POST' ? requestBody(request) : null,
          ));
          if (request.method == 'GET') {
            return response(jsonObject(sample['options']));
          }
          return response(jsonObject(sample['assigned']));
        },
      );
      addTearDown(h.client.closeAndWait);
      await h.client.connect();
      expect(h.client.accessState?.supportsProjectAgentAssignment, isTrue);

      final options = await h.client.projectAgentAssignmentOptions(
        'lead with space',
      );
      expect(options.capable, isTrue);
      expect(options.remaining, 2);
      expect(options.candidates, hasLength(3));

      final read = requests.last;
      expect(read.$1, 'GET');
      expect(read.$2.path, endsWith('/managed/project-agent'));
      expect(read.$2.queryParameters, {
        'operation': 'lead-assignment-options',
        'sessionId': 'lead with space',
      });
      expect(read.$4, isNull);

      final assigned = await h.client.assignProjectAgentWorkers(
        'lead with space',
        ['example-new-worker'],
      );
      expect(assigned.controlOutcome, 'accepted');
      expect(assigned.capable, isTrue);
      expect(assigned.lead?.workers.single.sessionId, 'example-new-worker');

      final write = requests.last;
      expect(write.$1, 'POST');
      expect(write.$2.path, endsWith('/managed/project-agent'));
      expect(write.$2.queryParameters, {'operation': 'lead-assign-workers'});
      expect(
        write.$3[AgentKibRemoteContract.remoteHeaders['protocol']!],
        '${AgentKibRemoteContract.conversationProtocolVersion}',
      );
      expect(write.$4, {
        'operation': 'lead-assign-workers',
        'sessionId': 'lead with space',
        'workers': ['example-new-worker'],
      });
    },
  );

  test(
    'preserves not-dispatched refusals and treats unconfirmed, missing-outcome, and transport failures as unknown without retry',
    () async {
      var posts = 0;
      late Future<http.Response> Function() nextPost;
      final h = Harness(
        access: {
          ...fixture('access'),
          'projectAgentAssignmentVersion': 1,
        },
        handler: (request) async {
          if (request.method == 'POST' &&
              request.url.path.endsWith('/managed/project-agent')) {
            posts++;
            return nextPost();
          }
          return response(jsonObject(sample['options']));
        },
      );
      addTearDown(h.client.closeAndWait);
      await h.client.connect();

      // 1. Confirmed not-dispatched (403 permission_denied)
      nextPost = () async => response(
        jsonObject(sample['refused']),
        status: 403,
      );
      await expectLater(
        () => h.client.assignProjectAgentWorkers('lead', ['w1']),
        throwsA(
          isA<ApiException>()
              .having((e) => e.statusCode, 'statusCode', 403)
              .having((e) => e.code, 'code', 'permission_denied')
              .having((e) => e.controlOutcome, 'controlOutcome', 'not-dispatched')
              .having((e) => e.outcomeUnknown, 'outcomeUnknown', isFalse),
        ),
      );
      expect(posts, 1);

      // 2. Confirmed not-dispatched with structured reason (409 worker-limit-reached)
      nextPost = () async => response(
        {
          'error': 'project_agent_failed',
          'reason': 'worker-limit-reached',
          'controlOutcome': 'not-dispatched',
        },
        status: 409,
      );
      await expectLater(
        () => h.client.assignProjectAgentWorkers('lead', ['w1']),
        throwsA(
          isA<ApiException>()
              .having((e) => e.statusCode, 'statusCode', 409)
              .having((e) => e.reason, 'reason', 'worker-limit-reached')
              .having((e) => e.controlOutcome, 'controlOutcome', 'not-dispatched'),
        ),
      );
      expect(posts, 2);

      // 3. Explicit unknown outcome (409 access_changed)
      nextPost = () async => response(
        jsonObject(sample['unconfirmed']),
        status: 409,
      );
      await expectLater(
        () => h.client.assignProjectAgentWorkers('lead', ['w1']),
        throwsA(
          isA<ApiException>()
              .having((e) => e.statusCode, 'statusCode', 409)
              .having((e) => e.code, 'code', 'access_changed')
              .having((e) => e.controlOutcome, 'controlOutcome', 'unknown')
              .having((e) => e.outcomeUnknown, 'outcomeUnknown', isTrue),
        ),
      );
      expect(posts, 3);

      // 4. Missing controlOutcome on HTTP 502 -> unknown
      nextPost = () async => response(
        {'error': 'request_failed'},
        status: 502,
      );
      await expectLater(
        () => h.client.assignProjectAgentWorkers('lead', ['w1']),
        throwsA(
          isA<ApiException>()
              .having((e) => e.statusCode, 'statusCode', 502)
              .having((e) => e.code, 'code', 'request_failed')
              .having((e) => e.controlOutcome, 'controlOutcome', 'unknown')
              .having((e) => e.outcomeUnknown, 'outcomeUnknown', isTrue),
        ),
      );
      expect(posts, 4);

      // 5. HTTP 200 without controlOutcome: "accepted" -> outcome_unknown
      final missingOutcome = {...jsonObject(sample['assigned'])}
        ..remove('controlOutcome');
      nextPost = () async => response(missingOutcome);
      await expectLater(
        () => h.client.assignProjectAgentWorkers('lead', ['w1']),
        throwsA(
          isA<ApiException>()
              .having((e) => e.statusCode, 'statusCode', 502)
              .having((e) => e.code, 'code', 'outcome_unknown')
              .having((e) => e.controlOutcome, 'controlOutcome', 'unknown')
              .having((e) => e.outcomeUnknown, 'outcomeUnknown', isTrue),
        ),
      );
      expect(posts, 5);

      // 6. Transport failure mid-flight -> unknown, zero automatic replay
      nextPost = () async => throw Exception('socket closed');
      await expectLater(
        () => h.client.assignProjectAgentWorkers('lead', ['w1']),
        throwsA(
          isA<ApiException>()
              .having((e) => e.controlOutcome, 'controlOutcome', 'unknown')
              .having((e) => e.outcomeUnknown, 'outcomeUnknown', isTrue),
        ),
      );
      expect(posts, 6);
    },
  );

  test(
    'rejects malformed options and invalid worker lists locally as not-dispatched',
    () async {
      var calls = 0;
      final h = Harness(
        access: {
          ...fixture('access'),
          'projectAgentAssignmentVersion': 1,
        },
        handler: (_) async {
          calls++;
          return response({
            'capable': true,
            'remaining': -1,
            'candidates': <Object?>[],
          });
        },
      );
      addTearDown(h.client.closeAndWait);
      await h.client.connect();

      await expectLater(
        () => h.client.projectAgentAssignmentOptions('lead'),
        throwsA(
          isA<ApiException>().having((e) => e.code, 'code', 'invalid_response'),
        ),
      );
      expect(calls, 1);

      // Empty, duplicate, and >10 worker lists fail before sending.
      for (final invalid in [
        <String>[],
        ['w1', 'w1'],
        List.generate(11, (i) => 'w$i'),
      ]) {
        await expectLater(
          () => h.client.assignProjectAgentWorkers('lead', invalid),
          throwsA(
            isA<ApiException>()
                .having((e) => e.code, 'code', 'invalid_input')
                .having(
                  (e) => e.controlOutcome,
                  'controlOutcome',
                  'not-dispatched',
                ),
          ),
        );
      }
      expect(calls, 1);
    },
  );
}
