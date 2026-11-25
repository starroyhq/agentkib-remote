import 'dart:convert';

import 'models.dart';

/// A user-selected approval from a decrypted iOS notification.
///
/// The action token is an opaque, short-lived proof checked by the host. It
/// belongs only in the approval request, never in the pending-control store.
class PushApprovalAction {
  const PushApprovalAction._({
    required this.device,
    required this.ref,
    required this.deliveryId,
    required this.sessionId,
    required this.turnId,
    required this.approvalId,
    required this.runtimeBootId,
    required this.expectedRevision,
    required this.requestId,
    required this.bootId,
    required this.decisionId,
    required this.expiresAt,
    required String token,
  }) : _token = token;

  final String device, ref, deliveryId, sessionId, turnId;
  final Object approvalId;
  final String runtimeBootId, requestId, bootId, decisionId;
  final int expectedRevision;
  final DateTime expiresAt;
  final String _token;

  static PushApprovalAction? tryParse(Object? raw) {
    if (raw is! Map) return null;
    final device = raw['device'], ref = raw['ref'];
    final deliveryId = _identifier(raw['deliveryId'], 512);
    final sessionId = _identifier(raw['sessionId']);
    final turnId = _identifier(raw['turnId']);
    final runtimeBootId = _identifier(raw['interactionRuntimeBootId']);
    final bootId = _identifier(raw['bootId']);
    final decisionId = _identifier(raw['interactionDecisionId'], 512);
    final nativeId = raw['approvalId'];
    final approvalId =
        nativeId is int && nativeId >= -_safeInteger && nativeId <= _safeInteger
        ? nativeId
        : _identifier(nativeId);
    final revision = raw['expectedRevision'];
    final requestId = raw['requestId'], token = raw['pushActionToken'];
    final expiry = raw['expiresAt'];
    if (device is! String ||
        !_deviceId.hasMatch(device) ||
        ref is! String ||
        !_reference.hasMatch(ref) ||
        deliveryId == null ||
        sessionId == null ||
        turnId == null ||
        runtimeBootId == null ||
        bootId == null ||
        decisionId == null ||
        approvalId == null ||
        revision is! int ||
        revision < 0 ||
        revision > _safeInteger ||
        requestId is! String ||
        !_uuid.hasMatch(requestId) ||
        token is! String ||
        !_actionToken.hasMatch(token) ||
        expiry is! int ||
        expiry <= 0 ||
        expiry > _maxEpochMilliseconds) {
      return null;
    }
    return PushApprovalAction._(
      device: device,
      ref: ref,
      deliveryId: deliveryId,
      sessionId: sessionId,
      turnId: turnId,
      approvalId: approvalId,
      runtimeBootId: runtimeBootId,
      expectedRevision: revision,
      requestId: requestId,
      bootId: bootId,
      decisionId: decisionId,
      expiresAt: DateTime.fromMillisecondsSinceEpoch(expiry, isUtc: true),
      token: token,
    );
  }

  /// The host receives the original binding, native ID type, and chosen proof.
  JsonMap approvalBody() => {
    'sessionId': sessionId,
    'turnId': turnId,
    'approvalId': approvalId,
    'interactionRuntimeBootId': runtimeBootId,
    'expectedRevision': expectedRevision,
    'bootId': bootId,
    'interactionDecisionId': decisionId,
    'pushActionToken': _token,
  };

  static const _safeInteger = 9007199254740991;
  static const _maxEpochMilliseconds = 8640000000000000;
  static final _deviceId = RegExp(r'^[a-f0-9]{32}$');
  static final _reference = RegExp(r'^[A-Za-z0-9_-]{8,64}$');
  static final _uuid = RegExp(
    r'^[a-fA-F0-9]{8}-(?:[a-fA-F0-9]{4}-){3}[a-fA-F0-9]{12}$',
  );
  static final _actionToken = RegExp(r'^[0-9a-z]{1,11}\.[A-Za-z0-9_-]{43}$');
  static final _controlText = RegExp(
    r'[\p{Cc}\p{Cf}\p{Zl}\p{Zp}]',
    unicode: true,
  );

  static String? _identifier(Object? value, [int limit = 256]) =>
      value is String &&
          value.length <= limit &&
          value.trim().isNotEmpty &&
          !_controlText.hasMatch(value) &&
          utf8.encode(value).length <= limit
      ? value
      : null;
}
