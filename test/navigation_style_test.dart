import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/conversations/catalog_screen.dart';
import 'package:agentkib_remote/core/preferences.dart';
import 'package:agentkib_remote/core/providers.dart';
import 'package:agentkib_remote/inbox/inbox_screen.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:agentkib_remote/main.dart';
import 'package:agentkib_remote/ui/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';

import 'support/fakes.dart';
import 'package:agentkib_remote/ui/sheets.dart';

class _CatalogClient extends FakeHostClient {
  _CatalogClient(super.connection);
  @override
  Future<ManagedOptions> managedOptions({String agent = 'codex'}) async =>
      ManagedOptions.fromJson({
        'available': true,
        'workspaces': [
          {'id': 'workspace-test', 'name': 'AgentKib'},
        ],
        'models': [],
        'permissionModes': [],
      });
  @override
  Future<ConversationCatalog> catalog() async => ConversationCatalog.fromJson({
    'sessions': [
      {
        ...testSession().json,
        'id': 'one',
        'title': 'Build a quieter mobile interface',
      },
      {
        ...testSession().json,
        'id': 'two',
        'title': 'Review the connection flow',
      },
      {
        ...testSession().json,
        'id': 'three',
        'title': 'Archived notes',
        'archived': true,
      },
    ],
    'workspaces': [
      {'id': 'workspace-test', 'name': 'AgentKib'},
    ],
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final mode in [ThemeMode.light, ThemeMode.dark]) {
    testWidgets('${mode.name} navigation is neutral, compact and searchable', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final secrets = MemorySecrets();
      final host = HostRepository(
        secrets,
        clientFactory: (connection, _, _) => _CatalogClient(connection),
      );
      await host.connect('https://synthetic.example.test', name: 'Studio Mac');
      final prefs = Preferences()
        ..theme = mode
        ..locale = const Locale('en')
        ..reduceTransparency = true;
      final boundaryKey = GlobalKey();
      await tester.pumpWidget(
        RepaintBoundary(
          key: boundaryKey,
          child: ProviderScope(
            overrides: [
              secretStoreProvider.overrideWithValue(secrets),
              hostProvider.overrideWith((ref) => host),
              preferencesProvider.overrideWith((ref) => prefs),
            ],
            child: const AgentKibApp(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final computers = find.byType(InboxScreen);
      final theme = Theme.of(tester.element(computers));
      expect(
        theme.scaffoldBackgroundColor,
        mode == ThemeMode.dark
            ? AppColors.dark.background
            : AppColors.light.background,
      );
      for (final color in [
        theme.colorScheme.primary,
        theme.colorScheme.secondaryContainer,
        theme.colorScheme.surfaceContainer,
        theme.colorScheme.outlineVariant,
      ]) {
        // The frame stays grey. The redesign's greys lean slightly cool, as
        // the system greys do; an accent hue would differ far more.
        final channels = [color.r, color.g, color.b];
        expect(
          channels.reduce(math.max) - channels.reduce(math.min),
          lessThanOrEqualTo(6 / 255),
        );
      }
      expect(
        find.descendant(of: computers, matching: find.byType(Card)),
        findsNothing,
      );
      expect(
        find.descendant(
          of: find.byType(LiquidGlassTabBar),
          matching: find.byIcon(Icons.search),
        ),
        findsOneWidget,
      );
      await tester.tap(
        find.descendant(
          of: find.byType(LiquidGlassTabBar),
          matching: find.text('Conversations'),
        ),
      );
      await tester.pumpAndSettle();
      final catalog = find.byType(CatalogScreen);
      expect(find.text('Studio Mac'), findsOneWidget);
      expect(
        find.descendant(of: catalog, matching: find.byType(Card)),
        findsNothing,
      );
      expect(find.byKey(const ValueKey('catalog-files')), findsOneWidget);
      expect(find.text('Build a quieter mobile interface'), findsOneWidget);
      expect(find.text('Archived notes'), findsNothing);
      expect(
        tester.getSize(find.byKey(const ValueKey('catalog-search'))),
        const Size(48, 48),
      );
      expect(
        tester.getSize(find.byKey(const ValueKey('catalog-create'))),
        const Size(48, 48),
      );
      expect(tester.takeException(), isNull);

      // Optional, entirely synthetic layout snapshots for visual inspection.
      if (const bool.fromEnvironment('AGENTKIB_QA_IMAGES')) {
        await tester.runAsync(() async {
          final boundary =
              boundaryKey.currentContext!.findRenderObject()!
                  as RenderRepaintBoundary;
          final image = await boundary.toImage(pixelRatio: 2);
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          await Directory('build/qa').create(recursive: true);
          await File(
            'build/qa/catalog-${mode.name}.png',
          ).writeAsBytes(bytes!.buffer.asUint8List());
          image.dispose();
        });
      }

      await tester.tap(find.byKey(const ValueKey('catalog-search')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('catalog-query')),
        'quieter',
      );
      await tester.pumpAndSettle();
      expect(find.text('Review the connection flow'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('catalog-search')));
      await tester.pumpAndSettle();
      expect(find.text('Review the connection flow'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('catalog-filters')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.byType(LiquidGlassSegmentedControl<String>),
          matching: find.text('Archived'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Archived notes'), findsOneWidget);
      expect(find.text('Build a quieter mobile interface'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('catalog-create')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Codex'));
      await tester.pump();
      // The creation workflow keeps an indeterminate progress indicator behind
      // the dialog; settling all animation frames cannot finish while it is open.
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.byType(AppSheetPage), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(AppSheetPage),
          matching: find.byType(TextField),
        ),
        findsNothing,
      );
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets(
    'compact catalog controls remain usable at narrow width and large text',
    (tester) async {
      tester.view.physicalSize = const Size(320, 720);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 1.8;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final secrets = MemorySecrets();
      final host = HostRepository(
        secrets,
        clientFactory: (connection, _, _) => _CatalogClient(connection),
      );
      await host.connect(
        'https://synthetic.example.test',
        name: 'Long computer name that must not overlap actions',
      );
      final prefs = Preferences()
        ..locale = const Locale('ja')
        ..reduceTransparency = true;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            secretStoreProvider.overrideWithValue(secrets),
            hostProvider.overrideWith((ref) => host),
            preferencesProvider.overrideWith((ref) => prefs),
          ],
          child: const AgentKibApp(),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.byType(LiquidGlassTabBar),
          matching: find.text('会話'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(LiquidGlassTabBar), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.tap(find.byKey(const ValueKey('catalog-filters')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
