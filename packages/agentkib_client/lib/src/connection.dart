import 'generated/remote_protocol.g.dart';

enum HostTransport { https, lanHttp }

class HostConnection {
  HostConnection._(this.baseUri, this.transport, this.origin);
  factory HostConnection.https(Uri uri) {
    _validateOrigin(uri);
    if (uri.scheme != 'https') throw const FormatException('HTTPS is required');
    final base = Uri.parse(uri.origin);
    return HostConnection._(base, HostTransport.https, base);
  }
  factory HostConnection.lan(Uri uri, {Uri? origin}) {
    _validateOrigin(uri);
    final value = uri.toString().replaceFirst(RegExp(r'/$'), '');
    final match = RegExp(
      r'^http://((?:\d{1,3}\.){3}\d{1,3}):(\d{1,5})$',
    ).firstMatch(value);
    if (match == null) {
      throw const FormatException(
        'Expected private IPv4 HTTP address and port',
      );
    }
    final parts = match[1]!.split('.');
    final octets = parts.map(int.parse).toList();
    final port = int.parse(match[2]!);
    if (octets.any((v) => v > 255) ||
        List.generate(
          4,
          (i) => i,
        ).any((i) => parts[i] != octets[i].toString()) ||
        port < 1 ||
        port > 65535 ||
        '$port' != match[2] ||
        !(octets[0] == 10 ||
            octets[0] == 172 && octets[1] >= 16 && octets[1] <= 31 ||
            octets[0] == 192 && octets[1] == 168)) {
      throw const FormatException('Expected canonical private IPv4 address');
    }
    final source = origin ?? Uri.parse('https://remote.agentkib.com');
    _validateOrigin(source);
    if (source.scheme != 'https') {
      throw const FormatException('LAN Origin must use HTTPS');
    }
    return HostConnection._(
      Uri.parse(value),
      HostTransport.lanHttp,
      Uri.parse(source.origin),
    );
  }
  final Uri baseUri;
  final HostTransport transport;
  final Uri origin;
  bool get isLan => transport == HostTransport.lanHttp;
  bool get isOfficialRelay => !isLan && isOfficialRelayOrigin(baseUri);

  static bool isOfficialRelayOrigin(Uri uri) =>
      uri.scheme == 'https' &&
      uri.port == 443 &&
      RegExp(
        r'^[a-f0-9]{32}\.control\.remote\.agentkib\.com$',
      ).hasMatch(uri.host);

  String get storageKey => '${baseUri.origin}|${origin.origin}';
  Uri endpoint(String path, [Map<String, String>? query]) {
    if (path.startsWith('/') ||
        path.contains('..') ||
        path.contains('?') ||
        path.contains('#') ||
        path.contains('://')) {
      throw const FormatException('Invalid API path');
    }
    return baseUri.replace(
      path: '${AgentKibRemoteContract.remoteRouteBase}/$path',
      queryParameters: query?.isEmpty == true ? null : query,
    );
  }

  static void _validateOrigin(Uri uri) {
    if (!uri.hasAuthority ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment ||
        (uri.path.isNotEmpty && uri.path != '/')) {
      throw const FormatException(
        'Expected an origin without credentials or path',
      );
    }
  }
}

/// Additional public failure reasons for GET /events.
enum SessionHistoryReadReason {
  staleCursor,
  transcriptCursorStale,
  transcriptCursorInvalid,
  transcriptUnreadable,
  transcriptScanStateLimit,
  historyReadFailed,
  historyReadMissing,
  dshHistoryTimeout,
  dshHistoryUnavailable,
  runtimeReadTimeout,
  antigravityAcpDisabled;

  String get code => AgentKibRemoteContract.remoteErrorCodes[name]!;

  static final _byCode = {for (final reason in values) reason.code: reason};

  static SessionHistoryReadReason? fromWire(Object? value) => _byCode[value];
}

class ApiException implements Exception {
  const ApiException(
    this.code, {
    this.statusCode,
    this.reason,
    this.controlOutcome,
    this.requestId,
  });
  final String code;
  final int? statusCode;

  /// Optional history-read detail from hosts that return it alongside [code].
  final SessionHistoryReadReason? reason;

  /// Unknown writes must be reconciled through their receipt, never retried.
  final String? controlOutcome;
  final String? requestId;
  bool get outcomeUnknown => controlOutcome == 'unknown';
  @override
  String toString() =>
      'AgentKib API: $code${statusCode == null ? '' : ' ($statusCode)'}';
}
