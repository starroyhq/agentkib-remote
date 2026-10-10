import 'package:flutter/material.dart';
import '../core/strings.dart';

class AccountStrings {
  const AccountStrings(this.locale);
  final Locale locale;
  static AccountStrings of(BuildContext context) =>
      AccountStrings(Localizations.localeOf(context));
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

  String session(Map<String, Object?> value) => call(switch (value['kind']) {
    'web' => 'web',
    'desktop' => 'desktop',
    'mobile' => switch (value['clientId']) {
      'agentkib-remote-ios' ||
      'agentkib-remote-ios-dev' ||
      'agentkib-mobile-ios' ||
      'agentkib-mobile-ios-dev' => 'remoteIos',
      'agentkib-remote-android' ||
      'agentkib-remote-android-dev' ||
      'agentkib-mobile-android' ||
      'agentkib-mobile-android-dev' => 'remoteAndroid',
      _ => 'unknown',
    },
    _ => 'unknown',
  });
  String event(Object? type) =>
      _words.containsKey('event_$type') ? call('event_$type') : call('unknown');
  static const _words = <String, List<String>>{
    'web': ['Web browser', '网页浏览器', '網頁瀏覽器', 'ウェブブラウザ'],
    'desktop': ['Desktop app', '桌面 App', '桌面 App', 'デスクトップアプリ'],
    'remoteIos': ['iOS app', 'iOS App', 'iOS App', 'iOS アプリ'],
    'remoteAndroid': [
      'Android app',
      'Android App',
      'Android App',
      'Android アプリ',
    ],
    'created': ['Created', '创建时间', '建立時間', '作成日時'],
    'expires': ['Expires', '到期时间', '到期時間', '有効期限'],
    'sessionHint': [
      'Revoke this sign-in session? Remote computer pairing must be revoked separately.',
      '撤销此登录会话？电脑远控配对仍需单独撤销。',
      '撤銷此登入工作階段？電腦遠端配對仍需個別撤銷。',
      'このログインセッションを取り消しますか？コンピュータのペアリングは別途取り消してください。',
    ],
    'event_mobile_login': [
      'Remote app sign-in',
      '远程 App 登录',
      '遠端 App 登入',
      'リモートアプリログイン',
    ],
    'event_signup': ['Account created', '账号注册', '帳號註冊', 'アカウント作成'],
    'event_login': ['Web sign-in', '网页登录', '網頁登入', 'ウェブログイン'],
    'event_password_reset': ['Password reset', '密码重置', '密碼重設', 'パスワード再設定'],
    'event_reauthenticate': ['Identity verified', '身份验证', '身分驗證', '本人確認'],
    'event_desktop_login': ['Desktop sign-in', '桌面登录', '桌面登入', 'デスクトップログイン'],
    'event_refresh_replay': [
      'Token replay detected; session revoked',
      '发现令牌重放，已撤销登录',
      '發現權杖重播，已撤銷登入',
      'トークン再利用を検出、セッション取り消し',
    ],
    'event_session_revoked': [
      'Sign-in session revoked',
      '登录会话已撤销',
      '登入工作階段已撤銷',
      'ログインセッション取り消し',
    ],
    'event_device_registered': [
      'Computer registered',
      '电脑已登记',
      '電腦已登記',
      'コンピュータ登録',
    ],
    'event_device_claimed': [
      'Computer linked to account',
      '电脑已绑定账号',
      '電腦已綁定帳號',
      'コンピュータをアカウントに関連付け',
    ],
    'event_device_revoked': [
      'Computer revoked',
      '电脑已撤销',
      '電腦已撤銷',
      'コンピュータ取り消し',
    ],
    'event_password_changed': ['Password changed', '密码已修改', '密碼已修改', 'パスワード変更'],
    'event_recovery_codes_changed': [
      'Recovery codes regenerated',
      '恢复码已重新生成',
      '復原碼已重新產生',
      '復旧コード再生成',
    ],
    'event_totp_setup': [
      'Authenticator setup started',
      '动态验证码设置开始',
      '動態驗證碼設定開始',
      '認証アプリ設定開始',
    ],
    'event_totp_enable': [
      'Authenticator enabled',
      '动态验证码已开启',
      '動態驗證碼已開啟',
      '認証アプリ有効化',
    ],
    'event_totp_disable': [
      'Authenticator disabled',
      '动态验证码已关闭',
      '動態驗證碼已關閉',
      '認証アプリ無効化',
    ],
    'event_account_deleted': ['Account deleted', '账号已删除', '帳號已刪除', 'アカウント削除'],
    'event_operator_update': [
      'Account quota or status updated',
      '账号配额或状态已更新',
      '帳號配額或狀態已更新',
      'アカウント枠または状態を更新',
    ],
  };
}
