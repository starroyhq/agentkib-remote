import 'package:agentkib_remote/account/account_repository.dart';
import 'package:agentkib_remote/account/account_screen.dart';
import 'package:agentkib_remote/conversations/catalog_screen.dart';
import 'package:agentkib_remote/core/config.dart';
import 'package:agentkib_remote/core/preferences.dart';
import 'package:agentkib_remote/core/providers.dart';
import 'package:agentkib_remote/files/files_screen.dart';
import 'package:agentkib_remote/hosts/computers_screen.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:agentkib_remote/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/testing.dart';

import 'support/fakes.dart';

const _selectComputer = 'Choose a computer to view conversations.';
const _firstComputer = 'Connect your first computer';
const _login = 'Sign in / Create account';

Future<GoRouter> _mount(WidgetTester tester, ThemeMode mode) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  // Dispose the actual router and all overridden providers even after a failed
  // frame assertion, so pending route animations cannot leak into another test.
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  final secrets = MemorySecrets();
  final account = AccountRepository(
    config: AppConfig(
      apiOrigin: Uri.parse('https://api.example.test'),
      accountOrigin: Uri.parse('https://account.example.test'),
      clientId: 'agentkib-remote-ios',
    ),
    store: secrets,
    client: MockClient((_) async => throw StateError('Unexpected request')),
  );
  final host = HostRepository(secrets);
  final preferences = Preferences()
    ..locale = const Locale('en')
    ..theme = mode;
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        accountProvider.overrideWith((_) => account),
        hostProvider.overrideWith((_) => host),
        preferencesProvider.overrideWith((_) => preferences),
        secretStoreProvider.overrideWithValue(secrets),
      ],
      child: const AgentKibApp(),
    ),
  );
  await tester.pumpAndSettle();
  expect(account.profile, isNull);
  expect(host.access, isNull);
  expect(preferences.reduceMotion, isFalse);
  return GoRouter.of(tester.element(find.byType(ComputersScreen)));
}

Future<void> _tapTab(WidgetTester tester, String label) => tester.tap(
  find.descendant(
    of: find.byType(LiquidGlassTabBar),
    matching: find.text(label),
  ),
);

void _expectOnlyTab(WidgetTester tester, int selected) {
  const screens = [ComputersScreen, CatalogScreen, AccountScreen];
  const markers = [_firstComputer, _selectComputer, _login];
  for (var index = 0; index < screens.length; index++) {
    // Default finders skip Offstage. A retained page is allowed only if it is
    // actually offstage, never merely behind a transparent incoming route.
    expect(
      find.byType(screens[index]),
      index == selected ? findsOneWidget : findsNothing,
      reason: '${screens[index]} must not remain onstage after a tab change',
    );
    expect(
      find.text(markers[index]),
      index == selected ? findsOneWidget : findsNothing,
    );
  }
  expect(
    find.byWidgetPredicate(
      (widget) => widget is LiquidGlassButton && widget.label == 'Computers',
    ),
    selected == 1 ? findsOneWidget : findsNothing,
    reason: 'The old unpaired catalog action must leave with its Flutter text',
  );
  expect(
    tester
        .widget<LiquidGlassTabBar>(find.byType(LiquidGlassTabBar))
        .selectedIndex,
    selected,
  );
  expect(tester.takeException(), isNull);
}

void main() {
  for (final mode in [ThemeMode.light, ThemeMode.dark]) {
    testWidgets(
      '${mode.name} unpaired tabs replace old content on the first frame',
      (tester) async {
        final router = await _mount(tester, mode);
        // Establish the reported starting state once. No settling is allowed
        // inside the subsequent rapid tab-switch sequence.
        await _tapTab(tester, 'Conversations');
        await tester.pumpAndSettle();
        _expectOnlyTab(tester, 1);

        for (final destination in [0, 1, 2, 1, 0, 2, 0]) {
          await _tapTab(
            tester,
            const ['Computers', 'Conversations', 'Account'][destination],
          );
          await tester.pump();
          // GoRouter resolves its new page list asynchronously. Flush that
          // build without advancing the animation clock: this is still the
          // first transition frame, not a settled route.
          await tester.pump();
          expect(
            router.routeInformationProvider.value.uri.path,
            const ['/computers', '/sessions', '/account'][destination],
          );
          _expectOnlyTab(tester, destination);
          await tester.pump(const Duration(milliseconds: 120));
          _expectOnlyTab(tester, destination);
        }
      },
      variant: TargetPlatformVariant({
        TargetPlatform.iOS,
        TargetPlatform.android,
      }),
    );

    testWidgets(
      '${mode.name} detail routes retain their iOS push and return animation',
      (tester) async {
        final router = await _mount(tester, mode);
        final completion = router.push<void>('/files');
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        final enteringX = tester.getTopLeft(find.byType(FilesScreen)).dx;
        expect(enteringX, greaterThan(0));
        expect(enteringX, lessThan(390));
        await tester.pumpAndSettle();
        expect(tester.getTopLeft(find.byType(FilesScreen)).dx, closeTo(0, .01));

        router.pop();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        final leavingX = tester.getTopLeft(find.byType(FilesScreen)).dx;
        expect(leavingX, greaterThan(0));
        expect(leavingX, lessThan(390));
        await tester.pumpAndSettle();
        await completion;
        expect(find.byType(FilesScreen), findsNothing);
        _expectOnlyTab(tester, 0);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    );
  }
}
