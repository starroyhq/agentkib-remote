import 'package:flutter/material.dart';

import '../core/strings.dart';
import 'account_repository.dart';

class AuthStrings {
  const AuthStrings(this.locale);
  final Locale locale;
  static AuthStrings of(BuildContext context) =>
      AuthStrings(Localizations.localeOf(context));

  String call(String key) {
    final index = locale.languageCode == 'ja'
        ? 3
        : locale.languageCode == 'zh'
        ? (locale.scriptCode == 'Hant' ||
                  ['TW', 'HK', 'MO'].contains(locale.countryCode)
              ? 2
              : 1)
        : 0;
    return _words[key]?[index] ?? AppStrings(locale)(key);
  }

  String error(Object error) {
    if (error is AccountException && error.status == 429) {
      return call('rateError');
    }
    final code = error is AccountException ? error.code : '';
    return call(switch (code) {
      'native_auth_unavailable' => 'serviceUpdate',
      'invalid_credentials' || 'invalid_factor' => 'credentialsError',
      'invalid_username' || 'username_unavailable' => 'usernameError',
      'password_policy' => 'passwordHint',
      'invalid_signup_code' => 'invitationError',
      'invalid_recovery_code' => 'recoveryError',
      'signup_disabled' => 'signupDisabled',
      'rate_limited' || 'authentication_busy' => 'rateError',
      'secure_storage_unavailable' => 'storageError',
      'authentication_required' ||
      'identity_changed' => 'authentication_required',
      _ => 'requestError',
    });
  }

  static const _words = <String, List<String>>{
    'signIn': ['Sign in', '登录', '登入', 'ログイン'],
    'signUp': ['Create account', '注册账号', '註冊帳號', 'アカウント作成'],
    'reset': ['Reset password', '重置密码', '重設密碼', 'パスワード再設定'],
    'forgot': ['Forgot password?', '忘记密码？', '忘記密碼？', 'パスワードを忘れた場合'],
    'backToLogin': ['Back to sign in', '返回登录', '返回登入', 'ログインに戻る'],
    'username': ['Username', '用户名', '使用者名稱', 'ユーザー名'],
    'usernameHint': [
      '3–32 letters, numbers, underscores or hyphens.',
      '3–32 位字母、数字、下划线或连字符。',
      '3–32 位英文字母、數字、底線或連字號。',
      '英数字、アンダースコア、ハイフンで 3〜32 文字。',
    ],
    'passwordHint': [
      'Use 12–256 characters and avoid common passwords.',
      '请使用 12–256 个字符，避免常见密码。',
      '請使用 12–256 個字元，避免常見密碼。',
      '12〜256 文字で、よく使われるパスワードを避けてください。',
    ],
    'confirmPassword': ['Confirm password', '确认密码', '確認密碼', 'パスワードの確認'],
    'passwordMismatch': [
      'The passwords do not match.',
      '两次输入的密码不一致。',
      '兩次輸入的密碼不一致。',
      'パスワードが一致しません。',
    ],
    'required': ['This field is required.', '请填写此项。', '請填寫此項。', '入力してください。'],
    'showPassword': ['Show password', '显示密码', '顯示密碼', 'パスワードを表示'],
    'hidePassword': ['Hide password', '隐藏密码', '隱藏密碼', 'パスワードを隠す'],
    'verification': ['Two-step verification', '双重验证', '雙重驗證', '2 段階認証'],
    'verificationHint': [
      'Leave blank if two-step verification is not enabled. A recovery code can replace the authenticator code and signs out other sessions.',
      '未开启双重验证可留空。恢复码可代替验证码，使用后会退出其他登录会话。',
      '未開啟雙重驗證可留空。復原碼可代替驗證碼，使用後會登出其他登入工作階段。',
      '2 段階認証が無効の場合は空欄にできます。復旧コードは認証コードの代わりに使え、他のセッションをログアウトします。',
    ],
    'authenticator': ['Authenticator', '验证码', '驗證碼', '認証コード'],
    'recovery': ['Recovery code', '恢复码', '復原碼', '復旧コード'],
    'totpError': [
      'Enter a six-digit code.',
      '请输入六位验证码。',
      '請輸入六位驗證碼。',
      '6 桁のコードを入力してください。',
    ],
    'invitation': ['Invitation code', '注册邀请码', '註冊邀請碼', '登録招待コード'],
    'resetHint': [
      'Use an unused recovery code to set a new password. This signs out all sessions and turns off the authenticator. Sign in again afterwards.',
      '使用尚未用过的恢复码设置新密码。重置将退出所有登录会话并关闭验证器，之后请重新登录。',
      '使用尚未用過的復原碼設定新密碼。重設將登出所有登入工作階段並停用驗證器，之後請重新登入。',
      '未使用の復旧コードで新しいパスワードを設定します。すべてのセッションをログアウトし、認証アプリを無効にします。その後ログインしてください。',
    ],
    'resetDone': [
      'Password reset. Sign in with your new password.',
      '密码已重置，请使用新密码登录。',
      '密碼已重設，請使用新密碼登入。',
      'パスワードを再設定しました。新しいパスワードでログインしてください。',
    ],
    'serviceUpdate': [
      'The account service needs an update to support sign-in in the app.',
      '账号服务需要更新，才能在 App 内登录。',
      '帳號服務需要更新，才能在 App 內登入。',
      'アプリ内ログインにはアカウントサービスの更新が必要です。',
    ],
    'signupDisabled': [
      'Registration is currently closed. You can still sign in to an existing account.',
      '暂未开放注册，已有账号仍可登录。',
      '暫未開放註冊，已有帳號仍可登入。',
      '現在、新規登録は停止中です。既存のアカウントでログインできます。',
    ],
    'credentialsError': [
      'Incorrect username, password or verification code.',
      '用户名、密码或验证码有误。',
      '使用者名稱、密碼或驗證碼有誤。',
      'ユーザー名、パスワード、認証コードのいずれかが正しくありません。',
    ],
    'usernameError': [
      'This username is invalid or unavailable.',
      '用户名无效或已被使用。',
      '使用者名稱無效或已被使用。',
      'このユーザー名は無効か、使用できません。',
    ],
    'invitationError': [
      'The invitation code is invalid, used or expired.',
      '邀请码无效、已使用或已过期。',
      '邀請碼無效、已使用或已過期。',
      '招待コードが無効、使用済み、または期限切れです。',
    ],
    'recoveryError': [
      'The recovery code is invalid or already used.',
      '恢复码无效或已使用。',
      '復原碼無效或已使用。',
      '復旧コードが無効、または使用済みです。',
    ],
    'rateError': [
      'Too many attempts. Please try again later.',
      '尝试次数过多，请稍后再试。',
      '嘗試次數過多，請稍後再試。',
      '試行回数が多すぎます。しばらくしてから再試行してください。',
    ],
    'requestError': [
      'Unable to complete the request. Check your connection and try again.',
      '请求未能完成，请检查网络后重试。',
      '請求未能完成，請檢查網路後重試。',
      '処理を完了できませんでした。接続を確認して再試行してください。',
    ],
    'storageError': [
      'Sign-in could not be saved securely. Unlock your device and sign in again.',
      '无法安全保存登录，请解锁设备后重新登录。',
      '無法安全儲存登入，請解鎖裝置後重新登入。',
      'ログインを安全に保存できませんでした。端末のロックを解除して、再度ログインしてください。',
    ],
    'signupUnknown': [
      'Registration may have completed. Sign in with the password you just set. If successful, generate new recovery codes in Security; do not submit registration again.',
      '注册可能已经完成。请使用刚设置的密码登录；登录成功后，在账号安全中重新生成恢复码。请勿重复提交注册。',
      '註冊可能已經完成。請使用剛設定的密碼登入；登入成功後，在帳號安全中重新產生復原碼。請勿重複提交註冊。',
      '登録が完了した可能性があります。設定したパスワードでログインし、セキュリティで復旧コードを再生成してください。登録を再送信しないでください。',
    ],
    'resetUnknown': [
      'The password may already have changed. Sign in with your new password; do not reuse the recovery code to reset it again.',
      '密码可能已经重置。请使用新密码登录，不要再次使用该恢复码重置密码。',
      '密碼可能已經重設。請使用新密碼登入，不要再次使用該復原碼重設密碼。',
      'パスワードが変更された可能性があります。新しいパスワードでログインし、同じ復旧コードで再設定を繰り返さないでください。',
    ],
    'loginUnknown': [
      'Sign-in could not be confirmed. If you used a recovery code, it may have been consumed. Sign in again using an authenticator code or another unused recovery code.',
      '无法确认登录结果。若使用了恢复码，该码可能已经消耗。请使用验证码或另一枚未使用的恢复码重新登录。',
      '無法確認登入結果。若使用了復原碼，該碼可能已經消耗。請使用驗證碼或另一枚未使用的復原碼重新登入。',
      'ログイン結果を確認できません。使用した復旧コードは消費された可能性があります。認証コードか別の未使用の復旧コードで再度ログインしてください。',
    ],
    'registrationCodesHint': [
      'These codes are shown only once. Save them somewhere safe before continuing. They let you recover your account if you forget your password.',
      '这些恢复码只显示一次。请先妥善保存，再继续。忘记密码时需要使用恢复码找回账号。',
      '這些復原碼只顯示一次。請先妥善儲存，再繼續。忘記密碼時需要使用復原碼找回帳號。',
      'コードは一度だけ表示されます。続行する前に安全に保存してください。パスワードを忘れたときにアカウントを復旧できます。',
    ],
  };
}
