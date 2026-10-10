import 'dart:async';
import 'dart:convert';
import 'dart:io' show Cookie;
import 'package:http/http.dart' as http;
import 'package:uuid/uuid.dart';
import 'connection.dart';
import 'conversation.dart';
import 'models.dart';
import 'sse.dart';
import 'storage.dart';

class CancellationToken {
  final Completer<void> _cancelled = Completer<void>();
  bool get isCancelled => _cancelled.isCompleted;
  Future<void> get whenCancelled => _cancelled.future;
  void cancel() {
    if (!isCancelled) _cancelled.complete();
  }
}

/// A client is scoped to one host and owns its HTTP transport. Use a different
/// instance when changing hosts; no credential is ever sent to preview URLs.
class AgentKibClient {
  AgentKibClient({
    required this.connection,
    http.Client? httpClient,
    CredentialStore? credentialStore,
    PendingControlStore? pendingStore,
    this.requestTimeout = const Duration(seconds: 25),
    this.uploadTimeout = const Duration(minutes: 2),
    this.reconnectDelay = const Duration(seconds: 2),
    this.streamIdleTimeout = const Duration(seconds: 45),
    DateTime Function()? now,
    String Function()? requestIdFactory,
  }) : _http = httpClient ?? http.Client(),
       _credentialStore = credentialStore ?? MemoryCredentialStore(),
       _pendingStore = pendingStore ?? MemoryPendingControlStore(),
       _now = now ?? DateTime.now,
       _requestId = requestIdFactory ?? const Uuid().v4;
  final HostConnection connection;
  final http.Client _http;
  final CredentialStore _credentialStore;
  final PendingControlStore _pendingStore;
  final Duration requestTimeout, uploadTimeout, reconnectDelay;

  /// Hosts send an SSE comment heartbeat every 15 seconds. Any non-empty raw
  /// chunk renews this deadline, including comments and partial UTF-8 sequences.
  final Duration streamIdleTimeout;
  final DateTime Function() _now;
  final String Function() _requestId;
  final CancellationToken _closedToken = CancellationToken();
  final Set<_SessionWatcher> _watchers = {};
  final Set<String> _controlFlights = {};
  final Map<String, LiveState> _live = {};
  final Map<String, int> _livePublications = {};
  final Map<String, int> _liveReadsIssued = {}, _liveReadsApplied = {};
  Future<void> _pendingMutation = Future<void>.value();
  Future<void> _credentialMutation = Future<void>.value();
  HostCredentials _credentials = HostCredentials();
  Future<void>? _restoreFlight;
  Future<Access>? _accessFlight;
  Access? _access;
  HostInfo? _info;
  bool _closed = false;
  int _identityGeneration = 0;
  Access? get accessState => _access;
  HostInfo? get hostInfo => _info;
  bool get isClosed => _closed;
  bool get supportsControl => _access?.protocolVersion == 2;

  Future<void> _restore() => _restoreFlight ??= () async {
    try {
      _credentials =
          await _credentialStore.read(connection.storageKey) ??
          HostCredentials();
    } catch (_) {
      throw const ApiException('credential_storage_unavailable');
    }
  }();
  void _ensureOpen() {
    if (_closed) {
      throw const ApiException(
        'client_closed',
        controlOutcome: 'not-dispatched',
      );
    }
  }

  Future<Access> connect() async {
    if (connection.isLan) await info();
    return access();
  }

  Future<HostInfo> info() async {
    final result = HostInfo.fromJson(await _object('info'));
    if (!result.compatible || connection.isLan && result.transport != 'lan') {
      throw const ApiException(
        'incompatible_protocol',
        statusCode: 409,
        controlOutcome: 'not-dispatched',
      );
    }
    _info = result;
    return result;
  }

  Future<Access> access() {
    _ensureOpen();
    return _accessFlight ??= _readAccess().whenComplete(
      () => _accessFlight = null,
    );
  }

  Future<Access> _readAccess() async {
    if (connection.isLan && _info == null) await info();
    final generation = _identityGeneration;
    final data = await _object('access');
    if (generation != _identityGeneration) {
      throw const ApiException('stale_response');
    }
    if (connection.isLan && _credentials.bearerToken.isEmpty) {
      final token = data['bearerToken'];
      if (token is! String || token.isEmpty) {
        throw const ApiException('access_ended', statusCode: 401);
      }
      _credentials = HostCredentials(bearerToken: token);
      await _saveCredentials();
      if (generation != _identityGeneration) {
        throw const ApiException('stale_response');
      }
    }
    final next = Access.fromJson(data);
    if (!{'unpaired', 'pending', 'approved', 'ended'}.contains(next.status)) {
      throw const ApiException('invalid_response');
    }
    final old = _access;
    if (old != null &&
        (old.bootId != next.bootId ||
            !sameJson(old.device?.json, next.device?.json) ||
            !next.approved)) {
      _identityGeneration++;
      _live.clear();
      _livePublications.clear();
      _liveReadsIssued.clear();
      _liveReadsApplied.clear();
      for (final watcher in _watchers) {
        watcher.state = ConversationState(sessionId: watcher.sessionId);
        watcher.emit(const HostEvent(type: 'access-changed'), connected: false);
        watcher.connectionToken?.cancel();
      }
    }
    _access = next;
    if (next.status == 'ended') await _endAccess();
    return next;
  }

  Future<Access> pair({
    required String code,
    required String deviceName,
  }) async {
    if (!RegExp(r'^\d{8}$').hasMatch(code) ||
        deviceName.trim().isEmpty ||
        deviceName.length > 80) {
      throw const ApiException(
        'invalid_pairing_input',
        controlOutcome: 'not-dispatched',
      );
    }
    if (_access == null) await access();
    await _request('pair', body: {'code': code, 'name': deviceName.trim()});
    return access();
  }

  Future<Access> cancelPairing() async {
    await _request('pair/cancel', body: {});
    return access();
  }

  Future<void> logout() async {
    try {
      if (_access != null) await _request('logout', body: {});
    } finally {
      await _endAccess();
    }
  }

  Future<void> _endAccess() async {
    // A closed instance has relinquished its host credentials to its successor.
    // In particular, a late logout response cannot delete a new pairing.
    if (_closed) return;
    _identityGeneration++;
    _live.clear();
    _livePublications.clear();
    _liveReadsIssued.clear();
    _liveReadsApplied.clear();
    _access = Access.fromJson({
      'status': 'ended',
      'bootId': '',
      'csrfToken': '',
      'experimentalEnabled': false,
    });
    _credentials = HostCredentials();
    for (final watcher in _watchers.toList()) {
      watcher.state = ConversationState(sessionId: watcher.sessionId);
      watcher.emit(const HostEvent(type: 'access-ended'), connected: false);
      watcher.stop();
    }
    await _writeCredentials(null);
  }

  Future<void> _saveCredentials() => _writeCredentials(_credentials);

  Future<void> _writeCredentials(HostCredentials? value) {
    final generation = _identityGeneration;
    final operation = _credentialMutation.then((_) async {
      if (_closed || generation != _identityGeneration) {
        return;
      }
      try {
        await _credentialStore.write(connection.storageKey, value);
      } catch (_) {
        throw const ApiException('credential_storage_unavailable');
      }
    });
    _credentialMutation = operation.then<void>((_) {}, onError: (Object _) {});
    return operation;
  }

  Map<String, String> _headers(Uri uri, {bool body = false}) {
    final headers = <String, String>{
      'Accept': 'application/json',
      'Origin': connection.origin.origin,
      'Cache-Control': 'no-store',
    };
    if (connection.isLan) {
      if (_credentials.bearerToken.isNotEmpty) {
        headers['Authorization'] = 'Bearer ${_credentials.bearerToken}';
      }
    } else {
      final cookies = _credentials.cookies
          .where((c) => c.matches(uri, _now()))
          .toList();
      if (cookies.isNotEmpty) {
        headers['Cookie'] = cookies
            .map((c) => '${c.name}=${c.value}')
            .join('; ');
      }
    }
    if (body) {
      headers['Content-Type'] = 'application/json';
      headers['X-CSRF-Token'] = _access?.csrfToken ?? '';
      if (supportsControl) headers['X-AgentKib-Protocol'] = '2';
    }
    return headers;
  }

  Future<void> _receiveCookies(http.StreamedResponse response, Uri uri) async {
    if (connection.isLan) return;
    final raw = response.headers['set-cookie'];
    if (raw == null) return;
    final values = [..._credentials.cookies];
    for (final part in raw.split(RegExp(r',(?=\s*[^;,=\s]+=)'))) {
      Cookie cookie;
      try {
        cookie = Cookie.fromSetCookieValue(part.trim());
      } on FormatException {
        continue;
      }
      if (cookie.domain != null &&
          cookie.domain!.replaceFirst(RegExp(r'^\.'), '').toLowerCase() !=
              uri.host.toLowerCase()) {
        continue;
      }
      final path = cookie.path?.startsWith('/') == true ? cookie.path! : '/';
      values.removeWhere(
        (c) => c.name == cookie.name && c.path == path && c.host == uri.host,
      );
      final expiry = cookie.maxAge != null
          ? _now().add(Duration(seconds: cookie.maxAge!))
          : cookie.expires;
      if (expiry != null && !expiry.isAfter(_now())) continue;
      values.add(
        StoredCookie(
          name: cookie.name,
          value: cookie.value,
          host: uri.host,
          path: path,
          secure: cookie.secure,
          expiresAt: expiry,
        ),
      );
    }
    _credentials = HostCredentials(cookies: values);
    await _saveCredentials();
  }

  void _checkRequest(String path, bool hasBody, bool mutation) {
    _ensureOpen();
    if (hasBody &&
        mutation &&
        !{'pair', 'pair/cancel', 'logout'}.contains(path) &&
        !supportsControl) {
      throw const ApiException(
        'incompatible_protocol',
        statusCode: 409,
        controlOutcome: 'not-dispatched',
      );
    }
    if (connection.isLan &&
        path != 'info' &&
        (_info == null ||
            (path != 'access' && _credentials.bearerToken.isEmpty))) {
      throw const ApiException(
        'access_ended',
        statusCode: 401,
        controlOutcome: 'not-dispatched',
      );
    }
  }

  Future<JsonMap> _object(
    String path, {
    JsonMap? body,
    Map<String, String>? query,
    bool mutation = true,
    CancellationToken? cancellation,
  }) async {
    final value = await _request(
      path,
      body: body,
      query: query,
      mutation: mutation,
      cancellation: cancellation,
    );
    return value == null ? const {} : jsonObject(value);
  }

  Future<Object?> _request(
    String path, {
    JsonMap? body,
    Map<String, String>? query,
    bool mutation = true,
    CancellationToken? cancellation,
  }) async {
    await _restore();
    _checkRequest(path, body != null, mutation);
    final uri = connection.endpoint(path, query);
    final abort = CancellationToken();
    final request =
        http.AbortableRequest(
            body == null ? 'GET' : 'POST',
            uri,
            abortTrigger: Future.any([
              abort.whenCancelled,
              _closedToken.whenCancelled,
              if (cancellation != null) cancellation.whenCancelled,
            ]),
          )
          ..followRedirects = false
          ..headers.addAll(_headers(uri, body: body != null));
    if (body != null) request.body = jsonEncode(body);
    final writes = body != null && mutation;
    final generation = _identityGeneration;
    try {
      return await (() async {
        final response = await _http.send(request);
        final value = await _decode(
          response,
          uri,
          mutation: writes,
          requestId: body?['requestId'] as String?,
          generation: generation,
          isCancelled: () =>
              abort.isCancelled || cancellation?.isCancelled == true,
        );
        if (_closed) {
          throw ApiException(
            'client_closed',
            controlOutcome: writes ? 'unknown' : null,
            requestId: body?['requestId'] as String?,
          );
        }
        if (generation != _identityGeneration) {
          throw const ApiException('stale_response');
        }
        return value;
      })().timeout(
        requestTimeout,
        onTimeout: () {
          abort.cancel();
          throw TimeoutException('request_timeout');
        },
      );
    } on ApiException {
      rethrow;
    } on FormatException {
      throw ApiException(
        'invalid_response',
        controlOutcome: writes ? 'unknown' : null,
        requestId: body?['requestId'] as String?,
      );
    } catch (_) {
      throw ApiException(
        cancellation?.isCancelled == true
            ? 'request_cancelled'
            : 'connection_failed',
        controlOutcome: writes ? 'unknown' : null,
        requestId: body?['requestId'] as String?,
      );
    }
  }

  Future<Object?> _decode(
    http.StreamedResponse response,
    Uri uri, {
    bool mutation = false,
    String? requestId,
    int? generation,
    bool Function()? isCancelled,
  }) async {
    if (response.statusCode >= 300 && response.statusCode < 400) {
      await response.stream.listen(null).cancel();
      throw ApiException(
        'redirect_rejected',
        statusCode: response.statusCode,
        controlOutcome: mutation ? 'unknown' : null,
        requestId: requestId,
      );
    }
    final bytes = <int>[];
    await for (final chunk in response.stream) {
      if (bytes.length + chunk.length > 8 * 1024 * 1024) {
        throw ApiException(
          'response_too_large',
          controlOutcome: mutation ? 'unknown' : null,
          requestId: requestId,
        );
      }
      bytes.addAll(chunk);
    }
    if (_closed) {
      throw ApiException(
        'client_closed',
        controlOutcome: mutation ? 'unknown' : null,
        requestId: requestId,
      );
    }
    if (isCancelled?.call() == true) {
      throw ApiException(
        'request_cancelled',
        controlOutcome: mutation ? 'unknown' : null,
        requestId: requestId,
      );
    }
    if (generation != null && generation != _identityGeneration) {
      throw ApiException(
        'stale_response',
        controlOutcome: mutation ? 'unknown' : null,
        requestId: requestId,
      );
    }
    // Even an HTML proxy response must revoke the current access on 401.
    if (response.statusCode == 401 && _access?.approved == true) {
      await _endAccess();
    }
    Object? value;
    if (bytes.isNotEmpty) {
      try {
        value = jsonDecode(utf8.decode(bytes));
      } on FormatException {
        throw ApiException(
          'invalid_response',
          statusCode: response.statusCode,
          controlOutcome: mutation ? 'unknown' : null,
          requestId: requestId,
        );
      }
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      final data = value is Map ? jsonObject(value) : const <String, Object?>{};
      final candidate = data['code'] ?? data['error'];
      final outcome = data['controlOutcome'];
      throw ApiException(
        candidate is String ? candidate : 'request_failed',
        statusCode: response.statusCode,
        controlOutcome: outcome == 'not-dispatched' || outcome == 'unknown'
            ? outcome as String
            : mutation
            ? 'unknown'
            : null,
        requestId: requestId,
      );
    }
    await _receiveCookies(response, uri);
    return value;
  }

  Future<ConversationCatalog> catalog() async =>
      ConversationCatalog.fromJson(await _object('catalog'));
  Future<ConversationEventPage> events(
    String sessionId, {
    String? cursor,
  }) async => ConversationEventPage.fromJson(
    await _object(
      'events',
      query: {'sessionId': sessionId, 'limit': '50', 'cursor': ?cursor},
    ),
  );
  Future<LiveState> live(String sessionId) async {
    final publication = _livePublications[sessionId] ?? 0;
    final read = (_liveReadsIssued[sessionId] ?? 0) + 1;
    _liveReadsIssued[sessionId] = read;
    final result = LiveState.fromJson(
      await _object('live', query: {'sessionId': sessionId}),
    );
    if (result.sessionId != sessionId) {
      throw const ApiException('session_mismatch');
    }
    // A concurrent stream baseline/state is authoritative. Native ownership can
    // reset revision, so numeric max(revision) is unsafe across epochs.
    if ((publication != (_livePublications[sessionId] ?? 0) ||
            read < (_liveReadsApplied[sessionId] ?? 0)) &&
        _live[sessionId] != null) {
      return _live[sessionId]!;
    }
    _live[sessionId] = result;
    _liveReadsApplied[sessionId] = read;
    return result;
  }

  void _publishLive(String sessionId, LiveState live) {
    _live[sessionId] = live;
    _livePublications[sessionId] = (_livePublications[sessionId] ?? 0) + 1;
  }

  Future<ControlReceipt> receipt(String requestId) async =>
      ControlReceipt.fromJson(
        await _object('requests/${Uri.encodeComponent(requestId)}'),
      );
  String _scope() {
    final device = _access?.device;
    if (_access?.approved != true || device == null || device.id.isEmpty) {
      throw const ApiException(
        'access_ended',
        statusCode: 401,
        controlOutcome: 'not-dispatched',
      );
    }
    return jsonEncode([connection.storageKey, device.id]);
  }

  Future<List<PendingControl>> pendingControls() async =>
      _pendingStore.read(_scope());
  Future<List<PendingControl>> reconcilePending() async {
    final scope = _scope();
    final generation = _identityGeneration;
    final entries = await _pendingStore.read(scope);
    for (final entry in entries) {
      final result = await receipt(entry.requestId);
      if (generation != _identityGeneration) {
        throw const ApiException('stale_response');
      }
      if (!result.found || result.requestId != entry.requestId) continue;
      if (!result.isLegacyPrepared &&
          (result.json['recovery'] != null ||
              (entry.sessionId != null &&
                  result.sessionId != entry.sessionId) ||
              result.operation != entry.kind ||
              (entry.workspaceId != null &&
                  result.workspaceId != null &&
                  result.workspaceId != entry.workspaceId))) {
        continue;
      }
      if (result.status == 'accepted' || result.status == 'not-dispatched') {
        await _forget(scope, entry.requestId);
      }
    }
    return _pendingStore.read(scope);
  }

  Future<void> _updatePending(
    String scope,
    List<PendingControl> Function(List<PendingControl>) update,
  ) {
    final operation = _pendingMutation.then((_) async {
      final entries = await _pendingStore.read(scope);
      await _pendingStore.write(scope, update(entries));
    });
    _pendingMutation = operation.then<void>((_) {}, onError: (Object _) {});
    return operation;
  }

  Future<void> _forget(String scope, String id) => _updatePending(
    scope,
    (entries) => entries.where((v) => v.requestId != id).toList(),
  );

  void _guard(ControlContext context, {String? permission}) {
    _ensureOpen();
    final access = _access;
    if (access?.approved != true ||
        access?.experimentalEnabled != true ||
        access?.protocolVersion != 2 ||
        context.bootId.isEmpty ||
        context.sessionId.isEmpty ||
        context.expectedRevision < 0 ||
        access?.bootId != context.bootId) {
      throw const ApiException(
        'control_not_ready',
        controlOutcome: 'not-dispatched',
      );
    }
    if (permission != null && access!.device?.json[permission] != true) {
      throw const ApiException(
        'permission_denied',
        statusCode: 403,
        controlOutcome: 'not-dispatched',
      );
    }
    final current = _live[context.sessionId];
    if (current != null && current.revision != context.expectedRevision) {
      throw const ApiException(
        'revision_conflict',
        statusCode: 409,
        controlOutcome: 'not-dispatched',
      );
    }
  }

  Future<ControlResult> _control(
    String path,
    String kind,
    JsonMap body, {
    String? agent,
  }) async {
    final scope = _scope();
    final generation = _identityGeneration;
    final sessionId = body['sessionId'] as String?,
        workspaceId = body['workspaceId'] as String?;
    final key = '$scope:${sessionId ?? 'create'}';
    if (!_controlFlights.add(key)) {
      throw const ApiException(
        'control_in_flight',
        controlOutcome: 'not-dispatched',
      );
    }
    final id = _requestId();
    var remembered = false;
    try {
      try {
        await _updatePending(scope, (pending) {
          if (pending.any(
            (v) => sessionId != null
                ? v.sessionId == sessionId &&
                      (kind != 'reconcile' || v.kind == 'reconcile')
                : v.kind == 'create',
          )) {
            throw const ApiException(
              'control_outcome_unconfirmed',
              controlOutcome: 'not-dispatched',
            );
          }
          if (pending.length >= 100) {
            throw const ApiException(
              'pending_control_capacity',
              controlOutcome: 'not-dispatched',
            );
          }
          return [
            ...pending,
            PendingControl(
              requestId: id,
              kind: kind,
              sessionId: sessionId,
              workspaceId: workspaceId,
              agent: agent,
            ),
          ];
        });
        remembered = true;
      } on ApiException {
        rethrow;
      } catch (_) {
        throw const ApiException(
          'pending_storage_unavailable',
          controlOutcome: 'not-dispatched',
        );
      }
      if (_closed ||
          generation != _identityGeneration ||
          _access?.approved != true) {
        throw const ApiException(
          'control_not_ready',
          controlOutcome: 'not-dispatched',
        );
      }
      final data = await _object(path, body: {...body, 'requestId': id});
      await _forget(scope, id);
      return ControlResult.fromJson({...data, 'requestId': id});
    } on ApiException catch (error) {
      if (remembered && error.controlOutcome == 'not-dispatched') {
        await _forget(scope, id);
      }
      throw ApiException(
        error.code,
        statusCode: error.statusCode,
        controlOutcome:
            error.controlOutcome ?? (remembered ? 'unknown' : 'not-dispatched'),
        requestId: id,
      );
    } catch (_) {
      throw ApiException(
        'control_outcome_unconfirmed',
        controlOutcome: remembered ? 'unknown' : 'not-dispatched',
        requestId: id,
      );
    } finally {
      _controlFlights.remove(key);
    }
  }

  Future<ControlResult> send(
    ControlContext context, {
    String text = '',
    List<String> attachmentIds = const [],
    List<String> resourceIds = const [],
    List<HistoryReference> historyReferences = const [],
  }) {
    _guard(context, permission: 'send');
    if (!validMessage(text) ||
        text.trim().isEmpty &&
            attachmentIds.isEmpty &&
            resourceIds.isEmpty &&
            historyReferences.isEmpty) {
      throw const ApiException(
        'invalid_message',
        controlOutcome: 'not-dispatched',
      );
    }
    if (historyReferences.length > 5) {
      throw const ApiException(
        'too_many_references',
        controlOutcome: 'not-dispatched',
      );
    }
    final current = _live[context.sessionId];
    if (current != null &&
        (!current.sendEnabled || current.activity == 'compacting')) {
      throw const ApiException(
        'send_unavailable',
        controlOutcome: 'not-dispatched',
      );
    }
    return _control('send', 'send', {
      ...context.toJson(),
      'text': text,
      if (attachmentIds.isNotEmpty) 'attachmentIds': attachmentIds,
      if (resourceIds.isNotEmpty) 'resourceIds': resourceIds,
      if (historyReferences.isNotEmpty)
        'historyReferences': historyReferences.map((v) => v.toJson()).toList(),
    });
  }

  Future<ControlResult> stop(ControlContext context) {
    _guard(context, permission: 'send');
    if (context.turnId == null) {
      throw const ApiException(
        'missing_turn',
        controlOutcome: 'not-dispatched',
      );
    }
    return _control('stop', 'stop', {
      ...context.toJson(),
      'turnId': context.turnId,
    });
  }

  Future<ControlResult> approve(
    ControlContext context, {
    required Approval approval,
    String? decision,
    Object? nativeDecision,
    bool confirmExtendedScope = false,
  }) {
    _guard(context, permission: 'approve');
    final current = _live[context.sessionId];
    if (!approval.supported ||
        current == null ||
        !current.approvals.any((v) => sameJson(v.json, approval.json))) {
      throw const ApiException(
        'approval_changed',
        controlOutcome: 'not-dispatched',
      );
    }
    if (nativeDecision != null) {
      if (_access?.device?.extendedApproval != true) {
        throw const ApiException(
          'permission_denied',
          statusCode: 403,
          controlOutcome: 'not-dispatched',
        );
      }
      final options = approval.decisionOptions.where(
        (v) => sameJson(v.decision, nativeDecision),
      );
      if (options.isEmpty || decision != null) {
        throw const ApiException(
          'invalid_decision',
          controlOutcome: 'not-dispatched',
        );
      }
      if (options.first.scope != 'once' && !confirmExtendedScope) {
        throw const ApiException(
          'extended_scope_confirmation_required',
          controlOutcome: 'not-dispatched',
        );
      }
    } else if (decision == null ||
        approval.decisionOptions.isNotEmpty ||
        !approval.availableDecisions.contains(decision) ||
        !(approval.method == 'claude/can_use_tool'
                ? ['allow', 'deny']
                : approval.method == 'session/request_permission'
                ? approval.options.map((v) => v.optionId).toList()
                : ['accept', 'decline', 'cancel'])
            .contains(decision)) {
      throw const ApiException(
        'invalid_decision',
        controlOutcome: 'not-dispatched',
      );
    }
    return _control('approve', 'approve', {
      ...context.toJson(),
      'turnId': approval.turnId,
      'approvalId': approval.requestId,
      if (nativeDecision != null)
        'nativeDecision': nativeDecision
      else
        'decision': decision,
    });
  }

  Future<ControlResult> answer(
    ControlContext context, {
    required UserQuestionRequest question,
    required Map<String, List<String>> answers,
  }) {
    _guard(context, permission: 'send');
    final current = _live[context.sessionId];
    if (!question.supported ||
        current == null ||
        !current.questions.any((v) => sameJson(v.json, question.json))) {
      throw const ApiException(
        'question_changed',
        controlOutcome: 'not-dispatched',
      );
    }
    final questions = question.questions;
    if (questions.isEmpty ||
        questions.map((v) => v.id).toSet().length != questions.length ||
        answers.length != questions.length) {
      throw const ApiException(
        'invalid_answers',
        controlOutcome: 'not-dispatched',
      );
    }
    for (final q in questions) {
      final values = answers[q.id];
      if (values == null ||
          values.isEmpty ||
          !q.multiSelect && values.length != 1 ||
          values.toSet().length != values.length ||
          values.any(
            (v) =>
                v.trim().isEmpty ||
                v.length > 4096 ||
                utf8.encode(v).length > 8192 ||
                !q.allowCustom && !q.options.any((o) => o.label == v),
          )) {
        throw const ApiException(
          'invalid_answers',
          controlOutcome: 'not-dispatched',
        );
      }
    }
    return _control('answer', 'answer', {
      ...context.toJson(),
      'turnId': question.turnId,
      'questionId': question.requestId,
      'answers': answers,
    });
  }

  String _agent(String agent) {
    if (agent != 'codex' && agent != 'claude-code') {
      throw const ApiException(
        'unsupported_agent',
        controlOutcome: 'not-dispatched',
      );
    }
    return agent;
  }

  Map<String, String> _agentQuery(String sessionId, String agent) => {
    'sessionId': sessionId,
    if (_agent(agent) != 'codex') 'agent': agent,
  };
  Future<ManagedOptions> managedOptions({String agent = 'codex'}) async =>
      ManagedOptions.fromJson(
        await _object(
          'managed/options',
          query: {if (_agent(agent) != 'codex') 'agent': agent},
        ),
      );
  Future<ManagedInspection> managedInspect(
    String sessionId, {
    String agent = 'codex',
  }) async => ManagedInspection.fromJson(
    await _object(
      'managed/inspect',
      query: {'sessionId': sessionId, 'agent': _agent(agent)},
    ),
  );
  Future<SessionCapabilities> sessionCapabilities(
    String sessionId, {
    String agent = 'codex',
  }) async => SessionCapabilities.fromJson(
    await _object(
      agent == 'codex' ? 'codex/capabilities' : 'managed/capabilities',
      query: _agentQuery(sessionId, agent),
    ),
  );
  Future<SessionSettings> sessionSettings(
    String sessionId, {
    String agent = 'codex',
  }) async => SessionSettings.fromJson(
    await _object(
      agent == 'codex' ? 'codex/session-settings' : 'managed/settings',
      query: _agentQuery(sessionId, agent),
    ),
  );
  Future<SessionQueue> sessionQueue(
    String sessionId, {
    String agent = 'codex',
  }) async => SessionQueue.fromJson(
    await _object(
      agent == 'codex' ? 'codex/queue' : 'managed/queue',
      query: _agentQuery(sessionId, agent),
    ),
  );
  Future<SessionGoalState> sessionGoals(
    String sessionId, {
    String agent = 'codex',
  }) async => SessionGoalState.fromJson(
    await _object(
      agent == 'codex' ? 'codex/goals' : 'managed/goals',
      query: _agentQuery(sessionId, agent),
    ),
  );
  Future<SessionResources> sessionResources(
    String sessionId, {
    String agent = 'codex',
    String? directoryId,
  }) async => SessionResources.fromJson(
    await _object(
      agent == 'codex' ? 'codex/context-options' : 'managed/resources',
      query: {..._agentQuery(sessionId, agent), 'directoryId': ?directoryId},
    ),
  );
  Future<ControlResult> managedAction(
    String operation, {
    String agent = 'codex',
    String? sessionId,
    String? workspaceId,
    String? name,
    String? model,
    String? effort,
    String? permissionMode,
    int? expectedRevision,
    bool? handoffConfirmed,
    String? handoffFingerprint,
  }) {
    _agent(agent);
    if (!{'create', 'adopt', 'release', 'reconcile'}.contains(operation)) {
      throw const ApiException(
        'invalid_operation',
        controlOutcome: 'not-dispatched',
      );
    }
    if (_access?.device?.manage != true ||
        _access?.experimentalEnabled != true ||
        !supportsControl) {
      throw const ApiException(
        'permission_denied',
        controlOutcome: 'not-dispatched',
      );
    }
    if (operation == 'create' ? workspaceId == null : sessionId == null) {
      throw const ApiException(
        'missing_target',
        controlOutcome: 'not-dispatched',
      );
    }
    if (operation == 'adopt' &&
        (handoffConfirmed != true ||
            agent == 'claude-code' &&
                (handoffFingerprint == null || handoffFingerprint.isEmpty))) {
      throw const ApiException(
        'handoff_confirmation_required',
        controlOutcome: 'not-dispatched',
      );
    }
    return _control('managed/$operation', operation, {
      'agent': agent,
      'bootId': _access!.bootId,
      'sessionId': ?sessionId,
      'workspaceId': ?workspaceId,
      'name': ?name,
      'model': ?model,
      'effort': ?effort,
      'permissionMode': ?permissionMode,
      'expectedRevision': ?expectedRevision,
      'handoffConfirmed': ?handoffConfirmed,
      'handoffFingerprint': ?handoffFingerprint,
    }, agent: agent);
  }

  static const sessionActions = {
    'resume',
    'inspect',
    'steer',
    'queue-add',
    'queue-update',
    'queue-delete',
    'queue-reorder',
    'queue-start',
    'queue-pause',
    'queue-resume',
    'rename',
    'archive',
    'unarchive',
    'fork',
    'settings',
    'goal-set',
    'goal-pause',
    'goal-resume',
    'goal-clear',
  };
  static const actionParameters = {
    'handoffConfirmed',
    'turnId',
    'name',
    'text',
    'attachmentIds',
    'resourceIds',
    'queuedSubmissionId',
    'queuedSubmissionIds',
    'model',
    'effort',
    'mode',
    'policyId',
    'serviceTierId',
    'restoreDefaults',
    'objective',
    'intent',
    'tokenBudget',
    'permissionMode',
    'historyReferences',
  };
  Future<ControlResult> sessionAction(
    String action,
    ControlContext context, {
    String agent = 'codex',
    JsonMap parameters = const {},
  }) async {
    _agent(agent);
    if (!sessionActions.contains(action) ||
        parameters.keys.any((key) => !actionParameters.contains(key))) {
      throw const ApiException(
        'invalid_operation',
        controlOutcome: 'not-dispatched',
      );
    }
    if (action == 'inspect' && agent != 'codex') {
      final inspection = await managedInspect(context.sessionId, agent: agent);
      return ControlResult.fromJson({'context': inspection.json});
    }
    _guard(context);
    if (agent == 'codex' &&
        ({'queue-pause', 'queue-resume'}.contains(action) ||
            parameters.containsKey('effort') && parameters['effort'] == null)) {
      throw const ApiException(
        'operation_unavailable',
        controlOutcome: 'not-dispatched',
      );
    }
    final path = agent == 'codex' ? 'codex/$action' : 'managed/action';
    return _control(path, action, {
      ...parameters,
      ...context.toJson(),
      if (agent != 'codex') 'agent': agent,
      if (agent != 'codex') 'operation': action,
    }, agent: agent);
  }

  Future<List<UploadedAttachment>> attachments(String sessionId) async {
    final value = await _object('attachments', query: {'sessionId': sessionId});
    return _models(value['attachments'], UploadedAttachment.fromJson);
  }

  Future<void> deleteAttachment(
    String sessionId,
    String attachmentId, {
    required String version,
  }) async {
    await _request(
      'attachments/delete',
      body: {
        'sessionId': sessionId,
        'attachmentId': attachmentId,
        'version': version,
      },
    );
  }

  Future<UploadedAttachment> uploadAttachment(
    String sessionId, {
    required String name,
    required String mime,
    List<int>? bytes,
    Stream<List<int>>? stream,
    int? length,
    void Function(int sent, int total)? onProgress,
    CancellationToken? cancellation,
  }) async {
    _ensureOpen();
    await _restore();
    _ensureOpen();
    if (cancellation?.isCancelled == true) {
      throw const ApiException(
        'request_cancelled',
        controlOutcome: 'not-dispatched',
      );
    }
    final generation = _identityGeneration;
    if ((bytes == null) == (stream == null)) {
      throw ArgumentError('Provide bytes or stream');
    }
    final total = bytes?.length ?? length;
    if (total == null || total < 0 || total > 100 * 1024 * 1024) {
      throw const ApiException(
        'invalid_attachment_size',
        controlOutcome: 'not-dispatched',
      );
    }
    if (connection.isLan ||
        _access?.device?.attachments != true ||
        !supportsControl) {
      throw const ApiException(
        'attachments_unavailable',
        controlOutcome: 'not-dispatched',
      );
    }
    final uri = connection.endpoint('attachments', {
      'sessionId': sessionId,
      'name': name,
      'mime': mime,
    });
    final abort = CancellationToken();
    final abortSignal = Future.any([
      abort.whenCancelled,
      _closedToken.whenCancelled,
      if (cancellation != null) cancellation.whenCancelled,
    ]);
    final request =
        http.AbortableStreamedRequest('POST', uri, abortTrigger: abortSignal)
          ..followRedirects = false
          ..contentLength = total
          ..headers.addAll(_headers(uri, body: true));
    request.headers['Content-Type'] = 'application/octet-stream';
    try {
      return await (() async {
        final responseFuture = _http.send(request);
        // Attach a handler immediately so a header failure cannot become an
        // uncaught error while the producer is still yielding file chunks.
        final responseResult = responseFuture.then<Object>(
          (v) => v,
          onError: (Object error) => error,
        );
        var sent = 0;
        final source = StreamIterator(stream ?? Stream.value(bytes!));
        try {
          while (await Future.any([
            source.moveNext(),
            abortSignal.then<bool>(
              (_) => throw const ApiException('request_cancelled'),
            ),
          ])) {
            final chunk = source.current;
            if (_closed || cancellation?.isCancelled == true) {
              throw const ApiException('request_cancelled');
            }
            sent += chunk.length;
            if (sent > total) {
              throw const ApiException('attachment_length_mismatch');
            }
            request.sink.add(chunk);
            onProgress?.call(sent, total);
          }
          if (sent != total) {
            throw const ApiException('attachment_length_mismatch');
          }
          await request.sink.close();
        } catch (_) {
          abort.cancel();
          rethrow;
        } finally {
          await source.cancel();
        }
        final response = await responseResult;
        if (response is! http.StreamedResponse) {
          throw const ApiException('upload_failed');
        }
        return UploadedAttachment.fromJson(
          jsonObject(
            await _decode(
              response,
              uri,
              generation: generation,
              isCancelled: () =>
                  abort.isCancelled || cancellation?.isCancelled == true,
            ),
          ),
        );
      })().timeout(
        uploadTimeout,
        onTimeout: () {
          abort.cancel();
          throw const ApiException('upload_timeout');
        },
      );
    } on ApiException {
      rethrow;
    } catch (_) {
      throw const ApiException('upload_failed');
    }
  }

  Future<List<WorkspaceSummary>> fileWorkspaces() async => _models(
    (await _object('files/workspaces'))['workspaces'],
    WorkspaceSummary.fromJson,
  );
  Future<ArtifactListing> listFiles(
    String workspaceId, {
    String? directoryId,
  }) async => ArtifactListing.fromJson(
    await _object(
      'files/list',
      query: {'workspaceId': workspaceId, 'directoryId': ?directoryId},
    ),
  );
  Future<ArtifactPage> artifacts(
    String workspaceId,
    String sessionId, {
    String? cursor,
  }) async => ArtifactPage.fromJson(
    await _object(
      'artifacts',
      query: {
        'workspaceId': workspaceId,
        'sessionId': sessionId,
        'cursor': ?cursor,
      },
    ),
  );
  Future<String> fileText(
    String workspaceId,
    String artifactId,
    String revision, {
    CancellationToken? cancellation,
  }) async {
    final value = await _object(
      'files/text',
      query: {
        'workspaceId': workspaceId,
        'artifactId': artifactId,
        'revision': revision,
      },
      cancellation: cancellation,
    );
    return value['text'] as String? ?? '';
  }

  Future<ArtifactTicket> artifactTicket(
    String workspaceId,
    String artifactId, {
    bool download = false,
  }) async {
    final ticket = ArtifactTicket.fromJson(
      await _object(
        'artifact-tickets',
        body: {
          'workspaceId': workspaceId,
          'artifactId': artifactId,
          if (download) 'download': true,
        },
      ),
    );
    if (ticket.url.scheme != 'https' || ticket.url.userInfo.isNotEmpty) {
      throw const ApiException('invalid_preview_url');
    }
    return ticket;
  }

  Future<GitDiff?> diff(
    String workspaceId, {
    String kind = 'worktree',
    String? oid,
    String? path,
  }) async {
    if (!{'worktree', 'staged', 'commit'}.contains(kind)) {
      throw const ApiException('invalid_diff_kind');
    }
    if (kind == 'commit' &&
        (oid == null || !RegExp(r'^[a-fA-F0-9]{40,64}$').hasMatch(oid))) {
      throw const ApiException('invalid_commit');
    }
    final value = await _request(
      'diff',
      query: {
        'workspaceId': workspaceId,
        'kind': kind,
        'oid': ?oid,
        'path': ?path,
      },
    );
    return value == null ? null : GitDiff.fromJson(jsonObject(value));
  }

  Future<HistorySearchResult> historySearch(
    HistorySearchQuery query, {
    CancellationToken? cancellation,
  }) async => HistorySearchResult.fromJson(
    await _object(
      'history/search',
      body: query.toJson(),
      mutation: false,
      cancellation: cancellation,
    ),
  );
  Future<HistoryLocatedRecord> historyLocate(
    HistoryLocation location, {
    CancellationToken? cancellation,
  }) async => HistoryLocatedRecord.fromJson(
    await _object(
      'history/locate',
      body: location.toJson(),
      mutation: false,
      cancellation: cancellation,
    ),
  );
  Future<HistoryReferencesResult> historyReferences(
    List<HistoryReference> references,
  ) async {
    if (references.length > 5) throw const ApiException('too_many_references');
    return HistoryReferencesResult.fromJson(
      await _object(
        'history/references',
        body: {'references': references.map((v) => v.toJson()).toList()},
        mutation: false,
      ),
    );
  }

  Future<HistorySearchStatus> historyStatus() async =>
      HistorySearchStatus.fromJson(await _object('history/status'));
  Future<HistorySearchStatus> historyConfigure(bool enabled) async =>
      HistorySearchStatus.fromJson(
        await _object('history/configure', body: {'enabled': enabled}),
      );
  Future<HistorySearchStatus> historyClear() async =>
      HistorySearchStatus.fromJson(await _object('history/clear', body: {}));
  Future<HistorySearchStatus> historyRebuild() async =>
      HistorySearchStatus.fromJson(await _object('history/rebuild', body: {}));
  static List<T> _models<T>(Object? value, T Function(JsonMap) parse) {
    if (value is! List) throw const FormatException('Expected a list');
    return List.unmodifiable(value.map((v) => parse(jsonObject(v))));
  }

  /// One subscription per selected session, plus optionally sessionId="" for
  /// catalog/control invalidations. Cancel on background and recreate on resume.
  Stream<ConversationUpdate> watchSession(String sessionId) {
    _ensureOpen();
    final watcher = _SessionWatcher(this, sessionId);
    _watchers.add(watcher);
    return watcher.controller.stream;
  }

  Future<void> _runWatcher(_SessionWatcher watcher) async {
    var consecutiveResync = 0;
    while (!watcher.stopped && !_closed) {
      final token = CancellationToken();
      watcher.connectionToken = token;
      StreamIterator<String>? chunks;
      String? disconnectReason;
      unawaited(token.whenCancelled.then((_) => chunks?.cancel()));
      try {
        if (_access?.approved != true || !supportsControl) {
          throw const ApiException('control_not_ready');
        }
        final query = {
          'protocolVersion': '2',
          if (watcher.sessionId.isNotEmpty) 'sessionId': watcher.sessionId,
          if (watcher.state.cursor != null &&
              watcher.state.resyncRequired == null)
            'afterCursor': watcher.state.cursor!,
        };
        final uri = connection.endpoint('stream', query);
        final request =
            http.AbortableRequest(
                'GET',
                uri,
                abortTrigger: Future.any([
                  token.whenCancelled,
                  watcher.stopToken.whenCancelled,
                  _closedToken.whenCancelled,
                ]),
              )
              ..followRedirects = false
              ..headers.addAll(_headers(uri));
        request.headers['Accept'] = 'text/event-stream';
        final response = await _http
            .send(request)
            .timeout(
              requestTimeout,
              onTimeout: () {
                disconnectReason = 'stream_connect_timeout';
                token.cancel();
                throw TimeoutException('stream_connect_timeout');
              },
            );
        if (watcher.stopped || _closed || token.isCancelled) {
          await response.stream.listen(null).cancel();
          continue;
        }
        if (response.statusCode == 401 || response.statusCode == 403) {
          await response.stream.listen(null).cancel();
          await _endAccess();
          return;
        }
        if (response.statusCode != 200 ||
            !(response.headers['content-type'] ?? '').contains(
              'text/event-stream',
            )) {
          await response.stream.listen(null).cancel();
          throw const ApiException('stream_unavailable');
        }
        watcher.state = watcher.state.copyWith(ready: false);
        watcher.emit(const HostEvent(type: 'connected'));
        final frames = <SseFrame>[];
        final parser = SseParser(frames.add);
        chunks = StreamIterator(
          response.stream
              .where((bytes) => bytes.isNotEmpty)
              .timeout(
                streamIdleTimeout,
                onTimeout: (sink) {
                  disconnectReason = 'stream_idle_timeout';
                  sink.addError(TimeoutException('stream_idle_timeout'));
                  sink.close();
                  token.cancel();
                },
              )
              .transform(utf8.decoder),
        );
        while (await chunks.moveNext()) {
          if (watcher.stopped || _closed || token.isCancelled) break;
          parser.add(chunks.current);
          for (final frame in frames) {
            if (watcher.stopped || _closed || token.isCancelled) break;
            final data = frame.data.isEmpty
                ? const <String, Object?>{}
                : jsonObject(jsonDecode(frame.data));
            final event = HostEvent(
              type: frame.event,
              data: data,
              cursor: frame.id,
            );
            if (event.type == 'access-ended') {
              await _endAccess();
              return;
            }
            if (event.type == 'access-changed') {
              await access();
              if (_access?.approved != true) return;
              if (token.isCancelled) break;
            }
            if (event.type == 'unavailable') {
              watcher.state = watcher.state.copyWith(ready: false);
              watcher.emit(event, connected: false);
              continue;
            }
            if (event.type == 'session-event') {
              final previousLive = watcher.state.live;
              final next = reduceSessionEvent(
                watcher.state,
                event.sessionEvent!,
              );
              watcher.state = next;
              if (next.resyncRequired != null) {
                watcher.emit(event, connected: false);
                token.cancel();
                if (++consecutiveResync >= 3) {
                  throw const ApiException('stream_recovery_failed');
                }
                throw const _Resync();
              }
              if (next.live != null && !identical(next.live, previousLive)) {
                _publishLive(watcher.sessionId, next.live!);
              }
            } else if (event.type == 'session-ready') {
              final cursor = data['cursor'];
              if (cursor is String &&
                  watcher.state.cursor == cursor &&
                  watcher.state.resyncRequired == null) {
                watcher.state = watcher.state.copyWith(ready: true);
                consecutiveResync = 0;
              }
            }
            watcher.emit(event);
          }
          frames.clear();
        }
        if (!watcher.stopped && !_closed) {
          watcher.state = watcher.state.copyWith(ready: false);
          watcher.emit(
            HostEvent(
              type: 'disconnected',
              data: {'reason': disconnectReason ?? 'stream_closed'},
            ),
            connected: false,
          );
        }
      } on _Resync {
        // The retained state rejects old epochs; no cursor is sent until a new
        // baseline replaces the rejected projection.
      } catch (error, stack) {
        if (watcher.stopped || _closed) return;
        if (error is FormatException || error is TypeError) {
          watcher.state = watcher.state.copyWith(
            ready: false,
            resyncRequired: 'invalid-event',
          );
          if (++consecutiveResync >= 3) {
            watcher.controller.addError(
              const ApiException('stream_recovery_failed'),
              stack,
            );
            watcher.stop();
            return;
          }
        }
        if (error is ApiException &&
            {
              'control_not_ready',
              'stream_recovery_failed',
            }.contains(error.code)) {
          watcher.controller.addError(error, stack);
          watcher.stop();
          return;
        }
        watcher.state = watcher.state.copyWith(ready: false);
        watcher.emit(
          HostEvent(
            type: 'disconnected',
            data: {
              'reason':
                  disconnectReason ??
                  (error is FormatException || error is TypeError
                      ? 'stream_invalid_event'
                      : error is ApiException &&
                            error.code == 'stream_unavailable'
                      ? 'stream_unavailable'
                      : 'stream_connection_failed'),
            },
          ),
          connected: false,
        );
      } finally {
        token.cancel();
        await chunks?.cancel();
      }
      if (!watcher.stopped && !_closed) {
        await Future.any([
          Future<void>.delayed(reconnectDelay),
          watcher.stopToken.whenCancelled,
          _closedToken.whenCancelled,
        ]);
      }
    }
  }

  void close() {
    if (_closed) return;
    _closed = true;
    _identityGeneration++;
    _closedToken.cancel();
    for (final watcher in _watchers.toList()) {
      watcher.stop();
    }
    _live.clear();
    _livePublications.clear();
    _liveReadsIssued.clear();
    _liveReadsApplied.clear();
    _http.close();
  }

  /// Close before handing the same persistent stores to a replacement client.
  /// Already started OS storage writes cannot be cancelled; this fence lets the
  /// successor read only after the previous instance has finished publishing.
  Future<void> closeAndWait() async {
    close();
    while (true) {
      final credentials = _credentialMutation, pending = _pendingMutation;
      await Future.wait([credentials, pending]);
      // A completed pending reservation may enqueue its not-dispatched cleanup.
      await Future<void>.value();
      if (identical(credentials, _credentialMutation) &&
          identical(pending, _pendingMutation)) {
        return;
      }
    }
  }
}

class _Resync implements Exception {
  const _Resync();
}

class _SessionWatcher {
  _SessionWatcher(this.client, this.sessionId)
    : state = ConversationState(sessionId: sessionId) {
    controller = StreamController<ConversationUpdate>(
      onListen: () {
        unawaited(client._runWatcher(this));
      },
      onCancel: stop,
    );
  }
  final AgentKibClient client;
  final String sessionId;
  late final StreamController<ConversationUpdate> controller;
  ConversationState state;
  final CancellationToken stopToken = CancellationToken();
  CancellationToken? connectionToken;
  bool stopped = false;
  void emit(HostEvent event, {bool connected = true}) {
    if (!stopped && !controller.isClosed) {
      controller.add(
        ConversationUpdate(state: state, event: event, connected: connected),
      );
    }
  }

  void stop() {
    if (stopped) return;
    stopped = true;
    stopToken.cancel();
    connectionToken?.cancel();
    client._watchers.remove(this);
    unawaited(controller.close());
  }
}
