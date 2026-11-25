import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

import 'connection.dart';
import 'models.dart';

enum ConnectionRouteState { public, lan, recovering }

enum ConnectionRouteFailureStage {
  candidateProbe,
  networkProbe,
  transport,
  recovery,
}

enum ConnectionRouteFailureCategory {
  tls,
  timeout,
  network,
  authorization,
  invalidResponse,
  identityMismatch,
  unknown;

  /// Classify without retaining or stringifying an exception, which may contain
  /// a private address or response. Cancellation is not a route failure.
  static ConnectionRouteFailureCategory? fromError(Object error) {
    if (error is http.RequestAbortedException) return null;
    if (error is ApiException) {
      if ({
        'stale_response',
        'request_cancelled',
        'cancelled',
        'identity_changed',
        'client_closed',
      }.contains(error.code)) {
        return null;
      }
      if ([401, 403].contains(error.statusCode)) return authorization;
      return switch (error.code) {
        'request_timeout' ||
        'upload_timeout' ||
        'stream_connect_timeout' ||
        'stream_first_bytes_timeout' ||
        'stream_readiness_timeout' ||
        'stream_idle_timeout' => timeout,
        'connection_failed' || 'network_unknown' => network,
        'invalid_response' || 'direct_probe_failed' => invalidResponse,
        _ => unknown,
      };
    }
    if (error is HandshakeException || error is TlsException) return tls;
    if (error is TimeoutException) return timeout;
    if (error is SocketException || error is http.ClientException) {
      return network;
    }
    if (error is FormatException) return invalidResponse;
    return unknown;
  }
}

/// Only finite diagnostic fields leave the transport; no exception or network
/// endpoint is retained in this event.
final class ConnectionRouteFailure {
  const ConnectionRouteFailure({
    required this.route,
    required this.stage,
    required this.category,
  });

  final ConnectionRouteState route;
  final ConnectionRouteFailureStage stage;
  final ConnectionRouteFailureCategory category;
}

typedef DirectConnectionHttpClientFactory =
    http.Client Function(DirectConnectionCandidate candidate, bool preview);

/// Anonymous previews use the same request restrictions even when the control
/// connection has no automatic routing (including legacy HTTP LAN hosts).
http.Client anonymousPreviewHttpClient({
  required Uri controlOrigin,
  required http.Client Function() publicFactory,
  void Function(http.Client)? onClosed,
}) => _PreviewHttpClient(
  controlOrigin: controlOrigin,
  publicFactory: publicFactory,
  onClosed: onClosed,
);

/// Each physical route owns its connection pool. The HTTP URL remains the
/// authenticated HTTPS origin; only TCP's destination is replaced.
http.Client directConnectionHttpClient(
  Uri origin,
  DirectConnectionCandidate candidate, {
  required bool preview,
  SecurityContext? securityContext,
  Future<ConnectionTask<Socket>> Function(String address, int port)?
  socketConnector,
}) {
  final client = HttpClient(context: securityContext)
    ..connectionTimeout = const Duration(seconds: 3)
    ..findProxy = (_) => 'DIRECT';
  client.connectionFactory = (uri, proxyHost, proxyPort) async {
    if (uri.origin != origin.origin ||
        uri.scheme != 'https' ||
        proxyHost != null ||
        proxyPort != null) {
      throw const SocketException('Direct connection origin mismatch');
    }
    final task = await (socketConnector ?? Socket.startConnect)(
      candidate.address,
      preview ? candidate.previewPort : candidate.controlPort,
    );
    Socket? socket;
    var cancelled = false;
    final secured = () async {
      socket = await task.socket;
      if (cancelled) {
        socket!.destroy();
        throw const SocketException('Connection cancelled');
      }
      // connectionFactory replaces HttpClient's default TLS implementation.
      // Returning the TCP socket here would silently send HTTPS as cleartext.
      final result = await SecureSocket.secure(
        socket!,
        host: origin.host,
        context: securityContext,
      );
      socket = result;
      if (cancelled) {
        result.destroy();
        throw const SocketException('Connection cancelled');
      }
      return result;
    }();
    return ConnectionTask.fromSocket(secured, () {
      cancelled = true;
      task.cancel();
      socket?.destroy();
    });
  };
  return IOClient(client);
}

/// Transport selection never retries a request. In particular a failed POST
/// must reach AgentKibClient's existing unknown-outcome/receipt handling.
class RoutedHostHttpClient extends http.BaseClient {
  RoutedHostHttpClient({
    required this.controlOrigin,
    required http.Client publicClient,
    required this.publicFactory,
    required this.directFactory,
    required this.onFailure,
    this.onPreviewFailure,
  }) : _pool = _RoutePool(publicClient);

  final Uri controlOrigin;
  final http.Client Function() publicFactory;
  final DirectConnectionHttpClientFactory directFactory;
  final void Function(ConnectionRouteFailureCategory) onFailure;
  final void Function()? onPreviewFailure;
  final Set<_RoutePool> _retired = {};
  final Set<_PreviewHttpClient> _previews = {};
  _RoutePool _pool;
  DirectConnectionCandidate? candidate;
  Uri? previewOrigin;
  bool _closed = false;
  int generation = 0;

  void select(
    DirectConnectionCandidate? value, {
    http.Client? preparedClient,
    bool force = false,
  }) {
    if (_closed) {
      preparedClient?.close();
      return;
    }
    final previous = _pool;
    candidate = value;
    _pool = _RoutePool(
      preparedClient ??
          (value == null ? publicFactory() : directFactory(value, false)),
    );
    generation++;
    _retired.add(previous);
    previous.retire(force: force, onClosed: () => _retired.remove(previous));
    for (final preview in _previews.toList()) {
      preview.routeChanged(force: force);
    }
  }

  @override
  Future<http.StreamedResponse> send(
    http.BaseRequest request, {
    bool reportFailure = true,
  }) {
    if (_closed) throw http.ClientException('Connection closed');
    if (request.url.origin != controlOrigin.origin) {
      throw http.ClientException('Control origin mismatch');
    }
    final pool = _pool;
    // A stalled relay stream does not establish that finite HTTP is down.
    // Leave the public pool alone while the watcher backs off and reconnects.
    final relayStream =
        candidate == null &&
        HostConnection.isOfficialRelayOrigin(controlOrigin) &&
        request.method == 'GET' &&
        request.url.path == '/api/web/v1/stream';
    return pool.send(request, (category) {
      if (reportFailure && !relayStream && !_closed && identical(pool, _pool)) {
        onFailure(category);
      }
    });
  }

  http.Client createPreviewClient() {
    if (_closed) throw http.ClientException('Connection closed');
    final client = _PreviewHttpClient(
      controlOrigin: controlOrigin,
      publicFactory: publicFactory,
      owner: this,
      onClosed: _previews.remove,
    );
    _previews.add(client);
    return client;
  }

  @override
  void close() {
    if (_closed) return;
    _closed = true;
    _pool.retire(force: true);
    for (final pool in _retired.toList()) {
      pool.retire(force: true);
    }
    _retired.clear();
    for (final preview in _previews.toList()) {
      preview.close();
    }
  }
}

class _RoutePool {
  _RoutePool(this.client);
  final http.Client client;
  int _active = 0;
  bool _retired = false, _closed = false;
  void Function()? _onClosed;

  void retire({bool force = false, void Function()? onClosed}) {
    _retired = true;
    _onClosed ??= onClosed;
    if (force || _active == 0) _close();
  }

  void _close() {
    if (_closed) return;
    _closed = true;
    client.close();
    _onClosed?.call();
  }

  Future<http.StreamedResponse> send(
    http.BaseRequest request,
    void Function(ConnectionRouteFailureCategory) failed,
  ) async {
    _active++;
    var released = false;
    void release() {
      if (released) return;
      released = true;
      _active--;
      if (_retired && _active == 0) _close();
    }

    try {
      final result = await client.send(request);
      Stream<List<int>> read() async* {
        try {
          yield* result.stream;
        } catch (error) {
          final category = ConnectionRouteFailureCategory.fromError(error);
          if (category != null) failed(category);
          rethrow;
        } finally {
          release();
        }
      }

      return http.StreamedResponse(
        read(),
        result.statusCode,
        contentLength: result.contentLength,
        request: result.request,
        headers: result.headers,
        isRedirect: result.isRedirect,
        persistentConnection: result.persistentConnection,
        reasonPhrase: result.reasonPhrase,
      );
    } catch (error) {
      release();
      final category = ConnectionRouteFailureCategory.fromError(error);
      if (category != null) failed(category);
      rethrow;
    }
  }
}

class _PreviewHttpClient extends http.BaseClient {
  _PreviewHttpClient({
    required this.controlOrigin,
    required this.publicFactory,
    this.owner,
    this.onClosed,
  });
  final Uri controlOrigin;
  final http.Client Function() publicFactory;
  final RoutedHostHttpClient? owner;
  final void Function(http.Client)? onClosed;
  final Map<String, _RoutePool> _pools = {};
  final Set<_RoutePool> _retired = {};
  bool _closed = false;

  void routeChanged({required bool force}) {
    for (final pool in _pools.values.toList()) {
      _retired.add(pool);
      pool.retire(force: force, onClosed: () => _retired.remove(pool));
    }
    _pools.clear();
  }

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    final route = owner;
    if (_closed || route?._closed == true) {
      throw http.ClientException('Connection closed');
    }
    if (request.url.scheme != 'https' ||
        request.url.userInfo.isNotEmpty ||
        request.url.origin == controlOrigin.origin ||
        request.headers.keys.any(
          (key) => {
            'cookie',
            'authorization',
            'x-csrf-token',
          }.contains(key.toLowerCase()),
        )) {
      throw http.ClientException('Invalid anonymous preview request');
    }
    request.followRedirects = false;
    final candidate = route?.candidate;
    final generation = route?.generation;
    final direct =
        candidate != null && request.url.origin == route?.previewOrigin?.origin;
    final key = '${request.url.origin}|${direct ? generation : 'public'}';
    final pool = _pools.putIfAbsent(
      key,
      () => _RoutePool(
        direct ? route!.directFactory(candidate, true) : publicFactory(),
      ),
    );
    return pool.send(request, (_) {
      // A different port/origin can fail while the control route is healthy.
      // A retired preview may drain after the same candidate is selected again.
      // Only the current pool on the current route can trigger recovery.
      if (!_closed &&
          direct &&
          route!.generation == generation &&
          route.candidate == candidate &&
          identical(_pools[key], pool)) {
        route.onPreviewFailure?.call();
      }
    });
  }

  @override
  void close() {
    if (_closed) return;
    _closed = true;
    for (final pool in [..._pools.values, ..._retired]) {
      pool.retire(force: true);
    }
    _pools.clear();
    _retired.clear();
    onClosed?.call(this);
  }
}
