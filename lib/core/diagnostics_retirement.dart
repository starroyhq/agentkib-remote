part of 'diagnostics.dart';

enum _DiagnosticLoginOutcome { pending, ended, continued }

class _DiagnosticLoginRetirement {
  _DiagnosticLoginRetirement({this.recovering = false});

  final bool recovering;
  _DiagnosticLoginOutcome outcome = _DiagnosticLoginOutcome.pending;
  Future<bool> Function()? releaseMarker;
  bool isolated = false;
  bool physicallyCleared = false;
  bool storageFailed = false;
  bool markerReleased = false;
  bool releaseInFlight = false;
  bool releaseFailed = false;
  bool retryRelease = false;
  bool localProofFailed = false;

  bool get complete =>
      physicallyCleared &&
      switch (outcome) {
        _DiagnosticLoginOutcome.pending => false,
        _DiagnosticLoginOutcome.ended => markerReleased,
        _DiagnosticLoginOutcome.continued => true,
      };
}

class _DiagnosticStartupLogin {
  DiagnosticStoredLogin? evidence, credentialEvidence;
  Future<DiagnosticStoredLogin> Function()? retry;
  VoidCallback? resumeRestore;
  bool reading = false;
  bool closed = false;
}

extension DiagnosticLoginRecovery on AppDiagnostics {
  /// Connects the local confirmation step to the account's credential lane.
  VoidCallback attachDiagnosticLoginReader(
    Future<DiagnosticStoredLogin> Function() read,
  ) {
    _startupLogin.retry = read;
    _startupLogin.credentialEvidence ??= DiagnosticStoredLogin.unreadable;
    return () {
      if (identical(_startupLogin.retry, read)) {
        _startupLogin.retry = null;
      }
    };
  }

  void observeAccountStoredLogin(DiagnosticStoredLogin evidence) {
    _observeStartupLogin(evidence, fromCredentialLane: true);
  }
}

extension _DiagnosticRetirementFlow on AppDiagnostics {
  // Both diagnostic keys use this gate, including when ordinary cleanup has
  // already finished and the account lane is still retiring its marker.
  bool get _loginAllowsDiagnosticSave => _loginRetirement == null;

  Future<bool> _retireLoginDiagnostics(
    DiagnosticRetirement event, {
    Future<bool> Function()? releaseLogin,
  }) {
    if (_disposed) return Future.value(false);
    switch (event) {
      case DiagnosticRetirement.dispatch:
        _clearDiagnostics();
      case DiagnosticRetirement.beginLoginRetirement:
        _beginDiagnosticRetirement();
      case DiagnosticRetirement.resumeLogin:
        final retirement = _loginRetirement;
        if (retirement?.outcome == _DiagnosticLoginOutcome.pending) {
          retirement!.outcome = _DiagnosticLoginOutcome.continued;
          _reconcileRetirement(retirement);
        }
      case DiagnosticRetirement.endedLogin:
        final retirement = _loginRetirement ?? _beginDiagnosticRetirement();
        retirement.outcome = _DiagnosticLoginOutcome.ended;
        if (!identical(retirement.releaseMarker, releaseLogin)) {
          retirement.releaseMarker = releaseLogin;
          retirement.markerReleased = false;
          retirement.releaseFailed = false;
        }
        resetRevocationCheckpoint();
        _reconcileRetirement(retirement);
      case DiagnosticRetirement.recoverEndedLogin:
        _observeStoredRetiredLogin();
        final retirement = _loginRetirement;
        if (retirement != null && retirement.recovering) {
          retirement.releaseMarker ??= releaseLogin;
          if (retirement.releaseMarker != null) {
            retirement.localProofFailed = false;
          }
          _isolateAccountHistory();
          _reconcileRetirement(retirement);
        }
    }
    if (_loginRetirement?.isolated == true) return Future.value(true);
    return _latestClearFence ?? Future.value(_loadStore == null);
  }

  _DiagnosticLoginRetirement _beginDiagnosticRetirement() {
    final retirement = _loginRetirement = _DiagnosticLoginRetirement();
    _clearDiagnostics();
    if (_loadStore == null) {
      retirement.isolated = true;
      retirement.physicallyCleared = true;
    }
    _reconcileRetirement(retirement);
    return retirement;
  }

  DiagnosticStoredLogin? _observeStartupLogin(
    DiagnosticStoredLogin? status, {
    bool fromCredentialLane = false,
  }) {
    final startup = _startupLogin;
    if (_disposed || _acceptedDiagnosticLogin) return null;
    if (status == null || startup.closed) return startup.evidence;
    // Only a serialized credential read can distinguish a startup credential
    // from bytes written by an unfinished authentication. A passive read
    // preserves established lane evidence, and ambiguous bytes wait for it.
    // The exact retirement marker remains independently definitive.
    final credentialEvidence = startup.credentialEvidence;
    if (fromCredentialLane) {
      if (status != DiagnosticStoredLogin.unreadable ||
          credentialEvidence == null) {
        startup.credentialEvidence = status;
      }
    } else if (credentialEvidence != null &&
        status != DiagnosticStoredLogin.retired &&
        status != DiagnosticStoredLogin.unreadable) {
      if (credentialEvidence != DiagnosticStoredLogin.unreadable) {
        return startup.evidence;
      }
      if (status == DiagnosticStoredLogin.unverified) {
        status = DiagnosticStoredLogin.unreadable;
      }
    }
    if (status == DiagnosticStoredLogin.retired) {
      _observeStoredRetiredLogin();
    } else if (status == DiagnosticStoredLogin.unreadable) {
      final previous = startup.evidence;
      if (previous == null || previous == DiagnosticStoredLogin.unreadable) {
        startup.evidence = status;
        final retirement = _loginRetirement ??= _DiagnosticLoginRetirement(
          recovering: true,
        );
        if (retirement.recovering) {
          retirement.localProofFailed = true;
          _reconcileRetirement(retirement);
        }
      } else if (previous == DiagnosticStoredLogin.retired) {
        final retirement = _loginRetirement;
        if (retirement != null &&
            retirement.recovering &&
            retirement.releaseMarker == null) {
          retirement.localProofFailed = true;
          _reconcileRetirement(retirement);
        }
      }
    } else if (startup.evidence != DiagnosticStoredLogin.retired) {
      startup.evidence = status;
      final retirement = _loginRetirement;
      if (retirement != null &&
          retirement.recovering &&
          retirement.outcome == _DiagnosticLoginOutcome.pending) {
        retirement.outcome = _DiagnosticLoginOutcome.continued;
        retirement.localProofFailed = false;
        // A definitive read can arrive before restoration starts clearing
        // anything. Normal startup rules now decide whether to isolate.
        if (_store == null && !_isolatePreviousBoot) {
          retirement.physicallyCleared = true;
        }
        _reconcileRetirement(retirement);
      }
    }
    if (startup.evidence != DiagnosticStoredLogin.unreadable) {
      _resumeDeferredStartupRestore();
    }
    return startup.evidence;
  }

  void _resumeDeferredStartupRestore() {
    final resume = _startupLogin.resumeRestore;
    _startupLogin.resumeRestore = null;
    resume?.call();
  }

  void _observeStoredRetiredLogin() {
    if (_disposed || _acceptedDiagnosticLogin || _startupLogin.closed) return;
    _startupLogin.evidence = DiagnosticStoredLogin.retired;
    final retirement = _loginRetirement ??= _DiagnosticLoginRetirement(
      recovering: true,
    );
    if (!retirement.recovering) return;
    retirement.outcome = _DiagnosticLoginOutcome.ended;
    _reconcileRetirement(retirement);
    _resumeDeferredStartupRestore();
  }

  void _acceptRetiringLoginReplacement() {
    _startupLogin.closed = true;
    _loginRetirement = null;
    // The accepted-login path immediately starts its own physical clear.
  }

  void _watchRetirementFence(Future<bool> fence) {
    final retirement = _loginRetirement;
    if (retirement == null) return;
    retirement.physicallyCleared = false;
    retirement.storageFailed = false;
    unawaited(
      fence.then((confirmed) {
        if (confirmed && _ownsRetirement(retirement)) {
          retirement.isolated = true;
          _reconcileRetirement(retirement);
        }
      }, onError: (Object _, StackTrace _) {}),
    );
  }

  // A second secure tombstone can succeed even when the preference removals
  // did not. It permits marker release while keeping writes gated.
  void _confirmRetirementIsolation() {
    final retirement = _loginRetirement;
    if (retirement == null) return;
    retirement.isolated = true;
    _reconcileRetirement(retirement);
  }

  bool _completeRetirementStorageClear(bool physicallyCleared) {
    final retirement = _loginRetirement;
    if (retirement == null) return false;
    retirement.physicallyCleared = physicallyCleared;
    retirement.storageFailed = !physicallyCleared;
    if (physicallyCleared) retirement.isolated = true;
    _reconcileRetirement(retirement);
    return true;
  }

  bool _retryRetirementClear() {
    final retirement = _loginRetirement;
    if (retirement == null || !clearFailed) return false;
    retirement.releaseFailed = false;
    retirement.retryRelease = retirement.releaseInFlight;
    _startRetirementWait();
    // Retrying a credential read does not authorize a new cut. Until the
    // journal proves an exit, hold old disk data out of the live buffers.
    final startupUnreadable =
        retirement.recovering &&
        retirement.outcome == _DiagnosticLoginOutcome.pending;
    if (!retirement.physicallyCleared && !startupUnreadable) {
      _retryStorageClear();
    }
    if (retirement.recovering &&
        !retirement.complete &&
        retirement.releaseMarker == null &&
        retirement.outcome != _DiagnosticLoginOutcome.continued) {
      _retryStartupLogin(retirement);
    }
    _reconcileRetirement(retirement);
    return true;
  }

  void _retryStartupLogin(_DiagnosticLoginRetirement retirement) {
    final startup = _startupLogin;
    if (startup.reading) return;
    startup.reading = true;
    retirement.localProofFailed = false;
    final credentialRead = startup.retry;
    final read = credentialRead ?? _storedDiagnosticLogin;
    unawaited(
      Future<DiagnosticStoredLogin?>.sync(read)
          .timeout(
            const Duration(seconds: 2),
            onTimeout: () => DiagnosticStoredLogin.unreadable,
          )
          .onError((_, _) => DiagnosticStoredLogin.unreadable)
          .then((status) {
            startup.reading = false;
            if (!_ownsRetirement(retirement)) return;
            _observeStartupLogin(
              status ?? DiagnosticStoredLogin.unreadable,
              fromCredentialLane: credentialRead != null,
            );
            // When the repository has not started yet, a passive read can
            // find a marker but cannot acquire it or remove the credential.
            if (retirement.outcome == _DiagnosticLoginOutcome.ended &&
                retirement.releaseMarker == null) {
              retirement.localProofFailed = true;
            }
            _reconcileRetirement(retirement);
          }),
    );
  }

  bool _ownsRetirement(_DiagnosticLoginRetirement retirement) =>
      !_disposed && identical(_loginRetirement, retirement);

  void _reconcileRetirement(_DiagnosticLoginRetirement retirement) {
    if (!_ownsRetirement(retirement)) return;
    if (retirement.complete) {
      if (retirement.recovering) {
        _startupLogin.closed = true;
        if (retirement.outcome == _DiagnosticLoginOutcome.ended) {
          _startupLogin.evidence = DiagnosticStoredLogin.signedOut;
        }
      }
      _loginRetirement = null;
      _stopClearWarning();
      _clearInProgress = false;
      _clearFailed = false;
      _notifyAfterBuild();
      _scheduleSave();
      return;
    }
    final release = retirement.releaseMarker;
    if (retirement.outcome == _DiagnosticLoginOutcome.ended &&
        retirement.isolated &&
        !retirement.markerReleased &&
        !retirement.releaseInFlight &&
        !retirement.releaseFailed &&
        release != null) {
      retirement.releaseInFlight = true;
      unawaited(
        Future<bool>.sync(release).onError((_, _) => false).then((released) {
          if (!_ownsRetirement(retirement)) return;
          retirement.releaseInFlight = false;
          if (identical(retirement.releaseMarker, release)) {
            retirement.markerReleased = released;
            retirement.releaseFailed = !released && !retirement.retryRelease;
          }
          retirement.retryRelease = false;
          _reconcileRetirement(retirement);
        }),
      );
    }
    if (retirement.storageFailed ||
        retirement.releaseFailed ||
        retirement.localProofFailed) {
      _stopClearWarning();
      _clearInProgress = false;
      _clearFailed = true;
    } else if (_clearWait == null) {
      _startRetirementWait();
    }
    _notifyAfterBuild();
  }

  void _startRetirementWait() {
    _stopClearWarning();
    _clearInProgress = true;
    _clearFailed = false;
    _clearWait = Stopwatch()..start();
    _watchClearProgress();
  }
}
