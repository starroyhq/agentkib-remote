import 'dart:convert';
import 'dart:io';

import 'package:agentkib_remote/conversations/conversation_screen.dart';
import 'package:agentkib_remote/core/providers.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:agentkib_remote/inbox/inbox_controller.dart';
import 'package:agentkib_remote/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../test/support/fakes.dart';
import '../tool/preview_app.dart' as preview;

const _sessionTitle = '检查移动端导航与输入';
const _draft = '未发送草稿：你好 👩🏽‍💻\nReturn after changing the theme';
const _captureScreenshots = bool.fromEnvironment('GLASS_APP_FLOW_SCREENSHOTS');

Finder _tab(String label) => find.descendant(
  of: find.byType(LiquidGlassTabBar),
  matching: find.text(label),
);

Future<void> _settle(WidgetTester tester) async {
  await tester.pumpAndSettle(const Duration(milliseconds: 100));
  expect(tester.takeException(), isNull);
}

Future<void> _waitForInsets(
  WidgetTester tester, {
  required bool visible,
}) async {
  final deadline = DateTime.now().add(const Duration(seconds: 10));
  while ((tester.view.viewInsets.bottom > 0) != visible &&
      DateTime.now().isBefore(deadline)) {
    await tester.pump(const Duration(milliseconds: 100));
  }
  expect(
    tester.view.viewInsets.bottom > 0,
    visible,
    reason: visible
        ? 'The system keyboard must be visible after tapping input.'
        : 'The system keyboard must close without leaving the chat.',
  );
  await _settle(tester);
}

void _expectMaterial(WidgetTester tester, Brightness brightness) {
  final context = tester.element(find.byType(Scaffold).last);
  expect(Theme.of(context).brightness, brightness);
  expect(LiquidGlassTheme.modeOf(context), LiquidGlassMode.fallback);
  final glass = LiquidGlassTheme.of(context);
  expect(glass.reduceTransparency, isFalse);
  expect(glass.reduceMotion, isFalse);
}

void _expectDraft(WidgetTester tester) {
  expect(find.byType(ConversationScreen), findsOneWidget);
  expect(find.byType(TextField), findsOneWidget);
  expect(
    tester.widget<TextField>(find.byType(TextField)).controller!.text,
    _draft,
  );
}

Future<void> _pressBack(WidgetTester tester) async {
  final back = find.byWidgetPredicate(
    (widget) =>
        widget is LiquidGlassButton && widget.icon == Icons.arrow_back_ios_new,
  );
  expect(back, findsOneWidget);
  await tester.tap(back);
  await _settle(tester);
}

Future<void> _backToCatalog(WidgetTester tester) async {
  await _pressBack(tester);
  expect(find.byType(ConversationScreen), findsNothing);
  expect(find.text(_sessionTitle), findsOneWidget);
  expect(find.byType(LiquidGlassTabBar), findsOneWidget);
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('Fallback actual pages retain draft across themes', (
    tester,
  ) async {
    expect(
      Platform.isAndroid || Platform.isIOS,
      isTrue,
      reason: 'Mobile fallback acceptance; native iOS uses XCTest.',
    );
    SharedPreferences.setMockInitialValues({});
    final screenshots = <String>[];
    final steps = <String>[];

    Future<void> capture(String name) async {
      if (!_captureScreenshots) return;
      await binding.takeScreenshot(name);
      screenshots.add('$name.png');
      debugPrint('GLASS_APP_FLOW_SCREENSHOT $name.png');
    }

    await preview.main();
    await _settle(tester);
    // Keep the normal rendering surface for acceptance by default. Flutter's
    // optional screenshot conversion can change backdrop compositing, so those
    // captures supplement interaction checks, not normal-material inspection.
    if (_captureScreenshots) {
      await binding.convertFlutterSurfaceToImage();
      await tester.pump();
    }
    try {
      final container = ProviderScope.containerOf(
        tester.element(find.byType(AgentKibApp)),
        listen: false,
      );
      final host = container.read(hostProvider);
      final client = host.client! as FakeHostClient;
      final preferences = container.read(preferencesProvider);
      expect(preferences.reduceTransparency, isFalse);
      expect(preferences.reduceMotion, isFalse);
      _expectMaterial(tester, Brightness.dark);

      // The preview host's catalog only supports limited inbox coverage.
      final inbox = container.read(inboxProvider);
      expect(host.access?.approved, isTrue);
      expect(host.taskSummary, isNull);
      expect(host.catalog!.sessions.single.reportsPendingInteraction, isFalse);
      expect(inbox.unreported, isTrue);
      expect(inbox.statusUnconfirmed, isFalse);
      final inboxStatus = find.byKey(const ValueKey('inbox-status'));
      expect(inboxStatus, findsOneWidget);
      expect(
        find.descendant(of: inboxStatus, matching: find.text('已检查的会话中暂无待处理事项')),
        findsOneWidget,
      );
      expect(find.text('一切就绪'), findsNothing);
      steps.add('legacy catalog explicitly shows limited inbox coverage');
      await capture('glass-app-flow-dark-inbox');
      await tester.tap(_tab('会话'));
      await _settle(tester);
      expect(find.text(_sessionTitle), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('catalog-create')));
      await _settle(tester);
      expect(find.text('新建会话'), findsWidgets);
      final agentControl = find.byKey(const ValueKey('create-agent'));
      expect(agentControl, findsOneWidget);
      expect(
        find.descendant(of: agentControl, matching: find.text('Codex')),
        findsOneWidget,
      );
      await tester.tap(agentControl);
      await _settle(tester);
      expect(find.text('Claude Code'), findsOneWidget);
      await tester.tap(find.text('Claude Code'));
      await _settle(tester);
      expect(
        find.descendant(of: agentControl, matching: find.text('Claude Code')),
        findsOneWidget,
      );
      await capture('glass-app-flow-dark-create');
      await _pressBack(tester);
      expect(agentControl, findsNothing);
      expect(find.text(_sessionTitle), findsOneWidget);
      steps.add('new-conversation agent selected and screen dismissed');

      await tester.tap(find.text(_sessionTitle));
      await _settle(tester);
      expect(find.byType(ConversationScreen), findsOneWidget);
      expect(find.byType(TextField), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('composer-attach')));
      await _settle(tester);
      expect(find.text('照片'), findsOneWidget);
      await capture('glass-app-flow-dark-attachments');
      // The "+" menu closes with a touch outside it, on its barrier.
      await tester.tapAt(const Offset(20, 120));
      await _settle(tester);
      expect(find.text('照片'), findsNothing);
      expect(find.byType(ConversationScreen), findsOneWidget);
      steps.add('attachment menu opened and dismissed');

      await tester.tap(find.byType(TextField));
      await _waitForInsets(tester, visible: true);
      // Inject editing text through Flutter's input channel. This tests draft
      // and viewport handling, not a Chinese IME's candidate selection UI.
      await tester.enterText(find.byType(TextField), _draft);
      await _settle(tester);
      _expectDraft(tester);
      final keyboardTop =
          (tester.view.physicalSize.height - tester.view.viewInsets.bottom) /
          tester.view.devicePixelRatio;
      expect(
        tester.getRect(find.byType(TextField)).bottom,
        lessThanOrEqualTo(keyboardTop),
        reason: 'The composer remains above the system keyboard.',
      );
      await capture('glass-app-flow-dark-keyboard');
      // Use the platform text-input channel to close the real IME; navigation
      // below still goes through the visible App back button.
      await SystemChannels.textInput.invokeMethod<void>('TextInput.hide');
      await _waitForInsets(tester, visible: false);
      _expectDraft(tester);
      steps.add('draft entered above real keyboard and retained after hide');
      await _backToCatalog(tester);

      for (final (label, mode, brightness) in [
        ('浅色', ThemeMode.light, Brightness.light),
        ('深色', ThemeMode.dark, Brightness.dark),
      ]) {
        await tester.tap(_tab('我的'));
        await _settle(tester);
        final settings = find.byKey(const ValueKey('account-settings'));
        await tester.ensureVisible(settings);
        await tester.tap(settings);
        await _settle(tester);
        final appearance = find.byKey(const ValueKey('account-appearance'));
        final choice = find.descendant(
          of: appearance,
          matching: find.text(label),
        );
        expect(choice, findsOneWidget);
        await tester.ensureVisible(choice);
        await tester.tap(choice);
        await _settle(tester);
        expect(preferences.theme, mode);
        _expectMaterial(tester, brightness);
        await _pressBack(tester);
        expect(settings, findsOneWidget);
        await tester.tap(_tab('会话'));
        await _settle(tester);
        await tester.tap(find.text(_sessionTitle));
        await _settle(tester);
        _expectDraft(tester);
        _expectMaterial(tester, brightness);
        await capture('glass-app-flow-${mode.name}-retained-draft');
        // Repeat the real sheet after each theme change to catch stale route
        // overlays or barriers, not merely a correct theme preference value.
        await tester.tap(find.byKey(const ValueKey('composer-attach')));
        await _settle(tester);
        expect(find.text('照片'), findsOneWidget);
        await tester.tapAt(const Offset(20, 120));
        await _settle(tester);
        expect(find.text('照片'), findsNothing);
        _expectDraft(tester);
        await _backToCatalog(tester);
        steps.add(
          '$label selected in Settings; draft and sheet survive reentry',
        );
      }
      expect(client.sends, 0);
      expect(host.current?.address, 'https://preview.example.test');
      final result = <String, Object?>{
        'platform': '${Platform.operatingSystem}; debug',
        'material': 'fallback; reduceTransparency=false; reduceMotion=false',
        'screenshot_surface_conversion': _captureScreenshots,
        'source': 'tool/preview_app.dart synthetic account and host',
        'steps': steps,
        'dispatches': client.sends,
        'screenshots': screenshots,
        'limits':
            'No physical-device performance or Chinese IME candidate test',
      };
      (binding.reportData ??= {})['glass_app_flow'] = result;
      debugPrint('GLASS_APP_FLOW_RESULT ${jsonEncode(result)}');
    } catch (_) {
      await capture('glass-app-flow-failure');
      rethrow;
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await _settle(tester);
    }
  });
}
