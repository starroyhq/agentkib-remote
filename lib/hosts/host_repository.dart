import 'dart:async';
import 'dart:convert';
import 'package:agentkib_client/agentkib_client.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../core/providers.dart';
import '../core/secret_store.dart';
import '../core/development_transport.dart';
import '../core/diagnostics.dart';
import '../core/session_visibility.dart';
import '../core/network_monitor.dart';

class SecureHostCredentials implements CredentialStore {
  SecureHostCredentials(this.store);
  final SecretStore store;
  String _key(String host) =>
      'host.credentials.${sha256.convert(utf8.encode(host))}';
  @override
  Future<HostCredentials?> read(String hostKey) async {
    final value = await store.read(_key(hostKey));
    return value == null
        ? null
        : HostCredentials.fromJson(jsonObject(jsonDecode(value)));
  }

  @override
  Future<void> write(String hostKey, HostCredentials? credentials) =>
      credentials == null
      ? store.delete(_key(hostKey))
      : store.write(_key(hostKey), jsonEncode(credentials.toJson()));
}

class SecurePendingControls implements PendingControlStore {
  SecurePendingControls(this.store);
  final SecretStore store;
  String _key(String scope) =>
      'host.pending.${sha256.convert(utf8.encode(scope))}';
  @override
  Future<List<PendingControl>> read(String scope) async {
    final value = await store.read(_key(scope));
    return value == null
        ? []
        : (jsonDecode(value) as List<Object?>)
              .map((v) => PendingControl.fromJson(jsonObject(v)))
              .toList();
  }

  @override
  Future<void> write(String scope, List<PendingControl> entries) => store.write(
    _key(scope),
    jsonEncode(entries.map((v) => v.toJson()).toList()),
  );
}

class SavedHost {
  const SavedHost({required this.address, required this.name});
  final String address, name;
  JsonMap toJson() => {'address': address, 'name': name};
}

class HostRepository extends ChangeNotifier {
  HostRepository(
    this.store, {
    this.clientFactory,
    this.networkChanges,
    AppDiagnostics? diagnostics,
  }) : diagnostics = diagnostics ?? appDiagnostics;
  final SecretStore store;
  final AppDiagnostics diagnostics;
  final Stream<void>? networkChanges;
  final AgentKibClient Function(
    HostConnection,
    CredentialStore,
    PendingControlStore,
  )?
  clientFactory;
  AgentKibClient? client;
  SavedHost? current;
  Access? access;
  ConversationCatalog? _catalog;
  Set<String> _excludedSessionIds = {};
  ConversationCatalog? get catalog => _catalog;
  set catalog(ConversationCatalog? value) {
    // Publish the selection guard with the new catalog, before listeners can
    // reuse a previous row or resume a previously open conversation.
    _excludedSessionIds = {
      for (final session in value?.sessions ?? <SessionSummary>[])
        if (!isSessionVisible(session)) session.id,
    };
    _catalog = value;
  }

  bool isSessionExcluded(String id) => _excludedSessionIds.contains(id);
  List<PendingControl> pending = [];
  List<SavedHost> saved = [];
  bool busy = false;
  Object? error;
  int generation = 0;
  Timer? _pairTimer;
  Timer? _catalogDebounce;
  StreamSubscription<ConversationUpdate>? _catalogSubscription;
  bool _foreground = true;
  bool get isForeground => _foreground;
  int _foregroundEpoch = 0;
  int _routeRecovery = 0;
  int get routeRecovery => _routeRecovery;
  bool _disposed = false;
  Future<void> _indexWrites = Future<void>.value();
  Future<void>? _clientDrain;
  StreamSubscription<void>? _networkSubscription;
  StreamSubscription<ConnectionRouteState>? _routeSubscription;
  StreamSubscription<ConnectionRouteFailure>? _routeFailureSubscription;
  ConnectionRouteState get routeState =>
      client?.routeState ?? ConnectionRouteState.public;

  void _watchNetwork() {
    if (_disposed ||
        !_foreground ||
        client == null ||
        networkChanges == null ||
        _networkSubscription != null) {
      return;
    }
    final observed = client!;
    _networkSubscription = networkChanges!.listen(
      (_) {
        if (_foreground && identical(client, observed)) {
          unawaited(
            observed.networkChanged().catchError((Object error) {
              if (!_disposed && identical(client, observed)) {
                diagnostics.recordError(
                  error,
                  source: DiagnosticErrorSource.host,
                );
              }
            }),
          );
        }
      },
      onError: (Object error) {
        if (!_disposed && identical(client, observed)) {
          diagnostics.recordError(
            error,
            source: DiagnosticErrorSource.platform,
          );
        }
      },
    );
  }

  void _closeClient() {
    unawaited(_networkSubscription?.cancel());
    _networkSubscription = null;
    unawaited(_routeSubscription?.cancel());
    _routeSubscription = null;
    unawaited(_routeFailureSubscription?.cancel());
    _routeFailureSubscription = null;
    final previous = client;
    client = null;
    if (previous == null) return;
    previous.close();
    _clientDrain = Future.wait([
      ?_clientDrain,
      previous.closeAndWait(),
    ]).then((_) {});
  }

  Future<void>? _refreshFlight;
  int? _refreshGeneration;
  void _changed() {
    if (!_disposed) notifyListeners();
  }

  void synchronizeAccess() {
    if (_disposed) return;
    access = client?.accessState;
    if (access?.approved != true) {
      if (current != null) {
        diagnostics.recordConnection(
          hostKey: current!.address,
          state: DiagnosticConnectionState.accessEnded,
        );
      }
      catalog = null;
      pending = [];
    }
    _changed();
  }

  void setForeground(bool value) {
    if (_disposed) return;
    if (_foreground != value) ++_foregroundEpoch;
    _foreground = value;
    client?.setForeground(value);
    if (!value) {
      _refreshFlight = null;
      _refreshGeneration = null;
      unawaited(_networkSubscription?.cancel());
      _networkSubscription = null;
      _catalogSubscription?.cancel();
      _catalogSubscription = null;
      _catalogDebounce?.cancel();
      _pairTimer?.cancel();
      _pairTimer = null;
    } else {
      _watchNetwork();
      _watchPairing();
    }
  }

  Future<void> resume() {
    setForeground(true);
    return refresh();
  }

  void _watchPairing() {
    if (_disposed ||
        !_foreground ||
        access?.status != 'pending' ||
        _pairTimer?.isActive == true) {
      return;
    }
    final epoch = generation;
    _pairTimer = Timer.periodic(
      const Duration(seconds: 3),
      (_) => unawaited(_pollPair(epoch)),
    );
  }

  void _watchCatalog() {
    final connection = client, epoch = generation;
    if (!_foreground ||
        connection == null ||
        access?.approved != true ||
        connection.routeState == ConnectionRouteState.recovering ||
        !connection.supportsControl ||
        _catalogSubscription != null) {
      return;
    }
    _catalogSubscription = connection
        .watchSession('')
        .listen(
          (update) {
            if (epoch != generation) return;
            final state = switch (update.event.type) {
              'connected' => DiagnosticConnectionState.connected,
              'disconnected' => DiagnosticConnectionState.disconnected,
              'access-ended' => DiagnosticConnectionState.accessEnded,
              'access-changed' => DiagnosticConnectionState.accessChanged,
              _ => null,
            };
            if (state != null) {
              diagnostics.recordConnection(
                hostKey: connection.connection.baseUri.origin,
                state: state,
                reason: DiagnosticDisconnectReason.fromWire(
                  update.event.data['reason'],
                ),
              );
            }
            if ([
              'access-ended',
              'access-changed',
            ].contains(update.event.type)) {
              synchronizeAccess();
            }
            if ([
              'catalog-invalidated',
              'control-changed',
              'access-changed',
            ].contains(update.event.type)) {
              _catalogDebounce?.cancel();
              _catalogDebounce = Timer(
                const Duration(milliseconds: 250),
                () async {
                  try {
                    if (epoch == generation) await refresh();
                  } catch (_) {
                    /* surfaced in repository.error */
                  }
                },
              );
            }
          },
          onError: (Object e) {
            if (epoch == generation) {
              error = e;
              _changed();
            }
          },
          onDone: () {
            if (epoch == generation) {
              _catalogSubscription = null;
              synchronizeAccess();
            }
          },
        );
  }

  Future<void> initialize() async {
    final epoch = generation;
    try {
      final value = await store.read('host.index.v1');
      if (_disposed || epoch != generation) return;
      if (value != null) {
        saved = (jsonDecode(value) as List<Object?>).map((item) {
          final data = jsonObject(item);
          return SavedHost(
            address: data['address'] as String,
            name: data['name'] as String,
          );
        }).toList();
      }
    } catch (_) {
      if (!_disposed && epoch == generation) {
        error = const FormatException('Invalid saved computers');
      }
    }
    _changed();
  }

  static HostConnection connection(String value) {
    final uri = Uri.parse(value.trim());
    // The desktop QR contains a pairing route, never executable commands.
    if (uri.hasQuery ||
        uri.userInfo.isNotEmpty ||
        !['', '/'].contains(uri.path) ||
        (uri.hasFragment && !['/pair', ''].contains(uri.fragment))) {
      throw const FormatException('Invalid computer address');
    }
    final origin = Uri.parse(uri.origin);
    return origin.scheme == 'https'
        ? HostConnection.https(origin)
        : HostConnection.lan(origin);
  }

  Future<void> connect(String address, {String? name}) async {
    if (_disposed) return;
    final connection = HostRepository.connection(address);
    diagnostics.recordConnection(
      hostKey: connection.baseUri.origin,
      state: DiagnosticConnectionState.connecting,
    );
    final epoch = ++generation;
    _pairTimer?.cancel();
    _catalogDebounce?.cancel();
    _catalogSubscription?.cancel();
    _catalogSubscription = null;
    _closeClient();
    access = null;
    catalog = null;
    pending = [];
    busy = true;
    error = null;
    _changed();
    if (_clientDrain != null) await _clientDrain;
    if (_disposed || epoch != generation) return;
    final credentials = SecureHostCredentials(store),
        requestStore = SecurePendingControls(store);
    final next =
        clientFactory?.call(connection, credentials, requestStore) ??
        AgentKibClient(
          connection: connection,
          credentialStore: credentials,
          pendingStore: requestStore,
        );
    client = next;
    next.setForeground(_foreground);
    ConnectionRouteState? lastRoute;
    _routeSubscription = next.routeChanges.listen((route) {
      if (_disposed || epoch != generation || !identical(client, next)) return;
      final recovered =
          lastRoute == ConnectionRouteState.recovering &&
          route != ConnectionRouteState.recovering;
      if (recovered) ++_routeRecovery;
      if (lastRoute != route) {
        diagnostics.recordRoute(
          hostKey: connection.baseUri.origin,
          route: route,
        );
        lastRoute = route;
      }
      synchronizeAccess();
      if (recovered && _foreground && access?.approved == true) {
        unawaited(
          refresh().catchError((Object _) {
            /* A later verified route retries safe reads; errors stay visible. */
          }),
        );
      }
    });
    _routeFailureSubscription = next.routeFailures.listen((failure) {
      if (_disposed || epoch != generation || !identical(client, next)) return;
      diagnostics.recordRouteFailure(
        hostKey: connection.baseUri.origin,
        failure: failure,
      );
    });
    _watchNetwork();
    current = SavedHost(
      address: connection.baseUri.origin,
      name: name ?? connection.baseUri.host,
    );
    access = null;
    catalog = null;
    pending = [];
    error = null;
    busy = true;
    _changed();
    try {
      final result = await next.connect();
      if (epoch != generation) return;
      access = result;
      diagnostics.recordConnection(
        hostKey: connection.baseUri.origin,
        state: result.approved
            ? DiagnosticConnectionState.ready
            : DiagnosticConnectionState.unavailable,
        protocolVersion: result.protocolVersion,
        capabilities: DiagnosticCapabilities.fromAccess(result),
      );
      _watchPairing();
      if (result.approved) {
        await _remember();
        if (epoch != generation) return;
        final data = await next.catalog();
        if (epoch == generation) {
          catalog = data;
          final requests = await next.pendingControls();
          if (epoch == generation) pending = requests;
        }
        if (epoch == generation) _watchCatalog();
      }
    } catch (e) {
      if (epoch == generation) {
        error = e;
        synchronizeAccess();
      }
      rethrow;
    } finally {
      if (epoch == generation) {
        busy = false;
        _changed();
      }
    }
  }

  Future<void> pair(String code, String deviceName) async {
    final connection = client;
    if (connection == null || busy) return;
    final epoch = generation;
    busy = true;
    error = null;
    _changed();
    try {
      final result = await connection.pair(code: code, deviceName: deviceName);
      if (epoch != generation) return;
      access = result;
      if (result.approved) {
        await _remember();
        if (epoch == generation) await refresh();
      } else if (result.status == 'pending') {
        _pairTimer?.cancel();
        _watchPairing();
      }
    } catch (e) {
      if (epoch == generation) {
        error = e;
        synchronizeAccess();
      }
      rethrow;
    } finally {
      if (epoch == generation) {
        busy = false;
        _changed();
      }
    }
  }

  bool _polling = false;
  Future<void> _pollPair(int epoch) async {
    if (_disposed || !_foreground || _polling || epoch != generation) return;
    _polling = true;
    try {
      await refresh();
      if (epoch == generation && access?.status != 'pending') {
        _pairTimer?.cancel();
      }
    } catch (_) {
      /* Reading is safe to repeat; the user can cancel pairing. */
    } finally {
      _polling = false;
    }
  }

  Future<void> refresh() {
    final connection = client;
    if (_disposed || !_foreground || connection == null) {
      return Future<void>.value();
    }
    final epoch = generation;
    if (_refreshGeneration == epoch && _refreshFlight != null) {
      return _refreshFlight!;
    }
    final operation = _refresh(connection, epoch, _foregroundEpoch);
    _refreshGeneration = epoch;
    _refreshFlight = operation;
    return operation.whenComplete(() {
      if (identical(_refreshFlight, operation)) {
        _refreshFlight = null;
        _refreshGeneration = null;
      }
    });
  }

  Future<void> _refresh(
    AgentKibClient connection,
    int epoch,
    int foregroundEpoch,
  ) async {
    bool current() =>
        !_disposed &&
        _foreground &&
        epoch == generation &&
        foregroundEpoch == _foregroundEpoch;
    try {
      final identity = await connection.accessWhenAvailable();
      if (!current()) return;
      access = identity;
      if (!identity.approved) {
        catalog = null;
        pending = [];
        _watchPairing();
      } else {
        await _remember();
        if (!current()) return;
        final next = await connection.catalog();
        if (current()) {
          catalog = next;
          final requests = await connection.pendingControls();
          if (current()) pending = requests;
        }
        if (current()) _watchCatalog();
      }
      if (current()) error = null;
    } catch (e) {
      if (current()) {
        error = e;
        synchronizeAccess();
      }
      rethrow;
    } finally {
      if (current()) _changed();
    }
  }

  Future<void> reconcile() async {
    final connection = client, epoch = generation;
    if (connection == null) return;
    final result = await connection.reconcilePending();
    if (epoch == generation) {
      pending = result;
      _changed();
      await refresh();
    }
  }

  Future<void> refreshPending() async {
    final connection = client, epoch = generation;
    if (_disposed || connection == null) return;
    final requests = await connection.pendingControls();
    if (!_disposed && epoch == generation) {
      pending = requests;
      _changed();
    }
  }

  Future<void> _remember() async {
    final host = current;
    if (host == null) return;
    saved = [host, ...saved.where((value) => value.address != host.address)];
    await _saveIndex();
  }

  Future<void> _saveIndex() {
    final value = jsonEncode(saved.map((v) => v.toJson()).toList());
    final operation = _indexWrites.then(
      (_) => store.write('host.index.v1', value),
    );
    _indexWrites = operation.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return operation;
  }

  Future<void> cancelPairing() async {
    final connection = client;
    if (_disposed ||
        connection == null ||
        access?.status != 'pending' ||
        busy) {
      return;
    }
    final epoch = ++generation;
    _pairTimer?.cancel();
    _pairTimer = null;
    busy = true;
    catalog = null;
    pending = [];
    _changed();
    try {
      await connection.cancelPairing();
    } finally {
      if (epoch == generation) disconnect();
    }
  }

  Future<void> endAccess() async {
    final host = current, connection = client, epoch = generation;
    if (host == null || connection == null) return;
    await connection.logout();
    if (_disposed) return;
    if (epoch != generation && current?.address == host.address) return;
    saved = saved.where((v) => v.address != host.address).toList();
    await _saveIndex();
    if (epoch == generation) disconnect();
  }

  void disconnect() {
    ++generation;
    _pairTimer?.cancel();
    _catalogDebounce?.cancel();
    _catalogSubscription?.cancel();
    _catalogSubscription = null;
    _closeClient();
    current = null;
    access = null;
    catalog = null;
    pending = [];
    busy = false;
    error = null;
    _changed();
  }

  @override
  void dispose() {
    _disposed = true;
    ++generation;
    _pairTimer?.cancel();
    _catalogDebounce?.cancel();
    _catalogSubscription?.cancel();
    _closeClient();
    super.dispose();
  }
}

final hostProvider = ChangeNotifierProvider((ref) {
  final config = ref.watch(configProvider);
  final repository = HostRepository(
    ref.watch(secretStoreProvider),
    diagnostics: ref.read(diagnosticsProvider),
    networkChanges:
        !kIsWeb &&
            {
              TargetPlatform.iOS,
              TargetPlatform.android,
            }.contains(defaultTargetPlatform)
        ? PlatformNetworkMonitor.changes
        : null,
    clientFactory: (connection, credentials, requests) => AgentKibClient(
      connection: connection,
      credentialStore: credentials,
      pendingStore: requests,
      httpClient: createDevelopmentHttpClient(development: config.development),
      enableDirectConnections: !connection.isLan,
      directSecurityContext: developmentSecurityContext(
        development: config.development,
      ),
    ),
  );
  unawaited(repository.initialize());
  return repository;
});
