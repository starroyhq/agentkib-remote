import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/conversations/advanced_screen.dart';
import 'package:agentkib_remote/core/strings.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final en = lookupAppLocalizations(const Locale('en'));
  final zh = lookupAppLocalizations(const Locale('zh'));

  test('Devin CLI refusals are explained in every language', () {
    const codes = [
      'devin-login-required',
      'devin-workspace-untrusted',
      'devin-cli-unavailable',
      'devin-cli-update-required',
      'devin-run-failed',
      'devin-session-not-found',
      'devin-run-stopped',
      'session-open-elsewhere',
      'attachments-unsupported',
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
      en.hostReasonText('devin-login-required'),
      contains('devin auth login'),
    );
  });

  test("Devin's permission modes are named in Devin's words", () {
    expect(en.devinPermissionName('accept-edits'), 'Accept edits');
    expect(zh.devinPermissionName('auto'), '只读');
    // A mode the app does not know stays as the host names it.
    expect(en.devinPermissionName('yolo'), 'yolo');
  });

  test('a Devin settings change sends only its model and permission mode', () {
    final settings = SessionSettings.fromJson({
      'sessionId': 's1',
      'available': true,
      'revision': 2,
      'executionMode': 'devin-print',
      'current': {'modelId': 'swe-2', 'permissionMode': 'accept-edits'},
      'defaults': {'permissionMode': 'accept-edits'},
      'writable': {
        'model': {'available': true},
        'permissionMode': {'available': true},
        'policy': {'available': true},
        'mode': {'available': true},
      },
      'options': {
        'models': [
          {'id': 'swe-2', 'name': 'SWE-2', 'efforts': <String>[]},
        ],
        'permissionModes': [
          {'id': 'auto', 'name': 'auto'},
          {'id': 'accept-edits', 'name': 'accept-edits'},
        ],
      },
    });
    final draft = AdvancedSettingsDraft(settings, claude: false, devin: true);
    expect(draft.permission, 'accept-edits');
    draft
      ..permission = 'auto'
      ..policy = 'workspace-write-on-request'
      ..mode = 'plan'
      ..edited.addAll(['permissionMode', 'policy', 'mode']);
    expect(draft.parameters(), {'permissionMode': 'auto'});
    // Claude Code's modes are not Devin's.
    draft.permission = 'acceptEdits';
    expect(draft.parameters(), isEmpty);
  });
}
