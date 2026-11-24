import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/account/account_screen.dart';
import 'package:agentkib_remote/conversations/catalog_screen.dart';
import 'package:agentkib_remote/conversations/conversation_screen.dart';
import 'package:agentkib_remote/core/preferences.dart';
import 'package:agentkib_remote/core/providers.dart';
import 'package:agentkib_remote/inbox/inbox_screen.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:agentkib_remote/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';
import 'support/glass_back.dart';
import 'package:agentkib_remote/l10n/app_localizations.dart';

// These tests validate the app's real screens with synthetic state. Widget
// tests use the Flutter renderer; UIKit composition is a separate device check.
class _PreviewPreferences extends Preferences {
  void show(ThemeMode value) {
    theme = value;
    notifyListeners();
  }
}

void _phoneSize(WidgetTester tester) {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

ConversationEventPage _messages() => ConversationEventPage.fromJson({
  'events': [
    {'id': 'user', 'kind': 'user-message', 'content': 'Synthetic input'},
    {
      'id': 'tool',
      'kind': 'tool-output',
      'tool_name': 'Shell',
      'content': 'Synthetic tool result',
    },
  ],
});

Future<void> _tab(WidgetTester tester, String label) async {
  await tester.tap(
    find.descendant(
      of: find.byType(LiquidGlassTabBar),
      matching: find.text(label),
    ),
  );
  await tester.pumpAndSettle();
}

TextEditingController _composer(WidgetTester tester) =>
    tester.widget<TextField>(find.byType(TextField)).controller!;

void main() {
  testWidgets('real app destinations and chat retain state across appearance', (
    tester,
  ) async {
    _phoneSize(tester);
    final secrets = MemorySecrets();
    late FakeHostClient client;
    final host = HostRepository(
      secrets,
      clientFactory: (connection, _, _) => client = FakeHostClient(connection),
    );
    await host.connect('https://synthetic.example.test', name: 'Test computer');
    client.page = _messages();
    final preferences = _PreviewPreferences()
      ..locale = const Locale('en')
      ..theme = ThemeMode.light
      ..reduceMotion = true;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          secretStoreProvider.overrideWithValue(secrets),
          preferencesProvider.overrideWith((ref) => preferences),
          hostProvider.overrideWith((ref) => host),
        ],
        child: const AgentKibApp(),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(InboxScreen), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(LiquidGlassTabBar),
        matching: find.byIcon(Icons.search),
      ),
      findsOneWidget,
    );
    expect(find.text('Test computer'), findsWidgets);

    await _tab(tester, 'Account');
    expect(find.byType(AccountScreen), findsOneWidget);
    expect(find.text('Sign in / Create account'), findsOneWidget);
    preferences.show(ThemeMode.dark);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('account-settings')));
    await tester.pumpAndSettle();
    final appearance = tester.widget<LiquidGlassSegmentedControl<ThemeMode>>(
      find.byType(LiquidGlassSegmentedControl<ThemeMode>),
    );
    expect(appearance.selected, ThemeMode.dark);
    expect(
      Theme.of(
        tester.element(find.byType(LiquidGlassSegmentedControl<ThemeMode>)),
      ).brightness,
      Brightness.dark,
    );
    await tapGlassBack(tester);
    await tester.pumpAndSettle();
    expect(find.byType(AccountScreen), findsOneWidget);

    await _tab(tester, 'Conversations');
    expect(find.byType(CatalogScreen), findsOneWidget);
    final tabContext = tester.element(find.byType(LiquidGlassTabBar));
    final rootRoute = ModalRoute.of(tabContext)!;
    final rootNavigator = Navigator.of(tabContext, rootNavigator: true);
    final catalogNavigator = Navigator.of(
      tester.element(find.byType(CatalogScreen)),
    );
    expect(catalogNavigator, isNot(same(rootNavigator)));
    expect(rootRoute.navigator, same(rootNavigator));
    expect(rootRoute.isCurrent, isTrue);
    await tester.tap(find.byKey(const ValueKey('catalog-create')));
    await tester.pumpAndSettle();
    final sheetRoute = ModalRoute.of(tester.element(find.text('Codex')))!;
    expect(sheetRoute, isA<PopupRoute<Object?>>());
    expect(sheetRoute.navigator, same(rootNavigator));
    expect(rootRoute.isCurrent, isFalse);
    expect(find.text('Claude Code'), findsOneWidget);
    // Cancel the new-conversation sheet: no managed session or model
    // invocation.
    rootNavigator.pop();
    await tester.pumpAndSettle();
    expect(rootRoute.isCurrent, isTrue);
    expect(find.text('Claude Code'), findsNothing);
    expect(client.sends, 0);
    await tester.tap(find.text('Synthetic conversation'));
    await tester.pumpAndSettle();
    client.ready();
    await tester.pumpAndSettle();
    expect(find.byType(ConversationScreen), findsOneWidget);
    expect(find.byType(LiquidGlassButtonGroup), findsWidgets);
    expect(find.byType(LiquidGlassSurface), findsWidgets);
    await tester.enterText(find.byType(TextField), '未发送 👩🏽‍💻 draft');
    final editor = _composer(tester);
    editor.selection = const TextSelection(baseOffset: 0, extentOffset: 3);
    preferences.show(ThemeMode.light);
    await tester.pumpAndSettle();
    expect(_composer(tester), same(editor));
    expect(editor.text, '未发送 👩🏽‍💻 draft');
    expect(
      editor.selection,
      const TextSelection(baseOffset: 0, extentOffset: 3),
    );
    expect(client.sends, 0);

    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Shell · Synthetic tool result'));
    await tester.pumpAndSettle();
    expect(find.text('Synthetic tool result'), findsOneWidget);
    preferences.show(ThemeMode.dark);
    await tester.pumpAndSettle();
    await tapGlassBack(tester);
    await tester.pumpAndSettle();
    expect(_composer(tester), same(editor));
    expect(editor.text, '未发送 👩🏽‍💻 draft');
    expect(client.sends, 0);
    await tester.tap(
      find.byWidgetPredicate(
        (widget) => widget is LiquidGlassButton && widget.id == 'page-back',
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(CatalogScreen), findsOneWidget);
    await tester.tap(find.text('Synthetic conversation'));
    await tester.pumpAndSettle();
    client.ready();
    await tester.pumpAndSettle();
    expect(_composer(tester).text, '未发送 👩🏽‍💻 draft');
    expect(client.sends, 0);
    await tester.tap(find.byKey(const ValueKey('composer-send')));
    await tester.pumpAndSettle();
    expect(client.sends, 1);
    expect(_composer(tester).text, isEmpty);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    expect(client.updates.hasListener, isFalse);
  });

  testWidgets('injected glass colors update actual chat controls without reset', (
    tester,
  ) async {
    _phoneSize(tester);
    final secrets = MemorySecrets();
    late FakeHostClient client;
    final host = HostRepository(
      secrets,
      clientFactory: (connection, _, _) => client = FakeHostClient(connection),
    );
    await host.connect('https://synthetic.example.test');
    client.page = _messages();
    final palette = ValueNotifier((Brightness.light, const Color(0xff2459b7)));
    final observer = LiquidGlassNavigatorObserver();
    addTearDown(palette.dispose);
    addTearDown(observer.dispose);

    // AgentKib's root intentionally uses its own neutral palette. This host
    // injects the package's public color API into the unchanged real chat page;
    // it does not imply a user-facing custom-color setting exists in the app.
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          secretStoreProvider.overrideWithValue(secrets),
          hostProvider.overrideWith((ref) => host),
        ],
        child: ValueListenableBuilder(
          valueListenable: palette,
          builder: (context, value, _) {
            final scheme = ColorScheme.fromSeed(
              seedColor: value.$2,
              brightness: value.$1,
            );
            return MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              navigatorObservers: [observer],
              theme: ThemeData(colorScheme: scheme),
              builder: (context, child) => LiquidGlassTheme(
                data: LiquidGlassThemeData(
                  mode: LiquidGlassMode.fallback,
                  reduceMotion: true,
                  colors: LiquidGlassColors.fromColorScheme(scheme),
                ),
                child: child!,
              ),
              home: ConversationScreen(session: testSession()),
            );
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    client.ready();
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '颜色切换保留草稿 👩🏽‍💻');
    final editor = _composer(tester);
    for (final choice in [
      (Brightness.light, const Color(0xff237957)),
      (Brightness.dark, const Color(0xff237957)),
      (Brightness.dark, const Color(0xff2459b7)),
    ]) {
      palette.value = choice;
      await tester.pumpAndSettle();
      expect(_composer(tester), same(editor));
      expect(editor.text, '颜色切换保留草稿 👩🏽‍💻');
      expect(client.sends, 0);
      final send = find.byKey(const ValueKey('composer-send'));
      final theme = LiquidGlassTheme.of(tester.element(send));
      expect(
        theme.colors.accent,
        ColorScheme.fromSeed(
          seedColor: choice.$2,
          brightness: choice.$1,
        ).primary,
      );
      final surface = tester.widget<Material>(
        find.descendant(of: send, matching: find.byType(Material)).first,
      );
      expect(surface.color, theme.colors.accent);
      expect(tester.takeException(), isNull);
    }
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Shell · Synthetic tool result'));
    await tester.pumpAndSettle();
    palette.value = (Brightness.light, const Color(0xff2459b7));
    await tester.pumpAndSettle();
    expect(find.text('Synthetic tool result'), findsOneWidget);
    await tapGlassBack(tester);
    await tester.pumpAndSettle();
    expect(_composer(tester), same(editor));
    expect(editor.text, '颜色切换保留草稿 👩🏽‍💻');
    expect(client.sends, 0);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    expect(client.updates.hasListener, isFalse);
  });
}
