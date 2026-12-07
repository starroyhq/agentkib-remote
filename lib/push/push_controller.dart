import 'dart:async';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/foundation.dart';

import '../account/account_repository.dart' show AccountException;
import '../core/preferences.dart';
import 'push_diagnostic.dart';
import 'push_platform.dart';

/// The tokens this phone registers under its account login.
@immutable
class PushRegistration {
  const PushRegistration({
    required this.environment,
    required this.bundleId,
    required this.reportKey,
    this.alertToken,
    this.activityStartToken,
  });
  final String environment, bundleId, reportKey;
  final String? alertToken, activityStartToken;
}

/// The connected computer, as far as notifications are concerned.
class PushComputer {
  PushComputer({
    required this.address,
    required this.access,
    required this.subscribe,
    required this.unsubscribe,
  });
  final String address;
  final Access access;
  final Future<void> Function({
    required String publicKey,
    required String ref,
    required bool alerts,
    required bool liveActivity,
    bool? approvalActions,
    bool activityDetailsV2,
  })
  subscribe;
  final Future<void> Function() unsubscribe;

  /// The computer's relay device ID: the phone's name for it in every alert.
  String? get device => access.accountLogin?.deviceId;
}

/// Keeps what this phone asks for in step with iOS, the account and the
/// connected computer: it registers the phone's tokens under the account
/// login, and subscribes on each computer that offers notifications as the
/// phone connects to it. Notifications reach a computer's sessions only after
/// the phone has connected to that computer once.
class PushController extends ChangeNotifier {
  PushController({
    required this.platform,
    required this.preferences,
    required this.accountId,
    required this.register,
    required this.unregister,
    required this.computer,
    required this.apiOrigin,
    this.approve,
    this.relayStartTokenPresent,
    this.activityDiagnostics,
    this.accountSessionGeneration,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  final PushPlatform platform;
  final Preferences preferences;
  final String? Function() accountId;
  final Future<String> Function(PushRegistration registration) register;
  final Future<void> Function() unregister;
  final PushComputer? Function() computer;
  final Uri apiOrigin;
  final Future<ControlResult> Function(PushApprovalAction action)? approve;
  final DateTime Function() _now;
  final Future<bool> Function()? relayStartTokenPresent;
  final Future<Map<LiveActivityDiagnostic, PushDiagnosticRecord>> Function()?
  activityDiagnostics;
  final int Function()? accountSessionGeneration;
  int? _accountSession;
  PushDiagnosticRecord? _registrationDiagnostic;
  final _subscriptionDiagnostics = <(String, String?), PushDiagnosticRecord>{};

  /// A refusal is not repeated for this long, as syncs follow every
  /// connection change.
  static const retryAfter = Duration(minutes: 5);

  /// A relay without notifications answers 404: it is asked again a day
  /// later, or at the next launch.
  static const unsupportedRetryAfter = Duration(days: 1);

  /// The relay drops a token APNs refuses without telling the phone, so the
  /// same tokens are registered again once the relay's last confirmation is
  /// this old.
  static const reconfirmAfter = Duration(hours: 6);

  /// What iOS last reported; null where notifications are unavailable.
  PushDeviceState? device;
  Object? error;

  /// Called with each notification the person tapped.
  void Function(PushOpen open)? onOpen;

  StreamSubscription<PushEvent>? _events;
  Future<void>? _running;
  bool _readingApprovals = false, _approvalPending = false;
  bool _again = false, _disposed = false, _asked = false;
  String? _account, _registered, _desired;
  DateTime? _confirmedAt;
  final _subscribed = <String, String>{};
  final _failed = <String, ({DateTime at, Object error, String? desired})>{};

  /// Runs [work] unless it failed within [retryAfter]; meanwhile its failure
  /// stands.
  Future<void> _attempt(
    String key,
    Future<void> Function() work, {
    String? desired,
  }) async {
    final failed = _failed[key];
    if (failed != null) {
      final unsupported =
          failed.error is AccountException &&
          (failed.error as AccountException).status == 404;
      if ((unsupported || failed.desired == desired) &&
          _now().difference(failed.at) <
              (unsupported ? unsupportedRetryAfter : retryAfter)) {
        throw failed.error;
      }
    }
    try {
      await work();
      _failed.remove(key);
    } catch (failure) {
      _failed[key] = (at: _now(), error: failure, desired: desired);
      rethrow;
    }
  }

  /// The relay confirmed the registration of the tokens iOS last reported,
  /// and no later attempt failed.
  bool get registrationConfirmed =>
      _registered != null &&
      _registered != 'none' &&
      _registered == _desired &&
      !_failed.containsKey('register');

  /// Explicit diagnostics collection may check the relay once. Routine push
  /// syncs and page builds use no extra traffic for this measurement.
  Future<PushDiagnosticsSnapshot?> collectDiagnostics() async {
    if (_disposed || device == null) return null;
    final owner = accountId(), session = accountSessionGeneration?.call();
    final readRelay = relayStartTokenPresent;
    final readActivity = activityDiagnostics;
    Future<PushDiagnosticRecord?> relay() async {
      if (owner == null || readRelay == null) return null;
      try {
        final present = await readRelay();
        return PushDiagnosticRecord(
          present
              ? PushDiagnosticOutcome.present
              : PushDiagnosticOutcome.absent,
          _now(),
        );
      } catch (error) {
        final status = _httpStatus(error);
        return PushDiagnosticRecord(
          status == 404 || status == 503
              ? PushDiagnosticOutcome.unavailable
              : PushDiagnosticOutcome.failed,
          _now(),
          httpStatus: status,
        );
      }
    }

    Future<Map<LiveActivityDiagnostic, PushDiagnosticRecord>> activity() async {
      if (owner == null || readActivity == null) return const {};
      try {
        return await readActivity();
      } catch (_) {
        return const {};
      }
    }

    final (relayStartToken, native) = await (relay(), activity()).wait;
    if (_disposed ||
        owner != accountId() ||
        session != accountSessionGeneration?.call()) {
      return null;
    }
    final host = computer();
    final current =
        owner != null && owner == _account && session == _accountSession;
    return PushDiagnosticsSnapshot(
      registrationConfirmed: current && registrationConfirmed,
      startTokenOnPhone: device?.activityStartToken != null,
      liveActivitiesAllowed: device?.liveActivitiesEnabled == true,
      relayStartToken: relayStartToken,
      registration: current ? _registrationDiagnostic : null,
      computerSubscription: current && host != null
          ? _subscriptionDiagnostics[(host.address, host.access.device?.id)]
          : null,
      activity: current ? native : const {},
    );
  }

  static int? _httpStatus(Object error) => switch (error) {
    AccountException(:final status) => status,
    ApiException(:final statusCode) => statusCode,
    _ => null,
  };

  Future<void> start() async {
    _events = platform.events.listen((event) {
      switch (event) {
        case PushTokensChanged():
          unawaited(sync());
        case PushOpened(:final open):
          onOpen?.call(open);
        case PushApprovalPending():
          unawaited(_readApprovals());
      }
    });
    final open = await platform.takeOpen();
    if (open != null && !_disposed) onOpen?.call(open);
    unawaited(_readApprovals());
    await sync();
  }

  Future<void> _readApprovals() async {
    final submit = approve;
    if (submit == null || _disposed) return;
    _approvalPending = true;
    if (_readingApprovals) return;
    _readingApprovals = true;
    try {
      do {
        _approvalPending = false;
        while (!_disposed) {
          final action = await platform.takeApproval();
          if (action == null) break;
          var accepted = false;
          try {
            if (!_disposed) accepted = (await submit(action)).accepted;
          } catch (_) {
            // The app can show the current request or reconcile its receipt.
            // The notification never retries an approval submission.
          } finally {
            await platform.finishApproval(action.deliveryId, open: !accepted);
          }
        }
      } while (_approvalPending && !_disposed);
    } finally {
      _readingApprovals = false;
    }
  }

  /// The person turned alerts on: iOS asks now if it has not asked before.
  Future<void> enableAlerts() async {
    final state = await platform.state();
    if (state?.permission == 'undetermined') {
      _asked = true;
      await platform.requestPermission();
    }
    await sync();
  }

  /// Brings registration and the connected computer's subscription up to
  /// date. Calls that arrive while one runs are folded into one more run.
  Future<void> sync() {
    if (_disposed) return Future.value();
    if (_running != null) {
      _again = true;
      return _running!;
    }
    final run = () async {
      do {
        _again = false;
        await _sync();
      } while (_again && !_disposed);
    }();
    _running = run.whenComplete(() => _running = null);
    return _running!;
  }

  Future<void> _sync() async {
    try {
      var state = await platform.state();
      if (_disposed || state == null) return;
      final account = accountId(), session = accountSessionGeneration?.call();
      if (account != _account || session != _accountSession) {
        _accountSession = session;
        _registrationDiagnostic = null;
        _subscriptionDiagnostics.clear();
      }
      if (account != _account) {
        // Another account must not inherit this one's reports or activities.
        if (_account != null) await platform.signedOut();
        _account = account;
        _registered = _desired = null;
        _confirmedAt = null;
        _subscribed.clear();
        _failed.clear();
      }
      if (account == null) {
        _update(state, null);
        return;
      }
      final current = computer();
      final offered = current?.access.push != null && current?.device != null;
      // Asked once, where it makes sense: a computer that can notify this
      // phone is connected and the person wants alerts.
      if (offered &&
          preferences.pushAlerts &&
          state.permission == 'undetermined' &&
          !_asked) {
        _asked = true;
        await platform.requestPermission();
        if (_disposed) return;
        state = await platform.state() ?? state;
      }
      final alerts = preferences.pushAlerts && state.granted;
      final live =
          preferences.pushLiveActivity &&
          state.liveActivitiesSupported &&
          state.liveActivitiesEnabled;
      Object? failure;
      try {
        await _register(account, state, alerts, live);
      } catch (error) {
        failure = error;
      }
      if (offered && state.publicKey != null) {
        try {
          await _attempt(
            'computer:${current!.address}|${current.access.device?.id}',
            () => _subscribe(current, state!, alerts, live),
          );
        } catch (error) {
          failure ??= error;
        }
      }
      _update(state, failure);
    } catch (failure) {
      _update(device, failure);
    }
  }

  Future<void> _register(
    String account,
    PushDeviceState state,
    bool alerts,
    bool live,
  ) async {
    if (!alerts && !live) {
      // Also once per launch: tokens an earlier launch registered go.
      if (_registered != 'none') {
        await _attempt('register', () async {
          try {
            try {
              await unregister();
            } on AccountException catch (failure) {
              // An older relay without notifications has nothing to remove.
              if (failure.status != 404) rethrow;
            }
            _registrationDiagnostic = PushDiagnosticRecord(
              PushDiagnosticOutcome.disabled,
              _now(),
              liveActivity: false,
            );
          } catch (error) {
            _registrationDiagnostic = PushDiagnosticRecord(
              PushDiagnosticOutcome.failed,
              _now(),
              httpStatus: _httpStatus(error),
              liveActivity: false,
            );
            rethrow;
          }
        }, desired: 'none');
      }
      _registered = _desired = 'none';
      _confirmedAt = null;
      return;
    }
    final alertToken = alerts ? state.alertToken : null;
    final startToken = live ? state.activityStartToken : null;
    final reportKey = state.reportKey;
    // iOS hands tokens over shortly after launch; the registration stands
    // until they come, as removing it would make computers back off. A
    // registration replaces the relay's whole entry, so the alert token also
    // waits for a start token that is still pending.
    if ((alertToken == null && startToken == null) ||
        reportKey == null ||
        (live && startToken == null && state.activityStartTokenPending)) {
      return;
    }
    final fingerprint = [
      account,
      state.environment,
      state.bundleId,
      alertToken,
      startToken,
      reportKey,
    ].join('|');
    _desired = fingerprint;
    // Resuming and reconnecting sync again, which renews a stale confirmation.
    final confirmedAt = _confirmedAt;
    if (fingerprint == _registered &&
        confirmedAt != null &&
        _now().difference(confirmedAt) < reconfirmAfter) {
      return;
    }
    // An older POST's transient failure must not defer a newly issued token.
    await _attempt('register', () async {
      try {
        final registration = await register(
          PushRegistration(
            environment: state.environment,
            bundleId: state.bundleId,
            reportKey: reportKey,
            alertToken: alertToken,
            activityStartToken: startToken,
          ),
        );
        if (_disposed || accountId() != account) return;
        await platform.configureReporter(
          apiOrigin: apiOrigin,
          registration: registration,
        );
        _registered = fingerprint;
        _confirmedAt = _now();
        _registrationDiagnostic = PushDiagnosticRecord(
          PushDiagnosticOutcome.accepted,
          _now(),
          liveActivity: startToken != null,
        );
      } catch (error) {
        _registrationDiagnostic = PushDiagnosticRecord(
          PushDiagnosticOutcome.failed,
          _now(),
          httpStatus: _httpStatus(error),
          liveActivity: startToken != null,
        );
        rethrow;
      }
    }, desired: fingerprint);
  }

  /// Once per computer and launch: the computer ignores a repeat of the same
  /// choices, and this also restores a subscription it lost.
  Future<void> _subscribe(
    PushComputer computer,
    PushDeviceState state,
    bool alerts,
    bool live,
  ) async {
    final wanted = alerts || live;
    final publicKey = state.publicKey!;
    final actions =
        alerts &&
        state.approvalActions &&
        approve != null &&
        computer.access.device?.approve == true &&
        computer.access.push?.approvalActionsVersion == 1;
    final details =
        live &&
        state.activityDetailsV2 &&
        computer.access.push?.supportsActivityEnvelopeV2 == true;
    final pairing = computer.access.device?.id;
    final fingerprint = wanted
        ? '$pairing|$publicKey|$alerts|$live|$actions|$details'
        : '$pairing|off';
    if (_subscribed[computer.address] == fingerprint) return;
    final subscription = (computer.address, pairing);
    if (wanted || computer.access.push!.subscribed) {
      try {
        if (wanted) {
          await computer.subscribe(
            publicKey: publicKey,
            ref: computer.device!,
            alerts: alerts,
            liveActivity: live,
            approvalActions: actions ? true : null,
            activityDetailsV2: details,
          );
        } else {
          await computer.unsubscribe();
        }
        _subscriptionDiagnostics[subscription] = PushDiagnosticRecord(
          wanted
              ? PushDiagnosticOutcome.accepted
              : PushDiagnosticOutcome.disabled,
          _now(),
          liveActivity: live,
        );
      } catch (error) {
        _subscriptionDiagnostics[subscription] = PushDiagnosticRecord(
          PushDiagnosticOutcome.failed,
          _now(),
          httpStatus: _httpStatus(error),
          liveActivity: live,
        );
        rethrow;
      }
    }
    _subscribed[computer.address] = fingerprint;
  }

  void _update(PushDeviceState? state, Object? failure) {
    if (_disposed) return;
    device = state;
    error = failure;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(_events?.cancel());
    super.dispose();
  }
}
