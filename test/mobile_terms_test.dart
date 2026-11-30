import 'package:agentkib_remote/core/reason_codes.dart';
import 'package:agentkib_remote/l10n/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('follow-up and quiet hours use the desktop words in four languages', () {
    final expected = {
      const Locale('zh'): ('后续消息处理方式', '引导', '排队', '安静时段'),
      const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'): (
        '後續訊息處理方式',
        '引導',
        '加入佇列',
        '安靜時段',
      ),
      const Locale('ja'): ('フォローアップの動作', '今すぐ反映', 'キューに追加', '通知を控える時間帯'),
      const Locale('en'): (
        'Follow-up behavior',
        'Steer',
        'Queue',
        'Quiet hours',
      ),
    };
    for (final MapEntry(key: locale, value: words) in expected.entries) {
      final s = lookupAppLocalizations(locale);
      expect(
        (
          s.sendWhileRunning,
          s.sendWhileRunningSteer,
          s.sendWhileRunningQueue,
          s.notificationPolicyQuietHours,
        ),
        words,
        reason: '$locale',
      );
      expect(s.steer, s.sendWhileRunningSteer, reason: '$locale');
      expect(s.notificationPolicyQuietStart, isNot(contains('勿')));
    }
  });

  test('recovery buttons read 重试 and errors carry no advice', () {
    for (final locale in AppLocalizations.supportedLocales) {
      final s = lookupAppLocalizations(locale);
      expect(reasonActionLabel(ReasonActionKind.refresh, s), s.retry);
      expect(s.requestError, isNot(matches(RegExp('网络|網路|接続|connection'))));
      expect(s.steeredByDefault, isNot(matches(RegExp('长按|長按|長押し|Hold'))));
    }
  });
}
