import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/conversations/advanced_screen.dart';
import 'package:agentkib_remote/core/strings.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final en = lookupAppLocalizations(const Locale('en'));
  final zh = lookupAppLocalizations(const Locale('zh'));

  test(
    "why an Antigravity turn did not run is explained in every language",
    () {
      const codes = [
        'antigravity-cli-unavailable',
        'antigravity-login-required',
        'antigravity-usage-limited',
        'antigravity-run-failed',
      ];
      for (final locale in const ['en', 'zh', 'zh_Hant', 'ja']) {
        final parts = locale.split('_');
        final s = lookupAppLocalizations(
          parts.length == 2
              ? Locale.fromSubtags(languageCode: parts[0], scriptCode: parts[1])
              : Locale(locale),
        );
        final texts = {for (final code in codes) s.hostReasonText(code)};
        expect(texts.contains(null), isFalse, reason: locale);
        expect(texts.length, codes.length, reason: locale);
      }
      expect(
        en.hostReasonText('antigravity-cli-unavailable'),
        contains('Antigravity CLI'),
      );
    },
  );

  test("Antigravity's modes are named in its own words", () {
    expect(en.antigravityPermissionName('accept-edits'), 'Accept edits');
    expect(zh.antigravityPermissionName('plan'), '计划');
    expect(en.antigravityPermissionName('yolo'), 'yolo');
  });

  test(
    'an Antigravity settings change sends its model, thought level and mode',
    () {
      final settings = SessionSettings.fromJson({
        'sessionId': 's1',
        'available': true,
        'revision': 3,
        'executionMode': 'acp-managed',
        'current': {
          'modelId': 'gemini-3.8-flash',
          'effort': 'low',
          'permissionMode': 'accept-edits',
        },
        'writable': {
          'model': {'available': true},
          'effort': {'available': true},
          'permissionMode': {'available': true},
          'policy': {'available': true},
          'mode': {'available': true},
        },
        'options': {
          'models': [
            {
              'id': 'gemini-3.8-flash',
              'name': 'Gemini 3.8 Flash',
              'efforts': ['low', 'medium', 'high'],
            },
          ],
          'permissionModes': [
            {'id': 'default', 'name': 'Default'},
            {'id': 'auto', 'name': 'Auto'},
          ],
        },
      });
      final draft = AdvancedSettingsDraft(
        settings,
        claude: false,
        antigravity: true,
      );
      expect(draft.permission, 'accept-edits');
      draft
        ..permission = 'auto'
        ..edited.add('permissionMode')
        ..effort = 'high'
        ..edited.add('effort')
        ..mode = 'plan'
        ..edited.add('mode');
      expect(draft.parameters(), {'effort': 'high', 'permissionMode': 'auto'});
    },
  );
}
