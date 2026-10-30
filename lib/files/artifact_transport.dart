import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:agentkib_client/agentkib_client.dart';
import 'package:http/http.dart' as http;

const artifactByteLimit = 64 * 1024 * 1024;
void validateArtifactTicket(
  ArtifactTicket ticket,
  Uri controlOrigin,
  String revision, {
  bool requireHtmlBundle = true,
}) {
  final url = ticket.url;
  if (url.scheme != 'https' ||
      url.host.isEmpty ||
      url.userInfo.isNotEmpty ||
      url.hasFragment ||
      url.hasQuery ||
      url.origin == controlOrigin.origin ||
      !url.path.startsWith('/p/')) {
    throw const ApiException('invalid_preview_url');
  }
  // HTML revisions identify the immutable bundle, not its entry file. Older
  // hosts cannot prove the listing revision; do not mislabel that as a change.
  if (requireHtmlBundle &&
      ticket.kind == 'html' &&
      ticket.sourceRevision == null) {
    throw const ApiException('preview_host_update_required');
  }
  if ((ticket.sourceRevision ?? ticket.revision) != revision) {
    throw const ApiException('artifact_changed');
  }
  if (!ticket.expiresAt.isAfter(DateTime.now())) {
    throw const ApiException('artifact_expired');
  }
}

String safeArtifactName(String name) {
  final result = name
      .replaceAll(RegExp(r'[\x00-\x1f\x7f/\\:*?"<>|]'), '_')
      .replaceFirst(RegExp(r'^\.+'), '');
  return result.isEmpty
      ? 'artifact'
      : String.fromCharCodes(result.runes.take(128));
}

String isolatedArtifactHtml(Uri url) {
  final escaped = const HtmlEscape(
    HtmlEscapeMode.attribute,
  ).convert(url.toString());
  final origin = const HtmlEscape(HtmlEscapeMode.attribute).convert(url.origin);
  return '''<!doctype html><html><head><meta name="viewport" content="width=device-width,initial-scale=1"><meta name="referrer" content="no-referrer"><meta http-equiv="Content-Security-Policy" content="default-src 'none'; frame-src $origin; style-src 'unsafe-inline'"><style>html,body,iframe{width:100%;height:100%;margin:0;border:0}body{background:white}</style></head><body><iframe sandbox="allow-scripts" referrerpolicy="no-referrer" src="$escaped"></iframe></body></html>''';
}

/// An anonymous preview-origin failure does not establish control revocation.
class ArtifactDownloadException extends ApiException {
  const ArtifactDownloadException(super.code, {super.statusCode});
}

/// Deliberately separate from AgentKibClient: no cookie jar, auth, Origin or
/// referrer headers can cross from the control API into an artifact document.
class ArtifactTransport {
  ArtifactTransport({
    http.Client? client,
    this.downloadTimeout = const Duration(minutes: 2),
  }) : _client = client ?? http.Client();
  final http.Client _client;
  final Duration downloadTimeout;

  /// Opens only a preview read. Callers own cancellation until the response
  /// stream has completed, including when abandoning rejected headers.
  Future<http.StreamedResponse> open(
    Uri url, {
    required CancellationToken cancellation,
    String method = 'GET',
    Map<String, String> headers = const {},
  }) async {
    if (!{'GET', 'HEAD', 'OPTIONS'}.contains(method) ||
        headers.keys.any(
          (name) => !{
            'origin',
            'range',
            'if-range',
            'access-control-request-method',
            'access-control-request-headers',
          }.contains(name.toLowerCase()),
        )) {
      throw const ArtifactDownloadException('invalid_preview_request');
    }
    if (cancellation.isCancelled) {
      throw const ApiException('request_cancelled');
    }
    final request =
        http.AbortableRequest(
            method,
            url,
            abortTrigger: cancellation.whenCancelled,
          )
          ..followRedirects = false
          ..headers.addAll(headers);
    // Drain late headers even for injected clients that do not honor abort.
    final response = _client.send(request).then((response) async {
      if (cancellation.isCancelled) {
        await response.stream.listen(null, onError: (Object _) {}).cancel();
        throw const ApiException('request_cancelled');
      }
      return response;
    });
    return Future.any([
      response,
      cancellation.whenCancelled.then<http.StreamedResponse>(
        (_) => throw const ApiException('request_cancelled'),
      ),
    ]);
  }

  Future<Uint8List> download(
    Uri url, {
    required CancellationToken cancellation,
    void Function(int, int?)? progress,
  }) async {
    if (cancellation.isCancelled) {
      throw const ApiException('request_cancelled');
    }
    // Aborting transport cleanup must not mark a real failure as caller cancel.
    final abort = Completer<void>();
    Future<Uint8List> read() async {
      final request = http.AbortableRequest(
        'GET',
        url,
        abortTrigger: abort.future,
      )..followRedirects = false;
      final response = await _client.send(request);
      final rejection = cancellation.isCancelled || abort.isCompleted
          ? const ApiException('request_cancelled')
          : response.statusCode != 200
          ? ArtifactDownloadException(
              'artifact_download_failed',
              statusCode: response.statusCode,
            )
          : (response.contentLength ?? 0) > artifactByteLimit
          ? const ArtifactDownloadException('artifact_too_large')
          : null;
      if (rejection != null) {
        // IOClient only attaches its response cancellation after listening.
        // Rejecting headers must still release the unread body/socket.
        await response.stream.listen(null, onError: (Object _) {}).cancel();
        throw rejection;
      }
      final bytes = BytesBuilder(copy: false);
      await for (final chunk in response.stream) {
        if (cancellation.isCancelled || abort.isCompleted) {
          throw const ApiException('request_cancelled');
        }
        if (bytes.length + chunk.length > artifactByteLimit) {
          throw const ArtifactDownloadException('artifact_too_large');
        }
        bytes.add(chunk);
        progress?.call(bytes.length, response.contentLength);
      }
      if (cancellation.isCancelled) {
        throw const ApiException('request_cancelled');
      }
      return bytes.takeBytes();
    }

    try {
      return await Future.any([
        read(),
        cancellation.whenCancelled.then<Uint8List>(
          (_) => throw const ApiException('request_cancelled'),
        ),
      ]).timeout(
        downloadTimeout,
        onTimeout: () => throw const ArtifactDownloadException('timeout'),
      );
    } on ArtifactDownloadException {
      rethrow;
    } catch (_) {
      if (cancellation.isCancelled) {
        throw const ApiException('request_cancelled');
      }
      // Network exception strings can contain the private ticket URL.
      throw const ArtifactDownloadException('artifact_download_failed');
    } finally {
      abort.complete();
    }
  }

  void close() => _client.close();
}
