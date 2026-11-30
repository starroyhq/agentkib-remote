import 'package:agentkib_remote/account/about_screen.dart';
import 'package:agentkib_remote/core/diagnostics.dart';
import 'package:agentkib_remote/l10n/app_localizations.dart';
import 'package:agentkib_remote/ui/settings_row.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/ui_harness.dart';

Future<void> _pump(WidgetTester tester, {Locale locale = const Locale('en')}) {
  final log = AppDiagnostics(
    buildInfo: DiagnosticBuildInfo(appVersion: '0.3.0', buildNumber: '10'),
  );
  addTearDown(log.dispose);
  return tester.pumpWidget(
    ProviderScope(
      overrides: [diagnosticsProvider.overrideWithValue(log)],
      child: MaterialApp(
        locale: locale,
        supportedLocales: appLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: const AboutScreen(),
      ),
    ),
  );
}

void main() {
  setUp(() {
    // Synthetic licences instead of the test bundle's notices.
    LicenseRegistry.reset();
    LicenseRegistry.addLicense(
      () => Stream.fromIterable(const [
        LicenseEntryWithLineBreaks(
          ['synthetic_package'],
          'MIT License\n\nSynthetic licence first paragraph\n\nSynthetic second paragraph',
        ),
        LicenseEntryWithLineBreaks([
          'synthetic_package',
          'another_package',
        ], 'Shared synthetic licence'),
        LicenseEntryWithLineBreaks(['AgentKib agent icons'], 'Icon licence'),
        LicenseEntryWithLineBreaks([
          'flutter_adaptive_liquid_glass',
        ], 'MIT License\n\nSynthetic MIT notice'),
      ]),
    );
  });
  tearDown(LicenseRegistry.reset);

  testWidgets('licences keep their shape while they load', (tester) async {
    await _pump(tester);
    expect(
      find.byKey(const ValueKey('about-licenses-loading')),
      findsOneWidget,
    );
    expect(find.byType(CircularProgressIndicator), findsNothing);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('about-licenses-loading')), findsNothing);
    expect(find.byKey(const ValueKey('about-licenses')), findsOneWidget);
  });

  testWidgets('about lists licences by package and opens the full text', (
    tester,
  ) async {
    await _pump(tester);
    await tester.pumpAndSettle();
    expect(find.text('0.3.0 (10)'), findsOneWidget);
    // The app's own entries come first, then the packages by name.
    expect(
      [
        for (final row in tester.widgetList<SettingsRow>(
          find.byType(SettingsRow),
        ))
          row.label,
      ],
      [
        'AgentKib agent icons',
        'flutter_adaptive_liquid_glass',
        'another_package',
        'synthetic_package',
      ],
    );
    expect(find.text('MIT'), findsOneWidget);
    expect(find.text('2 licenses'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('license:synthetic_package')));
    await tester.pumpAndSettle();
    expect(find.byType(LicenseTextScreen), findsOneWidget);
    expect(find.text('synthetic_package'), findsOneWidget);
    for (final paragraph in [
      'Synthetic licence first paragraph',
      'Synthetic second paragraph',
      'Shared synthetic licence',
    ]) {
      expect(find.text(paragraph), findsOneWidget);
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('a declared licence identifier leads to the complete notice', (
    tester,
  ) async {
    await _pump(tester);
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('license:flutter_adaptive_liquid_glass')),
    );
    await tester.pumpAndSettle();
    expect(find.text('MIT'), findsOneWidget);
    expect(find.text('MIT License'), findsOneWidget);
    expect(find.text('Synthetic MIT notice'), findsOneWidget);
  });

  for (final locale in appLocales) {
    testWidgets('about is localized for $locale', (tester) async {
      await _pump(tester, locale: locale);
      await tester.pumpAndSettle();
      final material = MaterialLocalizations.of(
        tester.element(find.byType(AboutScreen)),
      );
      expect(
        find.text(lookupAppLocalizations(locale).aboutLicenses),
        findsOneWidget,
      );
      expect(find.text(material.licensesPageTitle), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}
