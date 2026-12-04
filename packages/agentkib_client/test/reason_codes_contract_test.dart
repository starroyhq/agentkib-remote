import 'package:agentkib_client/agentkib_client.dart';
import 'package:test/test.dart';

void main() {
  test(
    'ConversationCatalog decodes optional complete, incompleteSources, and sourceIssues while ignoring antigravity-acp-disabled',
    () {
      final legacy = ConversationCatalog.fromJson({
        'sessions': <Object?>[],
        'indexEnabled': true,
      });
      expect(legacy.complete, isNull);
      expect(legacy.incompleteSources, isEmpty);
      expect(legacy.sourceIssues, isEmpty);

      final partial = ConversationCatalog.fromJson({
        'complete': false,
        'incompleteSources': [
          {'workspaceId': 'w1', 'agent': 'devin'},
        ],
        'sourceIssues': [
          {
            'workspaceId': 'w1',
            'agent': 'devin',
            'reasons': ['devin-source-busy', 'devin-source-unavailable'],
          },
          {
            'workspaceId': 'w1',
            'agent': 'antigravity',
            'reasons': ['antigravity-acp-disabled'],
          },
        ],
        'sessions': <Object?>[],
        'indexEnabled': true,
      });
      expect(partial.complete, isFalse);
      expect(partial.incompleteSources, hasLength(1));
      expect(partial.incompleteSources.single.workspaceId, 'w1');
      expect(partial.incompleteSources.single.agent, 'devin');
      expect(partial.sourceIssues, hasLength(1));
      expect(partial.sourceIssues.single.agent, 'devin');
      expect(partial.sourceIssues.single.reasons, [
        'devin-source-busy',
        'devin-source-unavailable',
      ]);
    },
  );

  test(
    'Directory scan progress requires every incomplete source to opt in',
    () {
      const progress = {
        'workspaceId': 'allowed',
        'agent': 'codex',
        'progressOnly': true,
      };
      const legacy = {'workspaceId': 'allowed', 'agent': 'devin'};
      ConversationCatalog partial(List<JsonMap> scopes) =>
          ConversationCatalog.fromJson({
            'complete': false,
            'incompleteSources': scopes,
            'sessions': <Object?>[],
          });

      expect(partial([progress]).incompleteSources.single.progressOnly, isTrue);
      expect(partial([progress]).hasOnlyScanProgress, isTrue);
      expect(partial([legacy]).incompleteSources.single.progressOnly, isFalse);
      expect(partial([legacy]).hasOnlyScanProgress, isFalse);
      expect(partial([progress, legacy]).hasOnlyScanProgress, isFalse);
      expect(partial([]).hasOnlyScanProgress, isFalse);
      expect(
        partial([
          {...progress, 'progressOnly': 'true'},
        ]).hasOnlyScanProgress,
        isFalse,
      );
    },
  );

  test(
    'ConversationHistory retains DSH warnings when offline and clears them on fresh recovery read',
    () {
      final history = ConversationHistory();
      history.mergePage(
        ConversationEventPage.fromJson({
          'events': [
            {'id': 'm1', 'kind': 'user-message', 'content': 'cached'},
          ],
          'next_cursor': 'c1',
          'warnings': ['dsh-history-unavailable'],
        }),
      );
      expect(history.items, hasLength(1));
      expect(history.warnings, ['dsh-history-unavailable']);

      // Older page warnings accumulate while paging backward.
      history.mergePage(
        ConversationEventPage.fromJson({
          'events': [
            {'id': 'm0', 'kind': 'user-message', 'content': 'older'},
          ],
          'warnings': ['dsh-history-timeout'],
        }),
        older: true,
      );
      expect(
        history.warnings,
        containsAll(['dsh-history-unavailable', 'dsh-history-timeout']),
      );

      // Fresh recovery read with empty warnings clears stale warnings (D08).
      history.mergePage(
        ConversationEventPage.fromJson({
          'events': [
            {'id': 'm1', 'kind': 'user-message', 'content': 'cached'},
          ],
          'warnings': <String>[],
        }),
      );
      expect(history.warnings, isEmpty);
    },
  );
}
