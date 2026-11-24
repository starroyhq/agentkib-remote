import 'dart:async';
import 'dart:convert';
import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/core/secret_store.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:crypto/crypto.dart';

class ContentMemoryStore implements SecretStore {
  final values = <String, String>{};
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    values.remove(key);
  }
}

Access contentAccess({
  bool approved = true,
  bool files = true,
  bool send = true,
  String scope = 'scope-a',
}) => Access.fromJson({
  'status': approved ? 'approved' : 'ended',
  'bootId': 'boot-a',
  'csrfToken': 'synthetic',
  'historySearch': true,
  'historySearchScope': scope,
  'device': {'id': 'device-a', 'name': 'test', 'files': files, 'send': send},
});
ArtifactEntry contentEntry([String id = 'file-a', String kind = 'text']) =>
    ArtifactEntry.fromJson({
      'id': id,
      'name': 'report.txt',
      'kind': 'file',
      'mime': 'text/plain',
      'size': 4,
      'revision': 'revision-a',
      'previewKind': kind,
    });
ArtifactTicket contentTicket({
  String url = 'https://preview.example.test/p/synthetic/report.txt',
  String revision = 'revision-a',
  String kind = 'image',
  int? expires,
}) => ArtifactTicket.fromJson({
  'url': url,
  'revision': revision,
  'kind': kind,
  'expiresAt': expires ?? DateTime.now().millisecondsSinceEpoch + 60000,
});
HistorySearchStatus contentStatus({
  String generation = 'index-a',
  bool enabled = true,
}) => HistorySearchStatus.fromJson({
  'enabled': enabled,
  'generation': generation,
  'coverage': {'ready': 1, 'total': 2, 'partial': 1},
});
HistoryLocation contentLocation([String record = 'record-a']) =>
    HistoryLocation(
      sessionId: 'session-a',
      recordId: record,
      chunkId: 'chunk-a',
      sourceRevision: 'source-a',
    );
HistoryLocatedRecord contentRecord([String text = 'Hello 😀\r\nworld']) =>
    HistoryLocatedRecord.fromJson({
      'location': contentLocation().json,
      'content': text,
      'contentHash': sha256.convert(utf8.encode(text)).toString(),
      'title': 'Synthetic conversation',
      'agent': 'codex',
      'kind': 'assistant',
      'workspaceId': 'workspace-a',
      'before': contentLocation('before').json,
      'after': contentLocation('after').json,
    });
HistorySearchHit contentHit([String record = 'record-a']) =>
    HistorySearchHit.fromJson({
      'location': contentLocation(record).json,
      'workspaceId': 'workspace-a',
      'agent': 'codex',
      'title': 'Synthetic conversation',
      'kind': 'assistant',
      'snippet': 'Hello result',
      'matchRanges': [
        [0, 5],
      ],
    });

const contentPatch = '''diff --git a/lib/hello.txt b/lib/hello.txt
index 1111111..2222222 100644
--- a/lib/hello.txt
+++ b/lib/hello.txt
@@ -1,2 +1,2 @@
 greeting
-world
+hello
''';

class ContentClient extends AgentKibClient {
  ContentClient()
    : super(
        connection: HostConnection.https(
          Uri.parse('https://control.example.test'),
        ),
      );
  Access identity = contentAccess();
  HistorySearchStatus index = contentStatus();
  Future<Access> Function()? readAccess;
  Future<ArtifactListing> Function(String?)? readFiles;
  Future<ArtifactPage> Function(String?)? readArtifacts;
  Future<ArtifactTicket> Function(bool)? readTicket;
  Future<String> Function()? readText;
  Future<HistorySearchResult> Function(HistorySearchQuery)? searchHistory;
  Future<GitDiff?> Function(String kind, String? oid)? readDiff;
  Future<HistoryLocatedRecord> Function(HistoryLocation)? locateHistory;
  Future<HistoryReferencesResult> Function(List<HistoryReference>)?
  resolveReferences;
  @override
  Access get accessState => identity;
  @override
  Future<Access> access() async =>
      identity = await (readAccess?.call() ?? Future.value(identity));
  @override
  Future<ArtifactListing> listFiles(
    String workspaceId, {
    String? directoryId,
  }) async => readFiles == null
      ? ArtifactListing.fromJson({
          'directoryId': 'root',
          'entries': [contentEntry().json],
        })
      : readFiles!(directoryId);
  @override
  Future<ArtifactPage> artifacts(
    String workspaceId,
    String sessionId, {
    String? cursor,
  }) async => readArtifacts == null
      ? ArtifactPage.fromJson({'artifacts': []})
      : readArtifacts!(cursor);
  @override
  Future<String> fileText(
    String workspaceId,
    String artifactId,
    String revision, {
    CancellationToken? cancellation,
  }) async => readText == null ? 'Synthetic file content' : readText!();
  @override
  Future<ArtifactTicket> artifactTicket(
    String workspaceId,
    String artifactId, {
    bool download = false,
    String? expectedRevision,
  }) async => readTicket == null ? contentTicket() : readTicket!(download);
  @override
  Future<GitDiff?> diff(
    String workspaceId, {
    String kind = 'worktree',
    String? oid,
    String? path,
    bool includeContext = false,
  }) async => readDiff == null
      ? GitDiff.fromJson({'patch': contentPatch, 'truncated': true})
      : readDiff!(kind, oid);
  @override
  Future<HistorySearchStatus> historyStatus() async => index;
  @override
  Future<HistorySearchResult> historySearch(
    HistorySearchQuery query, {
    CancellationToken? cancellation,
  }) async => searchHistory == null
      ? HistorySearchResult.fromJson({
          'hits': [contentHit().json],
          'status': index.json,
        })
      : searchHistory!(query);
  @override
  Future<HistoryLocatedRecord> historyLocate(
    HistoryLocation location, {
    CancellationToken? cancellation,
  }) async =>
      locateHistory == null ? contentRecord() : locateHistory!(location);
  @override
  Future<HistoryReferencesResult> historyReferences(
    List<HistoryReference> references,
  ) async => resolveReferences == null
      ? HistoryReferencesResult.fromJson({
          'references': [
            for (final r in references)
              {
                'reference': r.json,
                'content': contentRecord().content.substring(r.start, r.end),
              },
          ],
        })
      : resolveReferences!(references);
}

HostRepository contentHost(ContentClient client) =>
    HostRepository(ContentMemoryStore())
      ..client = client
      ..access = client.identity
      ..current = const SavedHost(
        address: 'https://control.example.test',
        name: 'Synthetic computer',
      )
      ..catalog = ConversationCatalog.fromJson({
        'workspaces': [
          {'id': 'workspace-a', 'name': 'Workspace'},
        ],
        'sessions': [
          {'id': 'session-a', 'workspace_id': 'workspace-a', 'agent': 'codex'},
        ],
      });
