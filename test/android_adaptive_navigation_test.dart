import 'dart:async';
import 'dart:ui' show DisplayFeature, DisplayFeatureState, DisplayFeatureType;

import 'package:agentkib_remote/account/account_repository.dart';
import 'package:agentkib_remote/conversations/conversation_screen.dart';
import 'package:agentkib_remote/core/config.dart';
import 'package:agentkib_remote/core/preferences.dart';
import 'package:agentkib_remote/core/providers.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:agentkib_remote/inbox/inbox_screen.dart';
import 'package:agentkib_remote/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/testing.dart';

import 'support/fakes.dart';
import 'support/primary_navigation.dart';

void main() {
  testWidgets(
    'Android rail and fold changes preserve the open conversation',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 840);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDisplayFeatures);
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      });

      final secrets = MemorySecrets();
      late FakeHostClient client;
      final host = HostRepository(
        secrets,
        clientFactory: (connection, _, _) =>
            client = FakeHostClient(connection),
      );
      await host.connect('https://example.test', name: 'Synthetic computer');
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            secretStoreProvider.overrideWithValue(secrets),
            hostProvider.overrideWith((_) => host),
            accountProvider.overrideWith(
              (_) => AccountRepository(
                config: AppConfig(
                  apiOrigin: Uri.https('api.example.test'),
                  accountOrigin: Uri.https('account.example.test'),
                  clientId: 'agentkib-remote-android',
                ),
                store: secrets,
                client: MockClient(
                  (_) async => throw StateError('Unexpected account request'),
                ),
              ),
            ),
            preferencesProvider.overrideWith(
              (_) => Preferences()
                ..locale = const Locale('en')
                ..reduceMotion = true,
            ),
          ],
          child: const AgentKibApp(),
        ),
      );
      await _pumpLayout(tester);
      final rail = find.byType(NavigationRail);
      final bottomBar = find.byType(LiquidGlassTabBar);
      expect(bottomBar, findsOneWidget);
      expect(rail, findsNothing);

      // Short Android windows still use their width class for navigation.
      tester.view.physicalSize = const Size(600, 320);
      await _pumpLayout(tester);
      expect(bottomBar, findsNothing);
      expect(rail, findsOneWidget);
      final router = GoRouter.of(tester.element(find.byType(InboxScreen)));
      await tester.tap(primaryNavigationIcon(Icons.chat_bubble_outline));
      await _pumpLayout(tester);
      expect(tester.widget<NavigationRail>(rail).selectedIndex, 1);
      await tester.tap(primaryNavigationIcon(Icons.home_outlined));
      await _pumpLayout(tester);
      expect(tester.widget<NavigationRail>(rail).selectedIndex, 0);
      expect(tester.takeException(), isNull);

      tester.view.physicalSize = const Size(650, 800);
      await _pumpLayout(tester);
      unawaited(router.push<void>('/conversation/session-test'));
      await _pumpLayout(tester);
      client.ready();
      await _pumpLayout(tester);
      final conversation = find.byType(ConversationScreen);
      final state = tester.state(conversation);
      final draft = find.descendant(
        of: conversation,
        matching: find.byType(TextField),
      );
      await tester.enterText(draft, 'Keep this draft');
      await _pumpLayout(tester);

      // Use an off-center hinge so a layout that guesses the midpoint fails.
      tester.view.physicalSize = const Size(850, 800);
      tester.view.displayFeatures = const [
        DisplayFeature(
          bounds: Rect.fromLTWH(355, 0, 22, 800),
          type: DisplayFeatureType.hinge,
          state: DisplayFeatureState.postureHalfOpened,
        ),
      ];
      await _pumpLayout(tester);
      final sidebar = find.byKey(const ValueKey('adaptive-sidebar'));
      expect(tester.getRect(sidebar).right, 355);
      expect(tester.getRect(conversation).left, 377);
      expect(tester.widget<NavigationRail>(rail).selectedIndex, 1);
      expect(tester.state(conversation), same(state));
      expect(
        tester.widget<TextField>(draft).controller!.text,
        'Keep this draft',
      );

      tester.view.displayFeatures = const [
        DisplayFeature(
          bounds: Rect.fromLTWH(0, 480, 850, 18),
          type: DisplayFeatureType.hinge,
          state: DisplayFeatureState.postureHalfOpened,
        ),
      ];
      await _pumpLayout(tester);
      expect(tester.getRect(conversation).bottom, lessThanOrEqualTo(480));
      expect(tester.getRect(sidebar).bottom, lessThanOrEqualTo(480));

      tester.view.resetDisplayFeatures();
      tester.view.physicalSize = const Size(390, 840);
      await _pumpLayout(tester);
      expect(rail, findsNothing);
      expect(tester.state(conversation), same(state));
      expect(
        tester.widget<TextField>(draft).controller!.text,
        'Keep this draft',
      );
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );
}

Future<void> _pumpLayout(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  await tester.pump();
}
