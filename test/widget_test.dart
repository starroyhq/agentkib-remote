import 'package:agentkib_remote/core/preferences.dart';
import 'package:agentkib_remote/core/providers.dart';
import 'package:agentkib_remote/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'support/fakes.dart';

void main() {
  final cases = [
    (
      const Locale('en'),
      'Home',
      'Conversations',
      'Account',
      'Sign in / Create account',
    ),
    (
      const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hans'),
      '首页',
      '会话',
      '我的',
      '登录 / 注册',
    ),
    (
      const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'),
      '首頁',
      '會話',
      '我的',
      '登入 / 註冊',
    ),
    (const Locale('ja'), 'ホーム', '会話', 'アカウント', 'ログイン / 登録'),
  ];
  for (final item in cases) {
    testWidgets('three destinations and account in ${item.$1}', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final prefs = Preferences()
        ..locale = item.$1
        ..reduceTransparency = true;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            secretStoreProvider.overrideWithValue(MemorySecrets()),
            preferencesProvider.overrideWith((ref) => prefs),
          ],
          child: const AgentKibApp(),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text(item.$2), findsWidgets);
      await tester.tap(find.text(item.$3).last);
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.computer), findsWidgets);
      await tester.tap(find.text(item.$4).last);
      await tester.pumpAndSettle();
      expect(find.text(item.$5), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
  testWidgets('dark appearance and enlarged text stay navigable', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 720);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 1.8;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final prefs = Preferences()
      ..locale = const Locale('en')
      ..theme = ThemeMode.dark
      ..reduceTransparency = true;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          secretStoreProvider.overrideWithValue(MemorySecrets()),
          preferencesProvider.overrideWith((ref) => prefs),
        ],
        child: const AgentKibApp(),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('Account').last);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('Sign in / Create account'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
