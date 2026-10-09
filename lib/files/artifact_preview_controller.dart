import 'dart:async';
import 'dart:typed_data';
import 'package:agentkib_client/agentkib_client.dart';
import 'artifact_transport.dart';
import 'host_content_scope.dart';

class ArtifactPreviewController extends HostContentScope {
  ArtifactPreviewController(
    super.host, {
    required this.workspaceId,
    required this.entry,
    ArtifactTransport? transport,
  }) : transport = transport ?? ArtifactTransport(),
       super(history: false);
  final String workspaceId;
  final ArtifactEntry entry;
  final ArtifactTransport transport;
  String? text;
  Uint8List? bytes;
  ArtifactTicket? ticket;
  bool busy = false, exporting = false;
  int loadedBytes = 0;
  int? totalBytes;
  int _request = 0;
  Timer? _expiry, _renewal;
  CancellationToken? _cancel;
  @override
  void clearPrivate() {
    _request++;
    _cancel?.cancel();
    _expiry?.cancel();
    _renewal?.cancel();
    text = null;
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
    clearPrivate();
    final request = _request;
    final cancel = _cancel = CancellationToken();
    busy = true;
    changed();
    try {
      if (entry.previewKind == 'text') {
        final result = await client!.fileText(
          workspaceId,
          entry.id,
          entry.revision,
          cancellation: cancel,
        );
        if (request == _request &&
            await verifyAccess() &&
            request == _request) {
          text = result;
        }
      } else {
        final result = await client!.artifactTicket(workspaceId, entry.id);
        if (!current || request != _request) return;
        validateArtifactTicket(
          result,
          client!.connection.baseUri,
          entry.revision,
        );
        Uint8List? data;
        if (['image', 'video', 'audio'].contains(result.kind)) {
          if (entry.size > artifactByteLimit) {
            throw const ApiException('artifact_too_large');
          }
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
      if (!disposed && request == _request) {
        clearPrivate();
        error = const ApiException('artifact_expired');
        changed();
      }
    });
    final delay = remaining - const Duration(seconds: 30);
    _renewal = Timer(
      delay < const Duration(seconds: 1) ? const Duration(seconds: 1) : delay,
      () => unawaited(_renew(request)),
    );
  }

  Future<void> _renew(int request) async {
    if (!current || request != _request || ticket == null) return;
    try {
      final next = await client!.artifactTicket(workspaceId, entry.id);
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
    if (!current || exporting || entry.size > artifactByteLimit) {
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
      );
      if (!current || request != _request) return null;
      validateArtifactTicket(
        result,
        client!.connection.baseUri,
        entry.revision,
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
