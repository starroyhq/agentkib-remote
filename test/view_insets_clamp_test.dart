import 'package:agentkib_remote/core/preferences.dart';
import 'package:agentkib_remote/core/providers.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:agentkib_remote/l10n/app_localizations.dart';
import 'package:agentkib_remote/main.dart';
import 'package:agentkib_remote/ui/common.dart';
import 'package:agentkib_remote/ui/duo_layout.dart';
import 'package:agentkib_remote/ui/sheets.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../tool/glass_acceptance_app.dart';
import 'support/fakes.dart';

void _phoneSize(WidgetTester tester) {
  tester.view.physicalSize = const Size(402, 874);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetViewInsets);
  addTearDown(tester.view.resetPadding);
  addTearDown(tester.view.resetViewPadding);
}

void main() {
  test(
    'NonNegativeViewInsets.sanitize keeps valid data identical and clamps invalid edges',
    () {
      const valid = MediaQueryData(
        size: Size(402, 874),
        padding: EdgeInsets.fromLTRB(0, 62, 0, 34),
        viewPadding: EdgeInsets.fromLTRB(0, 62, 0, 34),
        viewInsets: EdgeInsets.only(bottom: 280),
      );
      expect(identical(NonNegativeViewInsets.sanitize(valid), valid), isTrue);

      const malformed = MediaQueryData(
        size: Size(402, 874),
        padding: EdgeInsets.fromLTRB(-1, 62, double.nan, -0.5),
        viewPadding: EdgeInsets.fromLTRB(0, double.infinity, 0, 34),
        viewInsets: EdgeInsets.fromLTRB(double.negativeInfinity, -2, 12, -0.33),
      );
      final sanitized = NonNegativeViewInsets.sanitize(malformed);
      expect(sanitized.padding, const EdgeInsets.fromLTRB(0, 62, 0, 0));
      expect(sanitized.viewPadding, const EdgeInsets.fromLTRB(0, 0, 0, 34));
      expect(sanitized.viewInsets, const EdgeInsets.fromLTRB(0, 0, 12, 0));
    },
  );

  testWidgets(
    'GlassAcceptanceApp dark nested sheet survives negative keyboard dismiss overshoot',
    (tester) async {
      _phoneSize(tester);
      await tester.pumpWidget(const GlassAcceptanceApp());
      await tester.pumpAndSettle();

      await tester.tap(
        find.descendant(
          of: find.byType(LiquidGlassTabBar),
          matching: find.text('Popups'),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Toggle theme'));
      await tester.pumpAndSettle();
      expect(find.text('Appearance: dark'), findsOneWidget);

      await tester.tap(find.text('Open nested sheet'));
      await tester.pumpAndSettle();
      expect(find.text('Layer 1'), findsOneWidget);

      await tester.enterText(
        find.descendant(
          of: find.byKey(const ValueKey('liquid-glass-sheet-surface')),
          matching: find.byType(TextField),
        ),
        'Layer one draft',
      );
      await tester.pumpAndSettle();
      expect(find.text('Draft 1: Layer one draft'), findsOneWidget);

      // Keyboard opens, then briefly overshoots negative across dismissal frames.
      tester.view.viewInsets = const FakeViewPadding(bottom: 280);
      await tester.pump();
      await tester.tap(find.text('Dismiss keyboard 1'));
      await tester.pump();
      tester.view.viewInsets = const FakeViewPadding(bottom: 40);
      await tester.pump();
      tester.view.viewInsets = const FakeViewPadding(bottom: -0.33);
      await tester.pump();
      tester.view.viewInsets = const FakeViewPadding(bottom: -2);
      await tester.pump();
      tester.view.viewInsets = FakeViewPadding.zero;
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.byType(ErrorWidget), findsNothing);
      expect(find.text('Draft 1: Layer one draft'), findsOneWidget);

      await tester.tap(find.text('Open layer 2'));
      await tester.pumpAndSettle();
      expect(find.text('Layer 2'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  for (final mode in [ThemeMode.light, ThemeMode.dark]) {
    testWidgets(
      'confirmAction (_PaneAlert) survives negative viewInsets in $mode',
      (tester) async {
        _phoneSize(tester);
        await tester.pumpWidget(
          MaterialApp(
            themeMode: mode,
            theme: ThemeData.light(),
            darkTheme: ThemeData.dark(),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            builder: (context, child) => LiquidGlassTheme(child: child!),
            home: Builder(
              builder: (context) => Scaffold(
                body: TextButton(
                  onPressed: () => confirmAction(
                    context,
                    'Confirm operation',
                    'Synthetic confirmation.',
                  ),
                  child: const Text('Open alert'),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('Open alert'));
        await tester.pumpAndSettle();
        expect(find.text('Confirm operation'), findsOneWidget);

        tester.view.viewInsets = const FakeViewPadding(bottom: 280);
        await tester.pump();
        tester.view.viewInsets = const FakeViewPadding(bottom: -1);
        await tester.pump();
        tester.view.viewInsets = FakeViewPadding.zero;
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.byType(ErrorWidget), findsNothing);
        expect(find.text('Confirm operation'), findsOneWidget);
      },
    );
  }

  testWidgets(
    'AgentKibApp clamps negative platform insets for descendant routes and popups',
    (tester) async {
      _phoneSize(tester);
      final secrets = MemorySecrets();
      final host = HostRepository(
        secrets,
        clientFactory: (connection, _, _) => FakeHostClient(connection),
      );
      await host.connect('https://synthetic.example.test', name: 'Test Mac');
      final preferences = Preferences()
        ..locale = const Locale('en')
        ..theme = ThemeMode.dark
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

      final rootContext = tester.element(find.byType(LiquidGlassTabBar));
      showLiquidGlassSheet<void>(
        context: rootContext,
        initialDetent: LiquidGlassSheetDetent.large,
        builder: (_) => ListView(
          primary: true,
          children: const [Text('Root clamped sheet')],
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Root clamped sheet'), findsOneWidget);

      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      await tester.pump();
      tester.view.viewInsets = const FakeViewPadding(
        left: -2,
        top: -1,
        right: -3,
        bottom: -1.5,
      );
      await tester.pump();
      expect(
        MediaQuery.viewInsetsOf(
          tester.element(find.text('Root clamped sheet')),
        ),
        EdgeInsets.zero,
      );
      tester.view.viewInsets = FakeViewPadding.zero;
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.byType(ErrorWidget), findsNothing);
      expect(find.text('Root clamped sheet'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'nested production showAppSheet retains draft across negative viewInsets in dark mode',
    (tester) async {
      _phoneSize(tester);
      await tester.pumpWidget(
        MaterialApp(
          themeMode: ThemeMode.dark,
          darkTheme: ThemeData.dark(),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          builder: (context, child) => LiquidGlassTheme(child: child!),
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => showAppSheet<void>(
                  context,
                  title: 'Outer sheet',
                  builder: (outerContext) => AppSheetPage(
                    title: 'Outer sheet',
                    actions: [
                      LiquidGlassAction(
                        id: 'open-inner',
                        label: 'Open inner',
                        onPressed: () => inputDialog(
                          outerContext,
                          'Inner sheet',
                          const [InputField('draft', 'Draft', required: true)],
                        ),
                      ),
                    ],
                    children: const [Text('Outer body')],
                  ),
                ),
                child: const Text('Open outer'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open outer'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Open inner'));
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextFormField), 'Saved draft');
      await tester.pumpAndSettle();

      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      await tester.pump();
      tester.view.viewInsets = const FakeViewPadding(bottom: -1);
      await tester.pump();
      tester.view.viewInsets = FakeViewPadding.zero;
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.byType(ErrorWidget), findsNothing);
      expect(find.text('Saved draft'), findsOneWidget);
    },
  );
}
