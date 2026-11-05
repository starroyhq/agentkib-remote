import '../core/strings.dart';
import 'account_repository.dart';

extension AuthText on AppLocalizations {
  /// The message for a failed account request.
  String authErrorText(Object error) {
    if (error is AccountException && error.status == 429) return rateError;
    final code = error is AccountException ? error.code : '';
    return switch (code) {
      'native_auth_unavailable' => serviceUpdate,
      'invalid_credentials' || 'invalid_factor' => credentialsError,
      'invalid_username' || 'username_unavailable' => usernameError,
      'password_policy' => passwordHint,
      'invalid_recovery_code' => recoveryError,
      'invalid_totp' => totpRejected,
      'login_challenge_expired' => loginVerificationExpired,
      'signup_disabled' => signupDisabled,
      'rate_limited' || 'authentication_busy' => rateError,
      'secure_storage_unavailable' => storageError,
      'authentication_required' || 'identity_changed' => authenticationRequired,
      _ => requestError,
    };
  }
}
