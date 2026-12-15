part of 'diagnostics.dart';

enum _DiagnosticLoginOutcome { pending, ended, continued }

class _DiagnosticLoginRetirement {
  _DiagnosticLoginRetirement({this.recovering = false})
    : outcome = recovering
          ? _DiagnosticLoginOutcome.ended
          : _DiagnosticLoginOutcome.pending;

  final bool recovering;
  _DiagnosticLoginOutcome outcome;
  Future<bool> Function()? releaseMarker;
  bool isolated = false;
  bool physicallyCleared = false;
  bool storageFailed = false;
  bool markerReleased = false;
  bool releaseInFlight = false;
  bool releaseFailed = false;
  bool retryRelease = false;

  bool get complete =>
      physicallyCleared &&
      switch (outcome) {
        _DiagnosticLoginOutcome.pending => false,
        _DiagnosticLoginOutcome.ended => markerReleased,
        _DiagnosticLoginOutcome.continued => true,
      };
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

  // An exact on-disk marker is a login obligation even if diagnostics starts
  // before the account repository. Hold saves until the owner can release it.
  void _observeStoredRetiredLogin() {
    if (_disposed || _acceptedDiagnosticLogin) return;
    final retirement = _loginRetirement ??= _DiagnosticLoginRetirement(
      recovering: true,
    );
    _reconcileRetirement(retirement);
  }

  void _acceptRetiringLoginReplacement() {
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
    if (!retirement.physicallyCleared) _retryStorageClear();
    _reconcileRetirement(retirement);
    return true;
  }

  bool _ownsRetirement(_DiagnosticLoginRetirement retirement) =>
      !_disposed && identical(_loginRetirement, retirement);

  void _reconcileRetirement(_DiagnosticLoginRetirement retirement) {
    if (!_ownsRetirement(retirement)) return;
    if (retirement.complete) {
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
    if (retirement.storageFailed || retirement.releaseFailed) {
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
