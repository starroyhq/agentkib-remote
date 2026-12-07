import 'dart:async';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'push_diagnostic.dart';

/// What iOS reports about notifications on this phone.
@immutable
class PushDeviceState {
  const PushDeviceState({
    required this.permission,
    required this.environment,
    required this.bundleId,
    this.publicKey,
    this.reportKey,
    this.alertToken,
    this.activityStartToken,
    this.activityStartTokenPending = false,
    this.approvalActions = false,
    this.activityDetailsV2 = false,
    this.liveActivitiesSupported = false,
    this.liveActivitiesEnabled = false,
  });

  static PushDeviceState? fromMap(Object? value) {
    if (value is! Map) return null;
    String? text(String key) => switch (value[key]) {
      final String text when text.isNotEmpty => text,
      _ => null,
    };
    final permission = text('permission'), environment = text('environment');
    final bundleId = text('bundleId');
    if (permission == null || environment == null || bundleId == null) {
      return null;
    }
    return PushDeviceState(
      permission: permission,
      environment: environment,
      bundleId: bundleId,
      publicKey: text('publicKey'),
      reportKey: text('reportKey'),
      alertToken: text('alertToken'),
      activityStartToken: text('activityStartToken'),
      activityStartTokenPending: value['activityStartTokenPending'] == true,
      approvalActions: value['approvalActions'] == true,
      activityDetailsV2: value['activityDetailsV2'] == true,
      liveActivitiesSupported: value['liveActivitiesSupported'] == true,
      liveActivitiesEnabled: value['liveActivitiesEnabled'] == true,
    );
  }

  /// `granted`, `denied` or `undetermined`.
  final String permission;

  /// The APNs gateway of this build: `development` or `production`.
  final String environment;
  final String bundleId;

  /// The X25519 key computers encrypt alerts to.
  final String? publicKey;
  final String? reportKey;
  final String? alertToken;
  final String? activityStartToken;

  /// iOS has not settled the start token yet: the update stream has not
  /// delivered and its bounded wait has not ended.
  final bool activityStartTokenPending;
  final bool approvalActions;

  /// An installed Live Activity extension with a usable shared decryption key.
  final bool activityDetailsV2;

  /// Computers start Live Activities by push, which needs iOS 17.2.
  final bool liveActivitiesSupported;

  /// Live Activities are on for this app in iOS Settings.
  final bool liveActivitiesEnabled;

  bool get granted => permission == 'granted';
}

/// A notification can target a paired computer and a session. The task center
/// widget opens the inbox of the current selection.
@immutable
class PushOpen {
  const PushOpen({
    required String this.device,
    this.sessionId,
    this.liveActivity = false,
    this.focusInteraction = false,
    this.refreshInbox = false,
  });
  const PushOpen.inbox()
    : device = null,
      sessionId = null,
      liveActivity = false,
      focusInteraction = false,
      refreshInbox = false;
  final String? device;
  final String? sessionId;
  final bool liveActivity, focusInteraction, refreshInbox;
}

sealed class PushEvent {
  const PushEvent();
}

/// iOS handed over a new token, or permission changed.
class PushTokensChanged extends PushEvent {
  const PushTokensChanged();
}

class PushOpened extends PushEvent {
  const PushOpened(this.open);
  final PushOpen open;
}

class PushApprovalPending extends PushEvent {
  const PushApprovalPending();
}

abstract class PushPlatform {
  /// Null where notifications are not available (Android, tests).
  Future<PushDeviceState?> state();
  Future<bool> requestPermission();

  /// Where the native code reports Live Activity tokens, and as which
  /// registration.
  Future<void> configureReporter({
    required Uri apiOrigin,
    required String registration,
  });

  /// The account signed out or changed: no more reports, and its computers'
  /// Live Activities end.
  Future<void> signedOut();

  /// The session on screen, whose alerts are not shown as banners.
  Future<void> setVisible({String? device, String? sessionId});

  /// The notification that launched the app, once.
  Future<PushOpen?> takeOpen();
  Future<PushApprovalAction?> takeApproval();
  Future<void> finishApproval(String deliveryId, {required bool open});
  Stream<PushEvent> get events;
}

class MethodChannelPushPlatform implements PushPlatform {
  static const _methods = MethodChannel('ai.agentkib.remote/push');
  static const _events = EventChannel('ai.agentkib.remote/push/events');

  bool get _available => !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;

  Future<void> setLiveActivityComputerCount(int count) async {
    if (!_available) return;
    try {
      await _methods.invokeMethod<void>('setLiveActivityComputerCount', {
        'count': count,
      });
    } on MissingPluginException {
      // Older app shells still render the count-only activity.
    }
  }

  @override
  Future<PushDeviceState?> state() async => _available
      ? PushDeviceState.fromMap(await _methods.invokeMethod<Object?>('state'))
      : null;

  Future<Map<LiveActivityDiagnostic, PushDiagnosticRecord>>
  readActivityDiagnostics() async => !_available
      ? const {}
      : LiveActivityDiagnostic.fromPlatform(
          await _methods.invokeMethod<Object?>('activityDiagnostics'),
        );

  @override
  Future<bool> requestPermission() async =>
      _available &&
      await _methods.invokeMethod<bool>('requestPermission') == true;

  @override
  Future<void> configureReporter({
    required Uri apiOrigin,
    required String registration,
  }) async {
    if (!_available) return;
    await _methods.invokeMethod<void>('configureReporter', {
      'apiOrigin': apiOrigin.origin,
      'registration': registration,
    });
  }

  @override
  Future<void> signedOut() async {
    if (_available) await _methods.invokeMethod<void>('signedOut');
  }

  @override
  Future<void> setVisible({String? device, String? sessionId}) async {
    if (!_available) return;
    await _methods.invokeMethod<void>('setVisible', {
      'device': ?device,
      'sessionId': ?sessionId,
    });
  }

  @override
  Future<PushOpen?> takeOpen() async => _available
      ? _open(await _methods.invokeMethod<Object?>('takeOpen'))
      : null;

  @override
  Future<PushApprovalAction?> takeApproval() async => _available
      ? PushApprovalAction.tryParse(
          await _methods.invokeMethod<Object?>('takeApproval'),
        )
      : null;

  @override
  Future<void> finishApproval(String deliveryId, {required bool open}) async {
    if (!_available) return;
    await _methods.invokeMethod<void>('finishApproval', {
      'deliveryId': deliveryId,
      'open': open,
    });
  }

  @override
  Stream<PushEvent> get events => _available
      ? _events.receiveBroadcastStream().map(_event).whereType<PushEvent>()
      : const Stream.empty();

  static PushEvent? _event(Object? value) {
    if (value is! Map) return null;
    if (value['type'] == 'tokens') return const PushTokensChanged();
    if (value['type'] == 'approvalPending') return const PushApprovalPending();
    final open = _open(value);
    return open == null ? null : PushOpened(open);
  }

  static PushOpen? _open(Object? value) {
    if (value is! Map) return null;
    if (value['inbox'] == true) return const PushOpen.inbox();
    final device = value['device'], session = value['sessionId'];
    if (device is! String || !RegExp(r'^[a-f0-9]{32}$').hasMatch(device)) {
      return null;
    }
    return PushOpen(
      device: device,
      sessionId: session is String && session.isNotEmpty ? session : null,
      liveActivity: value['liveActivity'] == true,
      focusInteraction: value['focusInteraction'] == true,
      refreshInbox: value['refreshInbox'] == true,
    );
  }
}

extension<T> on Stream<T> {
  Stream<S> whereType<S>() => where((value) => value is S).cast<S>();
}
