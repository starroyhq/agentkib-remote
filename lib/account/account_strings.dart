import '../core/strings.dart';

extension AccountText on AppLocalizations {
  /// The kind of client behind an account sign-in session.
  String sessionClient(Map<String, Object?> value) => switch (value['kind']) {
    'web' => web,
    'desktop' => desktop,
    'mobile' => switch (value['clientId']) {
      'agentkib-remote-ios' ||
      'agentkib-remote-ios-dev' ||
      'agentkib-mobile-ios' ||
      'agentkib-mobile-ios-dev' => remoteIos,
      'agentkib-remote-android' ||
      'agentkib-remote-android-dev' ||
      'agentkib-mobile-android' ||
      'agentkib-mobile-android-dev' => remoteAndroid,
      _ => unknown,
    },
    _ => unknown,
  };

  /// An account activity event by its type.
  String accountEvent(Object? type) => switch (type) {
    'mobile_login' => eventMobileLogin,
    'signup' => eventSignup,
    'login' => eventLogin,
    'password_reset' => eventPasswordReset,
    'reauthenticate' => eventReauthenticate,
    'desktop_login' => eventDesktopLogin,
    'refresh_replay' => eventRefreshReplay,
    'session_revoked' => eventSessionRevoked,
    'device_registered' => eventDeviceRegistered,
    'device_claimed' => eventDeviceClaimed,
    'device_revoked' => eventDeviceRevoked,
    'password_changed' => eventPasswordChanged,
    'recovery_codes_changed' => eventRecoveryCodesChanged,
    'totp_setup' => eventTotpSetup,
    'totp_enable' => eventTotpEnable,
    'totp_disable' => eventTotpDisable,
    'account_deleted' => eventAccountDeleted,
    'operator_update' => eventOperatorUpdate,
    _ => unknown,
  };
}
