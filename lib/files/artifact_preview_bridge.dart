import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:agentkib_client/agentkib_client.dart';
import 'artifact_transport.dart';

/// A per-preview capability server. WebView only sees this loopback origin;
/// authenticated control traffic never enters either side of this bridge.
class ArtifactPreviewBridge {
  ArtifactPreviewBridge._({
    required ArtifactTicket ticket,
    required this.transport,
    required this.controlOrigin,
    required this.isCurrent,
    required this.entryMime,
    required this.entrySize,
  }) : _ticket = ticket,
       _capability = base64Url
           .encode(List.generate(32, (_) => Random.secure().nextInt(256)))
           .replaceAll('=', '') {
    _files = _manifest(ticket);
  }

  static Future<ArtifactPreviewBridge> start({
    required ArtifactTicket ticket,
    required ArtifactTransport transport,
    required Uri controlOrigin,
    required bool Function() isCurrent,
    required String entryMime,
    required int entrySize,
  }) async {
    final bridge = ArtifactPreviewBridge._(
      ticket: ticket,
      transport: transport,
      controlOrigin: controlOrigin,
      isCurrent: isCurrent,
      entryMime: entryMime,
      entrySize: entrySize,
    );
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    bridge._server = server;
    bridge._port = server.port;
    if (!bridge._available) {
      await bridge.close();
      throw const ApiException('artifact_expired');
    }
    bridge._armExpiry();
    bridge._subscription = server.listen(
      (request) => unawaited(bridge._serve(request)),
      onError: (Object _) => unawaited(bridge.close()),
    );
    return bridge;
  }

  final ArtifactTransport transport;
  final Uri controlOrigin;
  final bool Function() isCurrent;
  final String entryMime;
  final int entrySize;
  final String _capability;
  ArtifactTicket _ticket;
  late final Map<String, _PreviewFile> _files;
  HttpServer? _server;
  late final int _port;
  StreamSubscription<HttpRequest>? _subscription;
  Timer? _expiry;
  bool _closed = false;
  Future<void>? _closing;
  final _active = <CancellationToken>{};

  bool get _available =>
      !_closed && isCurrent() && _ticket.expiresAt.isAfter(DateTime.now());
  Uri get wrapperUrl => Uri(
    scheme: 'http',
    host: '127.0.0.1',
    port: _port,
    path: '/$_capability/view',
  );
  String get _resourcePrefix => '/$_capability/resources/';
  Uri get documentUrl =>
      wrapperUrl.replace(path: '$_resourcePrefix${_entryPath(_ticket)}');

  /// Keep the page and loopback capability stable when only its ticket rotates.
  /// A changed bundle must never mix old JavaScript with new resources.
  void renew(ArtifactTicket ticket) {
    final files = _manifest(ticket);
    if (!_available ||
        ticket.url.origin != _ticket.url.origin ||
        ticket.kind != _ticket.kind ||
        ticket.revision != _ticket.revision ||
        ticket.sourceRevision != _ticket.sourceRevision ||
        _entryPath(ticket) != _entryPath(_ticket) ||
        files.length != _files.length ||
        files.entries.any((entry) => entry.value != _files[entry.key])) {
      throw const ApiException('artifact_changed');
    }
    _ticket = ticket;
    _armExpiry();
  }

  void _armExpiry() {
    _expiry?.cancel();
    _expiry = Timer(
      _ticket.expiresAt.difference(DateTime.now()),
      () => unawaited(close()),
    );
  }

  Map<String, _PreviewFile> _manifest(ArtifactTicket ticket) {
    validateArtifactTicket(
      ticket,
      controlOrigin,
      ticket.sourceRevision ?? ticket.revision,
    );
    final entry = _entryPath(ticket);
    if (ticket.kind != 'html') {
      if (entryMime.split(';').first.trim() != 'image/svg+xml' ||
          entrySize < 0 ||
          entrySize > artifactByteLimit) {
        throw const ApiException('invalid_preview_manifest');
      }
      return {entry: _PreviewFile(entryMime, entrySize)};
    }
    final manifest = ticket.manifest;
    if (manifest == null || manifest.isEmpty) {
      throw const ApiException('preview_host_update_required');
    }
    if (manifest.length > 256) {
      throw const ApiException('invalid_preview_manifest');
    }
    final files = <String, _PreviewFile>{};
    var bytes = 0;
    for (final file in manifest) {
      _validatePath(file.path);
      if (file.size < 0 ||
          file.size > artifactByteLimit ||
          file.mime.isEmpty ||
          RegExp(r'[\r\n]').hasMatch(file.mime) ||
          files.containsKey(file.path)) {
        throw const ApiException('invalid_preview_manifest');
      }
      bytes += file.size;
      if (bytes > 32 * 1024 * 1024) {
        throw const ApiException('invalid_preview_manifest');
      }
      files[file.path] = _PreviewFile(file.mime, file.size);
    }
    if (!files.containsKey(entry) ||
        files[entry]!.mime.split(';').first.trim() != 'text/html') {
      throw const ApiException('invalid_preview_manifest');
    }
    return files;
  }

  static String _entryPath(ArtifactTicket ticket) {
    final parts = ticket.url.pathSegments;
    if (parts.length < 3 ||
        parts[0] != 'p' ||
        !RegExp(r'^[A-Za-z0-9_-]{32}$').hasMatch(parts[1])) {
      throw const ApiException('invalid_preview_url');
    }
    // Encoded slashes would change the manifest lookup after decoding.
    if (parts.skip(2).any((part) => part.contains('/'))) {
      throw const ApiException('invalid_preview_url');
    }
    final path = parts.skip(2).join('/');
    _validatePath(path);
    return path;
  }

  static void _validatePath(String path) {
    if (path.isEmpty ||
        path.length > 4096 ||
        RegExp(r'[\\\x00-\x1f\x7f]').hasMatch(path) ||
        path
            .split('/')
            .any((part) => part.isEmpty || part == '.' || part == '..')) {
      throw const ApiException('invalid_preview_manifest');
    }
  }

  Future<void> _serve(HttpRequest request) async {
    final response = request.response;
    response.deadline = transport.downloadTimeout;
    CancellationToken? cancellation;
    StreamIterator<List<int>>? chunks;
    Timer? deadline;
    var writing = false;
    try {
      response.headers
        ..set('cache-control', 'no-store')
        ..set('referrer-policy', 'no-referrer')
        ..set('x-content-type-options', 'nosniff');
      if (!_available) return await _reject(response, 410);
      if (request.headers.value('host') != wrapperUrl.authority ||
          request.uri.query.length > 2048 ||
          request.uri.hasFragment ||
          !{'GET', 'HEAD', 'OPTIONS'}.contains(request.method) ||
          request.headers.value('authorization') != null ||
          request.headers.value('cookie') != null) {
        return await _reject(response, 403);
      }
      final origin = request.headers.value('origin');
      if (origin != null && origin != 'null' && origin != wrapperUrl.origin) {
        return await _reject(response, 403);
      }
      if (request.uri.path == wrapperUrl.path) {
        if (request.uri.hasQuery) return await _reject(response, 403);
        if (request.method == 'OPTIONS') return await _reject(response, 405);
        response.headers
          ..contentType = ContentType.html
          ..set(
            'content-security-policy',
            "default-src 'none'; frame-src ${wrapperUrl.origin}; "
                "style-src 'unsafe-inline'; base-uri 'none'; "
                "form-action 'none'; frame-ancestors 'none'",
          );
        final body = utf8.encode(isolatedArtifactHtml(documentUrl));
        response.contentLength = body.length;
        if (request.method == 'GET') response.add(body);
        return await response.close();
      }
      final parts = request.uri.pathSegments;
      if (parts.length < 3 ||
          parts[0] != _capability ||
          parts[1] != 'resources' ||
          parts.skip(2).any((part) => part.contains('/'))) {
        return await _reject(response, 404);
      }
      final path = parts.skip(2).join('/');
      _validatePath(path);
      final file = _files[path];
      if (file == null) return await _reject(response, 404);
      if (_active.length >= 8) return await _reject(response, 429);
      final headers = <String, String>{'origin': 'null'};
      for (final name in ['range', 'if-range']) {
        final value = request.headers.value(name);
        if (value != null) {
          if (value.length > 256 ||
              name == 'range' && !RegExp(r'^bytes=\d*-\d*$').hasMatch(value)) {
            return await _reject(response, 400);
          }
          headers[name] = value;
        }
      }
      if (request.method == 'OPTIONS') {
        final method = request.headers.value('access-control-request-method');
        final requested = request.headers
            .value('access-control-request-headers')
            ?.toLowerCase()
            .split(',')
            .map((name) => name.trim())
            .where((name) => name.isNotEmpty)
            .toList();
        if (origin == null ||
            !{'GET', 'HEAD'}.contains(method) ||
            requested?.any((name) => !{'range', 'if-range'}.contains(name)) ==
                true) {
          return await _reject(response, 403);
        }
        headers['access-control-request-method'] = method!;
        if (requested?.isNotEmpty == true) {
          headers['access-control-request-headers'] = requested!.join(', ');
        }
      }
      final snapshot = _ticket;
      final upstream = snapshot.url.replace(
        pathSegments: ['p', snapshot.url.pathSegments[1], ...path.split('/')],
        query: request.uri.hasQuery ? request.uri.query : null,
      );
      final token = cancellation = CancellationToken();
      _active.add(token);
      deadline = Timer(transport.downloadTimeout, token.cancel);
      unawaited(
        response.done.then(
          (_) => token.cancel(),
          onError: (Object _) => token.cancel(),
        ),
      );
      final incoming = await transport.open(
        upstream,
        cancellation: token,
        method: request.method,
        headers: headers,
      );
      chunks = StreamIterator(incoming.stream);
      unawaited(token.whenCancelled.then((_) => chunks?.cancel()));
      if (!_available || token.isCancelled) return await _reject(response, 410);
      // Never forward redirects, authentication challenges or cookies to a
      // WebView's system-managed credential store.
      if (!{200, 204, 206, 416}.contains(incoming.statusCode)) {
        return await _reject(response, incoming.statusCode == 410 ? 410 : 502);
      }
      if (incoming.statusCode != 204 && incoming.statusCode != 416) {
        final mime = incoming.headers['content-type']?.split(';').first.trim();
        if (mime != file.mime.split(';').first.trim() ||
            (incoming.contentLength ?? 0) > file.size) {
          return await _reject(response, 502);
        }
        response.headers.set(
          'content-security-policy',
          _mappedPolicy(
            incoming.headers['content-security-policy'],
            snapshot,
            htmlDocument: mime == 'text/html',
          ),
        );
      }
      response.statusCode = incoming.statusCode;
      for (final name in const [
        'content-type',
        'content-length',
        'content-range',
        'accept-ranges',
        'etag',
        'permissions-policy',
        'cross-origin-resource-policy',
      ]) {
        final value = incoming.headers[name];
        if (value != null) response.headers.set(name, value);
      }
      if (origin != null) {
        response.headers
          ..set('access-control-allow-origin', origin)
          ..set('vary', 'Origin')
          ..set('access-control-allow-methods', 'GET, HEAD')
          ..set('access-control-allow-headers', 'Range, If-Range')
          ..set(
            'access-control-expose-headers',
            'Accept-Ranges, Content-Length, Content-Range, ETag',
          );
      }
      if (request.method == 'HEAD' || incoming.statusCode == 204) {
        return await response.close();
      }
      var bytes = 0;
      while (await chunks.moveNext()) {
        if (!_available || token.isCancelled) break;
        bytes += chunks.current.length;
        if (bytes > file.size || bytes > artifactByteLimit) {
          throw const ApiException('artifact_too_large');
        }
        writing = true;
        response.add(chunks.current);
        // Bound buffered output when a WebView pauses consumption.
        await response.flush();
      }
      if (!_available || token.isCancelled) {
        throw const ApiException('request_cancelled');
      }
      await response.close();
    } catch (_) {
      // Exception messages may include capability URLs. Do not expose them.
      if (!writing) {
        try {
          await _reject(response, 502);
        } catch (_) {}
      } else {
        try {
          await response.close();
        } catch (_) {}
      }
    } finally {
      deadline?.cancel();
      cancellation?.cancel();
      if (chunks != null) await chunks.cancel();
      if (cancellation != null) _active.remove(cancellation);
    }
  }

  String _mappedPolicy(
    String? value,
    ArtifactTicket ticket, {
    required bool htmlDocument,
  }) {
    if (value == null || value.length > 16384 || value.contains(',')) {
      throw const ApiException('invalid_preview_policy');
    }
    final base = ticket.url
        .replace(pathSegments: ['p', ticket.url.pathSegments[1], ''])
        .toString();
    final localBase = wrapperUrl.replace(path: _resourcePrefix).toString();
    var ancestors = false;
    final names = <String>{};
    final result = <String>[];
    for (final directive in value.split(';')) {
      final parts = directive.trim().split(RegExp(r'\s+'));
      if (parts.first.isEmpty) continue;
      if (!names.add(parts.first)) {
        throw const ApiException('invalid_preview_policy');
      }
      if (parts.first == 'frame-ancestors') {
        if (!parts.skip(1).contains(controlOrigin.origin) ||
            parts.contains("'none'")) {
          throw const ApiException('invalid_preview_policy');
        }
        ancestors = true;
        result.add('frame-ancestors ${wrapperUrl.origin}');
      } else {
        result.add(
          parts.map((part) => part == base ? localBase : part).join(' '),
        );
      }
    }
    if (!ancestors || !names.contains('default-src')) {
      throw const ApiException('invalid_preview_policy');
    }
    // A bundle's scripts, styles and images have the host's strict non-HTML
    // policy. Require sandbox only for documents, after matching their MIME to
    // the authorized manifest, including HTML resources other than the entry.
    if (htmlDocument &&
        (!names.contains('sandbox') || value.contains('allow-same-origin'))) {
      throw const ApiException('invalid_preview_policy');
    }
    return result.join('; ');
  }

  static Future<void> _reject(HttpResponse response, int status) async {
    response.statusCode = status;
    response.contentLength = 0;
    await response.close();
  }

  Future<void> close() {
    if (_closing != null) return _closing!;
    _closed = true;
    _expiry?.cancel();
    for (final token in _active.toList()) {
      token.cancel();
    }
    return _closing = () async {
      await _subscription?.cancel();
      await _server?.close(force: true);
    }();
  }
}

class _PreviewFile {
  const _PreviewFile(this.mime, this.size);
  final String mime;
  final int size;
  @override
  bool operator ==(Object other) =>
      other is _PreviewFile && other.mime == mime && other.size == size;
  @override
  int get hashCode => Object.hash(mime, size);
}
