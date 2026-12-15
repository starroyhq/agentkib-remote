import 'dart:convert';
import 'dart:io';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/conversations/worker_display_name.dart';
import 'package:agentkib_remote/conversations/worker_identity_case.dart'
    as unicode;
import 'package:agentkib_remote/l10n/app_localizations.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

// Copied verbatim from packages/session-ui/test/fixtures in the desktop repo.
final _fixture = jsonObject(
  jsonDecode(
    File('test/fixtures/worker-identity-unicode.json').readAsStringSync(),
  ),
);
final _strings = lookupAppLocalizations(const Locale('en'));

List<WorkerDisplayInfo> _resolve(List<JsonMap> peers) {
  final catalog = ConversationCatalog.fromJson({
    'sessions': [
      for (final peer in peers)
        {
          'id': peer['sessionId'],
          'title': peer['title'],
          'workspace_id': 'w',
          'agent': 'codex',
          'availability': 'readable',
        },
    ],
    'workspaces': [
      {'id': 'w', 'name': 'Review', 'path': '/fixture'},
    ],
  });
  return resolveWorkerDisplayGroup(
    [
      for (final peer in peers)
        (
          sessionId: peer['sessionId'] as String,
          fallbackName: 'worker',
          roleLabel: peer['roleLabel'] as String?,
        ),
    ],
    strings: _strings,
    catalog: catalog,
  );
}

String _localizedTitle(JsonMap group, Object? title) =>
    title == group['untitled'] ? _strings.untitledSession : title as String;

void main() {
  test('generated Dart tables match the shared Unicode snapshot digest', () {
    // Key order matches computeWorkerIdentityDataSha256 in the TS/Dart generator.
    final canonical = jsonEncode({
      'unicodeVersion': unicode.workerIdentityUnicodeVersion,
      'ecmaWhitespace': unicode.workerIdentityEcmaWhitespace,
      'unconditionalLowercase': unicode.workerIdentityUnconditionalLowercase,
      'finalSigma': {
        'codePoint': unicode.workerIdentityFinalSigmaCodePoint,
        'finalLower': unicode.workerIdentityFinalSigmaFinalLower,
        'nonFinalLower': unicode.workerIdentityFinalSigmaNonFinalLower,
      },
      'lowercaseRuns': unicode.workerIdentityLowercaseRuns,
      'pureCasedRanges': unicode.workerIdentityPureCasedRanges,
      'caseIgnorableRanges': unicode.workerIdentityCaseIgnorableRanges,
    });
    expect(_fixture['schemaVersion'], 1);
    expect(unicode.workerIdentityUnicodeVersion, _fixture['unicodeVersion']);
    expect(
      unicode.workerIdentityGeneratorVersion,
      _fixture['generatorVersion'],
    );
    expect(unicode.workerIdentityDataSha256, _fixture['dataSha256']);
    expect(
      sha256.convert(utf8.encode(canonical)).toString(),
      _fixture['dataSha256'],
    );
  });

  for (final entry in (_fixture['normalizationCases'] as List).map(
    jsonObject,
  )) {
    test('normalize ${entry['id']}', () {
      final input = entry['input'] as String;
      expect(unicode.trimEcmaWhitespace(input), entry['expectedTrimmed']);
      expect(normalizeWorkerIdentityKey(input), entry['expectedKey']);
    });
  }

  for (final entry in (_fixture['untitledTitleCases'] as List).map(
    jsonObject,
  )) {
    test('title ${entry['id']}', () {
      final row = _resolve([
        {'sessionId': 'title-0001', 'title': entry['title']},
      ]).single;
      expect(row.displayName, _localizedTitle(entry, entry['expectedTitle']));
    });
  }

  for (final group in (_fixture['identityCollisionCases'] as List).map(
    jsonObject,
  )) {
    test('collision ${group['id']}', () {
      final peers = (group['peers'] as List).map(jsonObject).toList();
      final rows = _resolve(peers);
      expect(rows, hasLength(peers.length));
      for (final (index, peer) in peers.indexed) {
        final row = rows[index];
        final title = _localizedTitle(group, peer['expectedDisplayName']);
        expect(row.baseName, title);

        // #985 uses equality. P30 containment hides QA inside NEL + QA + NEL,
        // so both rows have an empty visible role and need their own suffix.
        final nel =
            group['id'] == 'nel-preserved-prevents-false-dedupe' &&
            peers.first['expectedRoleLabel'] == 'QA';
        final role = nel ? null : peer['expectedRoleLabel'];
        final suffix = nel
            ? ['cccc', 'dddd'][index]
            : peer['expectedDisambiguator'];
        expect(row.visibleRoleLabel, role);
        expect(row.disambiguator, suffix);
        expect(row.displayName, suffix == null ? title : '$title · $suffix');
      }
    });
  }

  test(
    'Worker titles preserve NEL without changing regular session titles',
    () {
      const wrapped = '\u0085QA\u0085';
      expect(displaySessionTitle(wrapped, _strings.untitledSession), 'QA');
      final rows = _resolve([
        {'sessionId': 'row-0001', 'title': wrapped},
        {'sessionId': 'row-0002', 'title': 'QA'},
      ]);
      expect(rows.map((row) => row.displayName), [wrapped, 'QA']);
    },
  );

  test('NEL never exposes internal title wrappers', () {
    final rows = _resolve([
      {'sessionId': 'row-0001', 'title': '\u0085<path>hidden'},
      {
        'sessionId': 'row-0002',
        'title': '<content>\n## My request:\n\u0085<path>hidden',
      },
      {
        'sessionId': 'row-0003',
        'title': '<content>\n## My request:\n\u0085QA\u0085',
      },
    ]);
    expect(rows[0].baseName, _strings.untitledSession);
    expect(rows[1].baseName, _strings.untitledSession);
    expect(rows[2].baseName, '\u0085QA\u0085');
  });
}
