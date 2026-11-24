import 'dart:async';
import 'dart:typed_data';
import 'package:agentkib_client/agentkib_client.dart';
import 'artifact_preview_bridge.dart';
import 'artifact_transport.dart';
import 'host_content_scope.dart';

class ArtifactPreviewController extends HostContentScope {
  ArtifactPreviewController(
    super.host, {
    required this.workspaceId,
    required this.entry,
    ArtifactTransport? transport,
  }) : transport =
           transport ??
           ArtifactTransport(client: host.client?.createPreviewHttpClient()),
       super(history: false);
  final String workspaceId;
  final ArtifactEntry entry;
  final ArtifactTransport transport;
  String? text;

  /// The computer shows text up to 1 MiB; a larger text file is not shown
  /// but still downloads, to open in another app, save or share.
  bool textTooLarge = false;
  Uint8List? bytes;
  ArtifactTicket? ticket;
  ArtifactPreviewBridge? bridge;
  bool busy = false, exporting = false;
  int loadedBytes = 0;
  int? totalBytes;
  int _request = 0;
  Timer? _expiry, _renewal, _resumeRetry;
  CancellationToken? _cancel;
  bool _foreground = true;
  bool _resumeContent = false;
  Uri? get previewUrl => bridge?.wrapperUrl;
  bool get usesContentBridge => ticket != null && _usesBridge(ticket!);
  @override
  void clearPrivate() {
    _request++;
    _cancel?.cancel();
    _expiry?.cancel();
    _renewal?.cancel();
    _resumeRetry?.cancel();
    final previous = bridge;
    bridge = null;
    if (previous != null) unawaited(previous.close());
    text = null;
    textTooLarge = false;
    bytes = null;
    ticket = null;
    busy = exporting = false;
    error = null;
  }

  Future<void> load() async {
    if (!current) {
      invalidate();
      return;
    }
    if (!_foreground) return;
    clearPrivate();
    final request = _request;
    final cancel = _cancel = CancellationToken();
    busy = true;
    changed();
    try {
      if (entry.size > artifactByteLimit) {
        if (await verifyAccess() && request == _request) {
          throw const ApiException('artifact_too_large');
        }
        return;
      }
      if (entry.previewKind == 'text') {
        String? result;
        try {
          result = await client!.fileText(
            workspaceId,
            entry.id,
            entry.revision,
            cancellation: cancel,
          );
        } on ApiException catch (e) {
          if (e.code != 'artifact_too_large') rethrow;
        }
        if (request == _request &&
            await verifyAccess() &&
            request == _request) {
          text = result;
          textTooLarge = result == null;
        }
      } else {
        final result = await client!.artifactTicket(
          workspaceId,
          entry.id,
          expectedRevision: entry.revision,
        );
        if (!current || request != _request) return;
        validateArtifactTicket(
          result,
          client!.connection.baseUri,
          entry.revision,
        );
        Uint8List? data;
        if (!_usesBridge(result) &&
            ['image', 'video', 'audio'].contains(result.kind)) {
          data = await transport.download(result.url, cancellation: cancel);
        }
        if (request != _request ||
            !await verifyAccess() ||
            request != _request) {
          return;
        }
        validateArtifactTicket(
          result,
          client!.connection.baseUri,
          entry.revision,
        );
        if (_usesBridge(result) && !await _openBridge(result, request)) return;
        bytes = data;
        _acceptTicket(result, request);
      }
    } catch (e) {
      await _readFailed(e, request, cancel);
    } finally {
      if (request == _request && !disposed) {
        busy = false;
        changed();
      }
    }
  }

  bool _usesBridge(ArtifactTicket value) =>
      value.kind == 'html' ||
      value.kind == 'image' &&
          entry.mime.split(';').first.trim() == 'image/svg+xml';

  Future<bool> _openBridge(ArtifactTicket value, int request) async {
    final next = await ArtifactPreviewBridge.start(
      ticket: value,
      transport: transport,
      controlOrigin: client!.connection.baseUri,
      isCurrent: () => current && _foreground,
      entryMime: entry.mime,
      entrySize: entry.size,
    );
    if (!current || !_foreground || request != _request) {
      await next.close();
      return false;
    }
    final previous = bridge;
    bridge = next;
    if (previous != null) await previous.close();
    return current && _foreground && request == _request;
  }

  /// Recreate only the local presentation after backgrounding. A network route
  /// change does not replace the bridge or discard the document's live state.
  Future<void> setForeground(bool value) async {
    if (disposed || _foreground == value) return;
    _foreground = value;
    setVerificationActive(value);
    if (!value) {
      _resumeContent = busy || ticket != null || text != null;
      _request++;
      _cancel?.cancel();
      _renewal?.cancel();
      _resumeRetry?.cancel();
      busy = exporting = false;
      final previous = bridge;
      bridge = null;
      changed();
      if (previous != null) await previous.close();
      return;
    }
    await _restoreForeground();
  }

  Future<void> _restoreForeground() async {
    if (!current || !_foreground) return;
    final request = _request;
    if (!await verifyAccess()) {
      if (current && _foreground && request == _request && _resumeContent) {
        _resumeRetry?.cancel();
        _resumeRetry = Timer(
          const Duration(seconds: 2),
          () => unawaited(_restoreForeground()),
        );
      }
      return;
    }
    if (!_foreground || request != _request) return;
    if (!_resumeContent) return;
    _resumeContent = false;
    final retained = ticket;
    if (retained == null || !retained.expiresAt.isAfter(DateTime.now())) {
      if (text == null) await load();
      return;
    }
    try {
      if (_usesBridge(retained) && !await _openBridge(retained, request)) {
        return;
      }
      _acceptTicket(retained, request);
      error = null;
      changed();
    } catch (e) {
      if (request == _request && current) fail(e);
    }
  }

  Future<void> _readFailed(
    Object value,
    int request,
    CancellationToken cancel,
  ) async {
    if (request != _request || cancel.isCancelled || disposed) return;
    if (value is ArtifactDownloadException) {
      // Preview-origin 401/403 concerns a ticket. Only the control API can
      // establish that this host authorization was revoked.
      if ([401, 403].contains(value.statusCode) && !await verifyAccess()) {
        return;
      }
      if (request != _request || cancel.isCancelled || !current) return;
      error = value;
      changed();
    } else {
      fail(value);
    }
  }

  void _acceptTicket(ArtifactTicket value, int request) {
    ticket = value;
    _expiry?.cancel();
    _renewal?.cancel();
    final remaining = value.expiresAt.difference(DateTime.now());
    _expiry = Timer(remaining, () {
      if (!disposed && identical(ticket, value)) {
        clearPrivate();
        error = const ApiException('artifact_expired');
        changed();
      }
    });
    if (!_foreground) return;
    final delay = remaining - const Duration(seconds: 30);
    _renewal = Timer(
      delay < const Duration(seconds: 1) ? const Duration(seconds: 1) : delay,
      () => unawaited(_renew(request)),
    );
  }

  Future<void> _renew(int request) async {
    if (!current || !_foreground || request != _request || ticket == null) {
      return;
    }
    try {
      final next = await client!.artifactTicket(
        workspaceId,
        entry.id,
        expectedRevision: entry.revision,
      );
      if (!current ||
          request != _request ||
          !await verifyAccess() ||
          request != _request) {
        return;
      }
      validateArtifactTicket(next, client!.connection.baseUri, entry.revision);
      if (next.kind != ticket?.kind) {
        throw const ApiException('artifact_changed');
      }
      bridge?.renew(next);
      _acceptTicket(next, request);
      changed();
    } catch (e) {
      if (!current || request != _request) return;
      if (e is ApiException &&
          ([401, 403, 404, 409, 410].contains(e.statusCode) ||
              [
                'artifact_changed',
                'artifact_expired',
                'invalid_preview_url',
                'invalid_preview_manifest',
                'preview_host_update_required',
              ].contains(e.code))) {
        clearPrivate();
        fail(e);
      } else if (ticket?.expiresAt.isAfter(DateTime.now()) == true) {
        // Issuing a preview ticket is a safe read. The old ticket remains
        // usable only until its original expiry while the network recovers.
        _renewal = Timer(
          const Duration(seconds: 2),
          () => unawaited(_renew(request)),
        );
      }
    }
  }

  Future<Uint8List?> download() async {
    if (!current ||
        !_foreground ||
        exporting ||
        entry.size > artifactByteLimit) {
      if (entry.size > artifactByteLimit) {
        error = const ApiException('artifact_too_large');
        changed();
      }
      return null;
    }
    final request = _request;
    final cancel = _cancel = CancellationToken();
    exporting = true;
    error = null;
    loadedBytes = 0;
    totalBytes = null;
    changed();
    try {
      final result = await client!.artifactTicket(
        workspaceId,
        entry.id,
        download: true,
        expectedRevision: entry.revision,
      );
      if (!current || request != _request) return null;
      validateArtifactTicket(
        result,
        client!.connection.baseUri,
        entry.revision,
        requireHtmlBundle: false,
      );
      final data = await transport.download(
        result.url,
        cancellation: cancel,
        progress: (count, total) {
          if (current && request == _request) {
            loadedBytes = count;
            totalBytes = total;
            changed();
          }
        },
      );
      if (request != _request || !await verifyAccess() || request != _request) {
        return null;
      }
      validateArtifactTicket(
        result,
        client!.connection.baseUri,
        entry.revision,
        requireHtmlBundle: false,
      );
      return data;
    } catch (e) {
      await _readFailed(e, request, cancel);
      return null;
    } finally {
      if (request == _request && !disposed) {
        exporting = false;
        changed();
      }
    }
  }

  @override
  void dispose() {
    transport.close();
    super.dispose();
  }
}
