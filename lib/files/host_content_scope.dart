import 'dart:async';
import 'dart:convert';
import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/foundation.dart';
import '../hosts/host_repository.dart';

/// A private view is permanently bound to the authorization that opened it.
abstract class HostContentScope extends ChangeNotifier {
  HostContentScope(this.host, {required this.history})
    : client = host.client,
      hostGeneration = host.generation {
    _identity = _key(host.access);
    host.addListener(_hostChanged);
    setVerificationActive(true);
  }
  final HostRepository host;
  final AgentKibClient? client;
  final int hostGeneration;
  final bool history;
  late final String _identity;
  Timer? _timer;
  bool ended = false, disposed = false;
  bool _fileReadDenied = false;
  Future<bool>? _accessFlight;
  Object? error;

  /// Presentation owners suspend periodic reads while their private view is
  /// backgrounded. Explicit foreground verification still uses verifyAccess.
  void setVerificationActive(bool active) {
    _timer?.cancel();
    _timer = active && !disposed && !ended
        ? Timer.periodic(
            const Duration(seconds: 5),
            (_) => unawaited(verifyAccess()),
          )
        : null;
  }

  String _key(Access? access) =>
      access?.approved == true &&
          (history ? access!.historySearch : access!.device?.files == true)
      ? jsonEncode([
          access.bootId,
          access.device?.id,
          history ? access.historySearchScope : true,
        ])
      : '';
  bool get current =>
      !disposed &&
      !ended &&
      client != null &&
      identical(host.client, client) &&
      host.generation == hostGeneration &&
      _identity.isNotEmpty &&
      _key(host.access) == _identity &&
      (client!.accessState == null || _key(client!.accessState) == _identity);
  bool get fileReadDenied =>
      !history &&
      client != null &&
      identical(host.client, client) &&
      host.generation == hostGeneration &&
      host.access?.approved == true &&
      (_fileReadDenied || host.access?.device?.files != true);
  void changed() {
    if (!disposed) notifyListeners();
  }

  void _hostChanged() {
    if (!current) invalidate();
  }

  void invalidate() {
    if (disposed || ended) return;
    ended = true;
    _timer?.cancel();
    clearPrivate();
    changed();
  }

  void clearPrivate();
  Future<bool> verifyAccess() => _accessFlight ??= _verifyAccess().whenComplete(
    () => _accessFlight = null,
  );
  Future<bool> _verifyAccess() async {
    if (!current) {
      invalidate();
      return false;
    }
    try {
      await client!.access();
      if (!disposed &&
          identical(host.client, client) &&
          host.generation == hostGeneration) {
        host.synchronizeAccess();
      }
      if (!current) {
        invalidate();
        return false;
      }
      return true;
    } catch (e) {
      if (disposed) return false;
      fail(e);
      return false;
    }
  }

  void fail(Object value) {
    if (!history && value is ApiException && value.statusCode == 403) {
      _fileReadDenied = true;
    }
    if (!current ||
        value is ApiException && [401, 403].contains(value.statusCode)) {
      invalidate();
    } else {
      error = value;
      changed();
    }
  }

  @override
  void dispose() {
    disposed = true;
    _timer?.cancel();
    host.removeListener(_hostChanged);
    clearPrivate();
    super.dispose();
  }
}
