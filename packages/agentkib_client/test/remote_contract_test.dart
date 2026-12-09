import 'dart:convert';
import 'dart:io';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:test/test.dart';

void main() {
  final fixture = jsonObject(
    jsonDecode(File('fixtures/remote-contract.json').readAsStringSync()),
  );
  const versions = AgentKibRemoteContract.remoteVersions;
  const features = AgentKibRemoteContract.remoteFeatureVersions;
  const capabilities = AgentKibRemoteContract.remoteCapabilities;

  test('shared message limit is optional on approved access', () {
    final access = jsonObject(fixture['access']);
    final old = Access.fromJson(jsonObject(access['approved']));
    final current = Access.fromJson(
      jsonObject(access['approvedWithMessageTextLimit']),
    );
    expect(old.messageTextLimitBytes, isNull);
    expect(
      current.messageTextLimitBytes,
      AgentKibRemoteContract.sessionMessageLimits['bytes'],
    );
    expect(validMessage('简体中文' * 50000, access: old), isFalse);
    expect(validMessage('简体中文' * 50000, access: current), isTrue);
  });

  test(
    'shared info responses advertise separate discovery and conversation versions',
    () {
      expect(
        fixture['contractVersion'],
        AgentKibRemoteContract.remoteContractVersion,
      );
      expect(
        AgentKibRemoteContract.protocolVersion,
        versions['runtime']!['minimum'],
      );
      final conversationVersion =
          AgentKibRemoteContract.conversationProtocolVersion;
      expect(conversationVersion, versions['conversation']!['minimum']);
      final discovery = versions['hostDiscovery']!;
      final infoCapabilities = jsonObject(capabilities['info']);

      final info = jsonObject(fixture['info']);
      for (final transport in ['local', 'lan']) {
        final sample = jsonObject(info[transport]);
        final parsed = HostInfo.fromJson(sample);
        expect(parsed.compatible, isTrue);
        expect(parsed.transport, transport);
        expect(parsed.protocolVersion, discovery['advertised']);
        expect(parsed.conversationProtocolVersion, conversationVersion);
        expect(parsed.capabilities[infoCapabilities['read']], isTrue);
        expect(parsed.capabilities[infoCapabilities['send']], isA<bool>());
        expect(parsed.capabilities[infoCapabilities['approve']], isA<bool>());

        final old = HostInfo.fromJson(
          {...sample}..remove('conversationProtocolVersion'),
        );
        final incompatible = HostInfo.fromJson({
          ...sample,
          'conversationProtocolVersion': conversationVersion + 1,
        });
        expect(old.compatible, isFalse);
        expect(incompatible.compatible, isFalse);
      }
    },
  );

  test(
    'shared access responses decode pairing and registered feature versions',
    () {
      final access = jsonObject(fixture['access']);
      final accessCapabilities = jsonObject(capabilities['access']);
      for (final status in ['unpaired', 'approved', 'approvedWithAnswerNotes']) {
        final sample = jsonObject(access[status]);
        final parsed = Access.fromJson(sample);
        final expectedStatus =
            status == 'approvedWithAnswerNotes' ? 'approved' : status;
        expect(parsed.status, expectedStatus);
        expect(parsed.approved, expectedStatus == 'approved');
        expect(parsed.csrfToken, isNotEmpty);
        expect(parsed.bootId, isNotEmpty);
        expect(
          parsed.protocolVersion,
          AgentKibRemoteContract.conversationProtocolVersion,
        );
        expect(parsed.readStateVersion, features['readStateVersion']);
        if (parsed.approved) {
          if (status == 'approved') {
            expect(
              parsed.readStateMarkVersion,
              features['readStateMarkVersion'],
            );
            expect(parsed.supportsReadStateMark, isTrue);
          } else {
            expect(parsed.readStateMarkVersion, isNull);
            expect(parsed.supportsReadStateMark, isFalse);
          }
          expect(parsed.device?.send, isTrue);
          expect(parsed.device?.approve, isTrue);
          expect(parsed.taskSummaryVersion, features['taskSummaryVersion']);
          if (status == 'approvedWithAnswerNotes') {
            expect(parsed.answerNotesVersion, features['answerNotesVersion']);
            expect(parsed.supportsAnswerNotes, isTrue);
          } else {
            expect(parsed.answerNotesVersion, isNull);
            expect(parsed.supportsAnswerNotes, isFalse);
          }
          expect(parsed.pendingInteractions, isNotNull);
          expect(
            jsonObject(
              sample[accessCapabilities['pendingInteractions']],
            )['version'],
            features['pendingInteractions'],
          );
        } else {
          expect(parsed.device, isNull);
          expect(parsed.answerNotesVersion, isNull);
          expect(parsed.supportsAnswerNotes, isFalse);
          expect(parsed.pendingInteractions, isNull);
        }
      }
    },
  );

  test('shared error responses cover every declared HTTP and IPC shape', () {
    const contract = AgentKibRemoteContract.remoteErrorContract;
    const codes = AgentKibRemoteContract.remoteErrorCodes;
    final errors = jsonObject(fixture['errors']);
    expect(errors.keys, unorderedEquals(contract.keys));
    expect(codes.keys, unorderedEquals(contract.keys));
    expect(codes.values.toSet(), hasLength(codes.length));

    for (final name in contract.keys) {
      final spec = jsonObject(contract[name]);
      final sample = jsonObject(errors[name]);
      final code = codes[name]!;
      expect(spec['code'], code, reason: name);
      final http = spec['http'];
      if (http != null) {
        final httpSpec = jsonObject(http);
        final reasonFor = httpSpec['reasonFor'];
        final bodySchema = httpSpec['body'];
        expect(
          bodySchema,
          anyOf(isNull, 'UserTodoMutationResult'),
          reason: name,
        );
        expect(sample['http'], {
          'status': httpSpec['status'],
          'body': {
            if (bodySchema == 'UserTodoMutationResult') 'accepted': false,
            'error': reasonFor is String ? reasonFor : code,
            if (reasonFor is String || bodySchema == 'UserTodoMutationResult')
              'reason': code,
          },
        }, reason: name);
        expect(
          sample['httpStatusOverrides'],
          httpSpec['overrides'],
          reason: name,
        );
      } else {
        expect(sample['http'], isNull, reason: name);
        expect(sample['httpStatusOverrides'], isNull, reason: name);
      }

      final ipc = jsonObject(spec['ipc']);
      _expectIpc(ipc, sample['ipc'], code, name);
      final additional = jsonObject(ipc['additional'] ?? const {});
      final examples = jsonObject(sample['additionalIpc'] ?? const {});
      expect(examples.keys, unorderedEquals(additional.keys), reason: name);
      for (final variant in additional.keys) {
        _expectIpc(
          jsonObject(additional[variant]),
          examples[variant],
          code,
          '$name/$variant',
        );
      }
    }
  });

  test(
    'shared compaction boundary fixtures decode against timeline contract',
    () {
      final examples = jsonObject(
        jsonDecode(
          File(
            'fixtures/conversation-compaction-boundaries.json',
          ).readAsStringSync(),
        ),
      );
      final spec = jsonObject(
        AgentKibRemoteContract.remoteConversationEvents['compactionBoundary'],
      );
      final kind = spec['kind'] as String;
      final triggerField = spec['triggerField'] as String;
      final triggers = (spec['triggers'] as List).cast<String>();
      final declaredKinds = {
        for (final entry
            in AgentKibRemoteContract.remoteConversationEvents.values)
          entry['kind'] as String,
      };

      final seenTriggers = <String>[];
      for (final agentKey in ['claudeCode', 'codex']) {
        final page = ConversationEventPage.fromJson(
          jsonObject(examples[agentKey]),
        );
        expect(page.events, isNotEmpty);
        for (var i = 0; i < page.events.length; i++) {
          final item = page.events[i];
          expect(declaredKinds, contains(item.kind));
          if (item.kind != kind) {
            expect(item.isCompactionBoundary, isFalse);
            expect(item.compactionTrigger, isNull);
            expect(item.json.containsKey(triggerField), isFalse);
            continue;
          }
          expect(item.isCompactionBoundary, isTrue);
          expect(item.content, isEmpty);
          expect(item.attachmentCount, 0);
          expect(item.truncated, isFalse);
          expect(item.timestamp, isNotNull);
          expect(
            page.events[i - 1].timestamp!.isBefore(item.timestamp!),
            isTrue,
          );
          expect(
            item.timestamp!.isBefore(page.events[i + 1].timestamp!),
            isTrue,
          );
          expect(item.compactionTrigger, isNotNull);
          seenTriggers.add(item.compactionTrigger!);
        }
      }
      expect(seenTriggers, triggers);
    },
  );

  test(
    'shared worker report fixtures decode against optional worker_reports contract',
    () {
      final samples = ConversationEventPage.fromJson(
        jsonObject(
          jsonDecode(File('fixtures/worker-reports.json').readAsStringSync()),
        ),
      );
      const contract = AgentKibRemoteContract.remoteWorkerReportContract;
      expect(contract['optional'], isTrue);
      expect(contract['field'], 'worker_reports');
      final eventKind = contract['eventKind'] as String;
      final schema = jsonObject(contract['schema']);
      final defs = jsonObject(schema[r'$defs']);
      final declaredKinds =
          (jsonObject(defs['WorkerReportKind'])['enum'] as List).cast<String>();
      final waitingItemKinds =
          (jsonObject(
                    jsonObject(
                      defs['WorkerReportWaitingItem'],
                    )['properties'],
                  )['kind']
                  as Map)['enum']
              as List;

      final coveredKinds = <String>{};
      final deliveries = <String>{};
      for (final item in samples.events) {
        final report = item.workerReports;
        if (report == null) {
          expect(item.id, 'message-without-delivery');
          expect(item.content, startsWith('[AgentKib report]'));
          continue;
        }
        expect(item.kind, eventKind);
        expect(deliveries.add(report.reportId), isTrue);
        expect(report.parts, isNotEmpty);
        expect(
          jsonEncode(report.toJson()),
          isNot(matches(RegExp(r'\[AgentKib report(?:\]| ID:)|Use worker_read'))),
        );
        for (final part in report.parts) {
          coveredKinds.add(part.kind);
          expect(part.workerSessionId, isNotEmpty);
          expect(part.workerName, isNotEmpty);
          expect(part.agent, isNotEmpty);
          expect(part.occurredAt, isNotNull);
          if (part.durationMs != null) {
            expect(part.durationMs, greaterThanOrEqualTo(0));
          }
          for (final waiting in part.waitingItems) {
            expect(waitingItemKinds, contains(waiting.kind));
            expect(waiting.summary, isNotEmpty);
          }
        }
      }

      expect(coveredKinds, unorderedEquals(declaredKinds));
      final batch = samples.events
          .firstWhere((item) => item.id == 'batch-mixed')
          .workerReports!;
      expect(batch.omittedDetails, isTrue);
      expect(batch.parts.length, greaterThan(1));
      expect(batch.parts.any((part) => part.requiresUser), isTrue);
      expect(
        samples.events.any((item) => item.workerReports == null),
        isTrue,
      );
    },
  );

  test(
    'shared question preview fixture decodes live preview, notes sanitization, and history notes',
    () {
      const contract = AgentKibRemoteContract.remoteSessionQuestionContract;
      expect(
        jsonObject(jsonObject(contract['option'])['properties']),
        contains('preview'),
      );
      expect(
        jsonObject(jsonObject(contract['reply'])['properties']),
        contains('answerNotes'),
      );

      final sample = jsonObject(
        jsonDecode(
          File('fixtures/session-question-preview.json').readAsStringSync(),
        ),
      );
      final live = UserQuestionRequest.fromJson(jsonObject(sample['live']));
      expect(live.supported, isTrue);
      expect(live.questions, hasLength(1));
      final liveQuestion = live.questions.single;
      expect(liveQuestion.options, hasLength(2));
      expect(
        liveQuestion.options.first.preview,
        'Open\n  Review draft\nDone\n  Merge update',
      );
      expect(liveQuestion.options.last.preview, isNull);

      final withNotes = jsonObject(sample['answerWithNotes']);
      final answers = {
        for (final entry in jsonObject(withNotes['answers']).entries)
          entry.key: (entry.value as List).cast<String>(),
      };
      final rawNotes = {
        for (final entry in jsonObject(withNotes['answerNotes']).entries)
          entry.key: entry.value as String,
      };
      expect(
        sanitizeAnswerNotes(live, answers, rawNotes),
        rawNotes,
      );
      expect(
        sanitizeAnswerNotes(live, {liveQuestion.id: ['By date']}, rawNotes),
        isNull,
      );
      expect(
        sanitizeAnswerNotes(live, answers, {liveQuestion.id: '   '}),
        isNull,
      );

      final history = ConversationQuestionnaire.fromJson(
        jsonObject(sample['history']),
      );
      expect(history.status, 'answered');
      final historyQuestion = history.questions.single;
      expect(
        historyQuestion.options.first.preview,
        'Open\n  Review draft\nDone\n  Merge update',
      );
      expect(historyQuestion.answer?.selected, ['By status']);
      expect(
        historyQuestion.answer?.preview,
        'Open\n  Review draft\nDone\n  Merge update',
      );
      expect(historyQuestion.answer?.notes, 'Put open entries first.');
    },
  );

  test(
    'shared sent attachment fixture decodes current structured attachments and previous host fallback',
    () {
      const contract = AgentKibRemoteContract.remoteSentAttachmentContract;
      expect(contract['optional'], isTrue);
      expect(contract['field'], 'attachments');
      expect(contract['eventKind'], 'user-message');

      final sample = jsonObject(
        jsonDecode(
          File('fixtures/conversation-sent-attachments.json').readAsStringSync(),
        ),
      );
      final current = ConversationEventPage.fromJson(
        jsonObject(sample['current']),
      );
      expect(current.events, hasLength(2));

      final withAttachments = current.events[0];
      expect(withAttachments.id, 'user-message-with-attachments');
      expect(withAttachments.attachmentCount, 3);
      expect(withAttachments.attachments, hasLength(3));
      expect(withAttachments.attachments[0].name, 'screenshot.png');
      expect(withAttachments.attachments[0].kind, 'image');
      expect(withAttachments.attachments[0].mimeType, 'image/png');
      expect(withAttachments.attachments[0].size, 58317);
      expect(withAttachments.attachments[0].available, isTrue);
      expect(
        withAttachments.attachments[0].imageId,
        'session-image-v1-00000000-0000-4000-8000-000000000001',
      );
      expect(withAttachments.attachments[1].name, 'log.txt');
      expect(withAttachments.attachments[1].kind, 'file');
      expect(withAttachments.attachments[1].size, 122);
      expect(withAttachments.attachments[1].available, isTrue);
      expect(withAttachments.attachments[1].imageId, isNull);
      expect(withAttachments.attachments[2].name, 'older-screenshot.png');
      expect(withAttachments.attachments[2].kind, 'image');
      expect(withAttachments.attachments[2].available, isFalse);
      expect(withAttachments.attachments[2].imageId, isNull);

      final nativeImage = current.events[1];
      expect(nativeImage.id, 'user-message-with-native-image');
      expect(nativeImage.attachments, isEmpty);
      expect(nativeImage.images, hasLength(1));

      final previous = ConversationEventPage.fromJson(
        jsonObject(sample['previous']),
      );
      expect(previous.events, hasLength(1));
      expect(previous.events.single.attachments, isEmpty);
      expect(previous.events.single.attachmentCount, 0);

      // Attachment-only user message with empty text is not treated as blank.
      final attachmentOnly = ConversationItem.fromJson({
        'id': 'user-attachment-only',
        'kind': 'user-message',
        'content': '',
        'attachment_count': 0,
        'attachments': [
          {
            'name': 'report.pdf',
            'kind': 'file',
            'mimeType': 'application/pdf',
            'size': 2048,
            'available': true,
          },
        ],
        'truncated': false,
      });
      expect(isHiddenBlankMessage(attachmentOnly), isFalse);
    },
  );

  test(
    'shared project agent assignment fixture decodes access gate, options, and three outcomes',
    () {
      const contract =
          AgentKibRemoteContract.remoteProjectAgentAssignmentContract;
      expect(contract['optionsOperation'], 'lead-assignment-options');
      expect(contract['assignOperation'], 'lead-assign-workers');
      expect(contract['assignSuccessOutcome'], 'accepted');

      final access = jsonObject(fixture['access']);
      final enabled = Access.fromJson(
        jsonObject(access['approvedWithProjectAgentAssignment']),
      );
      expect(
        enabled.projectAgentAssignmentVersion,
        features['projectAgentAssignmentVersion'],
      );
      expect(enabled.supportsProjectAgentAssignment, isTrue);
      // Read-only device in fixture can view options but cannot assign.
      expect(mayAssignProjectAgentWorkers(enabled), isFalse);

      final legacy = Access.fromJson(jsonObject(access['approved']));
      expect(legacy.projectAgentAssignmentVersion, isNull);
      expect(legacy.supportsProjectAgentAssignment, isFalse);

      final sample = jsonObject(fixture['projectAgentAssignment']);
      expect(
        jsonObject(sample['optionsQuery'])['operation'],
        contract['optionsOperation'],
      );
      expect(
        jsonObject(sample['assignQuery'])['operation'],
        contract['assignOperation'],
      );
      expect(
        jsonObject(sample['assign'])['operation'],
        contract['assignOperation'],
      );

      final options = ProjectAgentAssignmentOptions.fromJson(
        jsonObject(sample['options']),
      );
      expect(options.capable, isTrue);
      expect(options.remaining, 2);
      expect(options.eligibility?.executionSide, 'agentkib');
      expect(options.eligibility?.availability.available, isTrue);
      expect(options.eligibility?.toolsReady, isNull);
      expect(options.candidates, hasLength(5));
      expect(options.candidates.map((candidate) => candidate.agent), [
        'codex',
        'claude-code',
        'devin',
        'devin',
        'codex',
      ]);
      expect(
        ProjectAgentAssignmentCandidate.fromJson({
          'sessionId': 'example-legacy-worker',
        }).agent,
        isNull,
      );
      expect(options.candidates[0].sessionId, 'example-new-worker');
      expect(options.candidates[0].selectable, isTrue);
      expect(options.candidates[0].assigned, isFalse);
      expect(options.candidates[1].sessionId, 'example-disconnected-worker');
      expect(options.candidates[1].reason, 'worker-terminal-disconnected');
      expect(options.candidates[1].selectable, isFalse);
      expect(
        options.candidates[1].eligibility?.availability.available,
        isFalse,
      );
      expect(options.candidates[2].sessionId, 'example-devin-untrusted');
      expect(options.candidates[2].reason, 'devin-workspace-untrusted');
      expect(options.candidates[2].selectable, isFalse);
      expect(options.candidates[3].sessionId, 'example-devin-trust-unverified');
      expect(options.candidates[3].reason, 'devin-workspace-trust-unverified');
      expect(options.candidates[3].selectable, isFalse);
      expect(options.candidates[4].sessionId, 'example-assigned-worker');
      expect(options.candidates[4].assigned, isTrue);
      expect(options.candidates[4].selectable, isFalse);

      final assigned = ProjectAgentAssignWorkersResult.fromJson(
        jsonObject(sample['assigned']),
      );
      expect(assigned.controlOutcome, contract['assignSuccessOutcome']);
      expect(assigned.capable, isTrue);
      expect(assigned.lead?.sessionId, 'example-lead');
      expect(assigned.lead?.workers.single.sessionId, 'example-new-worker');

      expect(
        jsonObject(sample['refused'])['controlOutcome'],
        AgentKibRemoteContract.remoteControlOutcomes['notDispatched'],
      );
      expect(
        jsonObject(sample['unconfirmed'])['controlOutcome'],
        AgentKibRemoteContract.remoteControlOutcomes['unknown'],
      );
    },
  );

  test(
    'generated contract and fixture stay synced with upstream sendQueueVersion, outline/summary, and interactionHandledElsewhere',
    () {
      expect(features['sendQueueVersion'], 1);
      final accessCapabilities = jsonObject(capabilities['access']);
      expect(accessCapabilities['sessionHistoryOutline'], 'sessionHistoryOutline');
      expect(accessCapabilities['sessionSummary'], 'sessionSummary');
      expect(
        AgentKibRemoteContract.remoteErrorCodes['interactionHandledElsewhere'],
        'interaction-handled-elsewhere',
      );
      final errors = jsonObject(fixture['errors']);
      expect(
        jsonObject(jsonObject(errors['interactionHandledElsewhere'])['http']),
        {
          'status': 409,
          'body': {
            'error': 'interaction_expired',
            'reason': 'interaction-handled-elsewhere',
          },
        },
      );
      expect(jsonObject(fixture['sendQueue']), isNotEmpty);
    },
  );
}

void _expectIpc(JsonMap spec, Object? sample, String code, String name) {
  switch (spec['kind']) {
    case 'none':
      expect(sample, isNull, reason: name);
    case 'transport':
      expect(sample, {'error': code}, reason: name);
    case 'rpc':
      final error = jsonObject(jsonObject(sample)['error']);
      expect(error['code'], spec['rpcCode'], reason: name);
      if (spec['detail'] case final String detail) {
        expect(error['data'], {'detail': detail}, reason: name);
      }
    case 'result':
      expect(jsonObject(sample)['result'], {
        spec['field']: spec['reason'],
        'status': ?spec['status'],
      }, reason: name);
    default:
      fail('Unsupported IPC response shape for $name');
  }
}
