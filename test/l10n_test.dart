import 'dart:convert';
import 'dart:io';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/account/account_repository.dart';
import 'package:agentkib_remote/core/preferences.dart';
import 'package:agentkib_remote/core/strings.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

Set<String> _messages(String locale) {
  final arb =
      jsonDecode(File('lib/l10n/app_$locale.arb').readAsStringSync())
          as Map<String, Object?>;
  return arb.keys.where((key) => !key.startsWith('@')).toSet();
}

void main() {
  test('every language defines every message of the English template', () {
    final template = _messages('en');
    for (final locale in ['zh', 'zh_Hant', 'ja']) {
      expect(_messages(locale), template, reason: locale);
    }
  });

  test('the app locales pick their own text', () {
    String computers(Locale locale) => lookupAppLocalizations(locale).computers;
    expect(computers(const Locale('en')), 'Computers');
    expect(
      computers(
        const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hans'),
      ),
      '电脑',
    );
    expect(
      computers(
        const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'),
      ),
      '電腦',
    );
    expect(computers(const Locale('ja')), 'コンピュータ');
  });

  test(
    'Chinese for Taiwan, Hong Kong and Macau reads Traditional, script or not',
    () {
      String? script(Locale locale) => Preferences.resolveLocale([
        locale,
      ], Preferences.supportedLocales).scriptCode;
      for (final country in ['TW', 'HK', 'MO']) {
        expect(script(Locale('zh', country)), 'Hant', reason: country);
      }
      expect(
        script(
          const Locale.fromSubtags(
            languageCode: 'zh',
            scriptCode: 'Hant',
            countryCode: 'TW',
          ),
        ),
        'Hant',
      );
      expect(
        script(
          const Locale.fromSubtags(
            languageCode: 'zh',
            scriptCode: 'Hans',
            countryCode: 'HK',
          ),
        ),
        'Hans',
      );
      expect(script(const Locale('zh', 'CN')), 'Hans');
      expect(script(const Locale('zh')), 'Hans');
      expect(
        Preferences.resolveLocale([
          const Locale('fr'),
        ], Preferences.supportedLocales),
        const Locale('en'),
      );
    },
  );

  test('English counts read in the singular for one', () {
    final en = lookupAppLocalizations(const Locale('en'));
    expect(en.sessionCount(1), '1 conversation');
    expect(en.sessionCount(3), '3 conversations');
    expect(en.filesCount(1), '1 file');
    expect(en.filesCount(2), '2 files');
    expect(en.inboxOverflow(1), startsWith('1 more conversation is'));
    expect(en.inboxOverflow(4), startsWith('4 more conversations are'));
    final zh = lookupAppLocalizations(const Locale('zh'));
    expect(zh.sessionCount(1), '1 个会话');
    expect(zh.filesCount(2), '2 个文件');
  });

  test('error codes map to their message, others to a generic one', () {
    final en = lookupAppLocalizations(const Locale('en'));
    expect(
      en.errorText(const ApiException('stale_revision')),
      en.staleRevision,
    );
    expect(
      en.errorText(Exception('request_in_progress')),
      en.requestInProgress,
    );
    expect(
      en.errorText(const AccountException('invalid_name', status: 400)),
      en.invalidComputerName,
    );
    expect(
      en.errorText(const ApiException('not_a_known_code')),
      en.requestFailed,
    );
    // An image the agent refused says why, for every agent that takes images.
    expect(
      en.errorText(const ApiException('model-images-unsupported')),
      en.modelImagesUnsupported,
    );
    for (final code in ['attachment-invalid', 'invalid_attachment_image']) {
      expect(en.errorText(ApiException(code)), en.attachmentInvalid);
    }
    for (final code in ['attachment-changed', 'attachment-unavailable']) {
      expect(en.errorText(ApiException(code)), en.attachmentChanged);
    }
  });

  test('attachments over the computer\'s limits are explained', () {
    const codes = [
      'attachment_too_large',
      'attachments_too_large',
      'claude_images_too_large',
      'attachment_storage_full',
    ];
    for (final locale in AppLocalizations.supportedLocales) {
      final s = lookupAppLocalizations(locale);
      final texts = {for (final code in codes) s.errorText(ApiException(code))};
      expect(texts, hasLength(codes.length), reason: '$locale');
      expect(texts, isNot(contains(s.requestFailed)), reason: '$locale');
    }
    final en = lookupAppLocalizations(const Locale('en'));
    expect(
      en.errorText(const ApiException('claude_images_too_large')),
      contains('4 MB'),
    );
  });

  test('the computer\'s reasons say what happened in every locale', () {
    const codes = [
      'session-busy',
      'session-archived',
      'session-compacting',
      'codex-session-directory-missing',
      'codex-cli-version-too-old',
      'claude-cli-unavailable',
      'interaction-answered-elsewhere',
      'unsupported-model',
      'control-disabled',
      'platform-unsupported',
      'provider-unsupported',
    ];
    for (final locale in AppLocalizations.supportedLocales) {
      final s = lookupAppLocalizations(locale);
      for (final code in codes) {
        final text = s.hostReasonText(code);
        expect(text, isNotNull, reason: '$locale $code');
        // A failed request with one of these codes explains it too.
        expect(s.errorText(ApiException(code)), text, reason: '$locale $code');
        expect(text, isNot(s.requestFailed), reason: '$locale $code');
      }
      expect(
        s.hostReasonText('platform-unsupported'),
        s.hostReasonText('provider-unsupported'),
      );
      // Claude Code's stop codes carry a detail; the code is what is explained.
      expect(
        s.hostReasonText('claude-auth-failed: 401 invalid key'),
        s.hostReasonText('claude-auth-failed'),
      );
      expect(s.hostReasonText('session-busy: anything'), isNull);
      expect(s.hostReasonText('not-a-known-code'), isNull);
      expect(s.hostReasonText(null), isNull);
    }
  });

  test(
    'a DeepSeek Harness AgentKib could not start says why in every locale',
    () {
      for (final locale in AppLocalizations.supportedLocales) {
        final s = lookupAppLocalizations(locale);
        final texts = {
          'dsh-start-failed': s.dshStartFailed,
          'dsh-version-unsupported': s.dshVersionUnsupported,
          'dsh-launcher-unavailable': s.dshLauncherUnavailable,
          'dsh-exited': s.dshExited,
          'dsh-session-in-use': s.dshSessionInUse,
        };
        for (final MapEntry(key: code, value: text) in texts.entries) {
          expect(
            s.errorText(ApiException(code)),
            text,
            reason: '$locale $code',
          );
          expect(text, isNot(s.requestFailed), reason: '$locale $code');
        }
        expect(texts.values.toSet(), hasLength(texts.length));
      }
    },
  );

  test(
    'DeepSeek Harness goal and command refusals say why in every locale',
    () {
      for (final locale in AppLocalizations.supportedLocales) {
        final s = lookupAppLocalizations(locale);
        final texts = {
          'goal-changed': s.goalChanged,
          'goal-action-unavailable': s.goalActionUnavailable,
          'goal-rounds-exhausted': s.goalRoundsExhausted,
          'goal-token-budget-unavailable': s.goalTokenBudgetUnavailable,
          'dsh-goal-unavailable': s.dshGoalUnavailable,
          'dsh-permissions-unavailable': s.dshPermissionsUnavailable,
          'dsh-command-window-only': s.dshCommandWindowOnly,
          'dsh-command-attachments': s.dshCommandAttachments,
          'dsh-command-full-access': s.dshCommandFullAccess,
          'dsh-command-unavailable': s.dshCommandUnavailable,
          'dsh-command-failed': s.dshCommandFailed,
        };
        for (final MapEntry(key: code, value: text) in texts.entries) {
          expect(
            s.errorText(ApiException(code)),
            text,
            reason: '$locale $code',
          );
          expect(text, isNot(s.requestFailed), reason: '$locale $code');
        }
        expect(
          texts.values.toSet(),
          hasLength(texts.length),
          reason: '$locale',
        );
      }
    },
  );
}
