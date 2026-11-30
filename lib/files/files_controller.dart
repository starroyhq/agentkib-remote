import 'package:agentkib_client/agentkib_client.dart';
import 'diff.dart';
import 'host_content_scope.dart';

class FileWorkspacesController extends HostContentScope {
  FileWorkspacesController(super.host) : super(history: false);
  List<WorkspaceSummary> workspaces = [];
  bool busy = false;
  bool loaded = false;
  int _request = 0;
  @override
  void clearPrivate() {
    _request++;
    workspaces = [];
    busy = false;
    loaded = false;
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
        loaded = true;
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

  /// The files of [patch].
  List<DiffFile> diffFiles = const [];
  Map<String, List<DiffLine>> diffContext = const {};
  bool get diffContextTruncated => switch (patch?.json['context']) {
    {'truncated': true} => diffContext.isNotEmpty,
    _ => false,
  };

  /// When the last diff arrived. Set with a null [patch], the workspace is
  /// not a Git repository.
  DateTime? diffAt;

  /// When the last folder listing arrived.
  DateTime? entriesAt;

  /// When the last artifact page arrived.
  DateTime? artifactsAt;
  String? _directoryId;
  (String, String?)? _diffSource;
  bool busy = false;
  int _request = 0;
  @override
  void clearPrivate() {
    _request++;
    listing = null;
    artifacts = [];
    cursor = null;
    patch = null;
    diffFiles = const [];
    diffContext = const {};
    diffAt = null;
    entriesAt = null;
    artifactsAt = null;
    _directoryId = null;
    _diffSource = null;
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
    if (_directoryId != directoryId) {
      _directoryId = directoryId;
      listing = null;
      entriesAt = null;
    }
    final result = await client!.listFiles(
      workspaceId,
      directoryId: directoryId,
    );
    if (await _accept(request)) {
      listing = result;
      entriesAt = DateTime.now();
    }
  });
  Future<void> loadArtifacts({bool more = false}) => _load((request) async {
    if (sessionId == null || more && cursor == null) return;
    final result = await client!.artifacts(
      workspaceId,
      sessionId!,
      cursor: more ? cursor : null,
    );
    if (await _accept(request)) {
      artifacts = {
        if (more)
          for (final entry in artifacts) entry.id: entry,
        for (final entry in result.artifacts) entry.id: entry,
      }.values.toList();
      cursor = result.nextCursor;
      artifactsAt = DateTime.now();
    }
  });
  Future<void> loadDiff({String kind = 'worktree', String? oid}) => _load((
    request,
  ) async {
    if (_diffSource != (kind, oid)) {
      _diffSource = (kind, oid);
      patch = null;
      diffFiles = const [];
      diffContext = const {};
      diffAt = null;
    }
    final result = await client!.diff(
      workspaceId,
      kind: kind,
      oid: oid,
      includeContext: true,
    );
    if (await _accept(request)) {
      patch = result;
      diffFiles = result == null ? const [] : parseUnifiedDiff(result.patch);
      diffContext = const {};
      if (result != null &&
          !result.truncated &&
          !result.binary &&
          !result.submodule &&
          !result.encodingLossy) {
        diffContext = parseDiffContext(result.json['context']);
      }
      diffAt = DateTime.now();
    }
  });
}
