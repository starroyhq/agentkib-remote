import 'package:agentkib_client/agentkib_client.dart';
import 'host_content_scope.dart';

class FileWorkspacesController extends HostContentScope {
  FileWorkspacesController(super.host) : super(history: false);
  List<WorkspaceSummary> workspaces = [];
  bool busy = false;
  int _request = 0;
  @override
  void clearPrivate() {
    _request++;
    workspaces = [];
    busy = false;
    error = null;
  }

  Future<void> load() async {
    if (!current) {
      invalidate();
      return;
    }
    final request = ++_request;
    busy = true;
    error = null;
    changed();
    try {
      final result = await client!.fileWorkspaces();
      if (request == _request && await verifyAccess() && request == _request) {
        workspaces = result;
      }
    } catch (e) {
      if (request == _request) fail(e);
    } finally {
      if (request == _request && !disposed) {
        busy = false;
        changed();
      }
    }
  }
}

class FilesController extends HostContentScope {
  FilesController(super.host, {required this.workspaceId, this.sessionId})
    : super(history: false);
  final String workspaceId;
  final String? sessionId;
  ArtifactListing? listing;
  List<ArtifactEntry> artifacts = [];
  String? cursor;
  GitDiff? patch;
  bool busy = false;
  int _request = 0;
  @override
  void clearPrivate() {
    _request++;
    listing = null;
    artifacts = [];
    cursor = null;
    patch = null;
    busy = false;
    error = null;
  }

  Future<void> _load(Future<void> Function(int) action) async {
    if (!current) {
      invalidate();
      return;
    }
    final request = ++_request;
    busy = true;
    error = null;
    changed();
    try {
      await action(request);
    } catch (e) {
      if (request == _request) fail(e);
    } finally {
      if (request == _request && !disposed) {
        busy = false;
        changed();
      }
    }
  }

  Future<bool> _accept(int request) async =>
      request == _request && await verifyAccess() && request == _request;
  Future<void> list({String? directoryId}) => _load((request) async {
    listing = null;
    final result = await client!.listFiles(
      workspaceId,
      directoryId: directoryId,
    );
    if (await _accept(request)) listing = result;
  });
  Future<void> loadArtifacts({bool more = false}) => _load((request) async {
    if (sessionId == null || more && cursor == null) return;
    if (!more) {
      artifacts = [];
      cursor = null;
    }
    final result = await client!.artifacts(
      workspaceId,
      sessionId!,
      cursor: more ? cursor : null,
    );
    if (await _accept(request)) {
      artifacts = {
        for (final entry in [...artifacts, ...result.artifacts])
          entry.id: entry,
      }.values.toList();
      cursor = result.nextCursor;
    }
  });
  Future<void> loadDiff({String kind = 'worktree', String? oid}) =>
      _load((request) async {
        patch = null;
        final result = await client!.diff(workspaceId, kind: kind, oid: oid);
        if (await _accept(request)) patch = result;
      });
}
