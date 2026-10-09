import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kib_glass/kib_glass.dart';
import 'package:kib_glass/src/native_tab_item.dart';

void main() {
  test(
    'iOS 26 tab bar keeps native UIKit under every rendering and accessibility preference',
    () {
      for (final mode in KibGlassMode.values) {
        expect(
          KibGlassThemeData(
            mode: mode,
            reduceTransparency: true,
            reduceMotion: true,
          ).resolveTabBar(nativeAvailable: true),
          KibGlassMode.native,
        );
        expect(
          KibGlassThemeData(mode: mode).resolveTabBar(nativeAvailable: false),
          isNot(KibGlassMode.native),
        );
      }
    },
  );
  test(
    'native selected tab keeps SF Symbol sizing even with a Flutter selected icon',
    () {
      final item = nativeTabItem(
        label: 'Computer',
        icon: Icons.computer_outlined,
        selectedIcon: Icons.computer,
        sfSymbol: 'desktopcomputer',
      );
      expect(item.icon.sfSymbolName, 'desktopcomputer');
      expect(item.selectedIcon?.sfSymbolName, 'desktopcomputer');
      expect(item.selectedIcon?.iconDataValue, isNull);
      final fallback = nativeTabItem(
        label: 'Computer',
        icon: Icons.computer_outlined,
        selectedIcon: Icons.computer,
      );
      expect(fallback.selectedIcon?.iconDataValue, Icons.computer);
    },
  );
  group('rendering policy', () {
    test('auto and native never select unavailable native views', () {
      for (final mode in [KibGlassMode.auto, KibGlassMode.native]) {
        final theme = KibGlassThemeData(mode: mode);
        expect(theme.resolve(nativeAvailable: false), KibGlassMode.fallback);
        expect(theme.resolve(nativeAvailable: true), KibGlassMode.native);
      }
    });

    test('fallback can be forced on native devices', () {
      expect(
        const KibGlassThemeData(
          mode: KibGlassMode.fallback,
        ).resolve(nativeAvailable: true),
        KibGlassMode.fallback,
      );
    });

    test('accessibility takes precedence over every render mode', () {
      for (final mode in KibGlassMode.values) {
        expect(
          KibGlassThemeData(
            mode: mode,
            reduceTransparency: true,
          ).resolve(nativeAvailable: true),
          KibGlassMode.opaque,
        );
        expect(
          KibGlassThemeData(
            mode: mode,
            reduceMotion: true,
          ).resolve(nativeAvailable: true),
          KibGlassMode.opaque,
        );
        expect(
          KibGlassThemeData(
            mode: mode,
          ).resolve(nativeAvailable: true, highContrast: true),
          KibGlassMode.opaque,
        );
        expect(
          KibGlassThemeData(
            mode: mode,
          ).resolve(nativeAvailable: true, disableAnimations: true),
          KibGlassMode.opaque,
        );
      }
    });
  });

  testWidgets(
    'surface keeps editable child and native mode degrades on test host',
    (tester) async {
      await tester.pumpWidget(
        _host(
          const KibGlassSurface(child: TextField()),
          mode: KibGlassMode.native,
        ),
      );
      await tester.enterText(find.byType(TextField), '你好 Flutter');
      expect(find.text('你好 Flutter'), findsOneWidget);
      expect(find.byType(UiKitView), findsNothing);
      expect(find.byType(BackdropFilter), findsOneWidget);
    },
  );

  testWidgets('opaque and accessibility modes never allocate a blur layer', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(
        const KibGlassSurface(child: Text('Visible')),
        mode: KibGlassMode.opaque,
      ),
    );
    expect(find.byType(BackdropFilter), findsNothing);
    await tester.pumpWidget(
      _host(const KibGlassSurface(child: Text('Visible')), highContrast: true),
    );
    expect(find.byType(BackdropFilter), findsNothing);
  });

  testWidgets(
    'button only invokes enabled actions and loading prevents duplicate input',
    (tester) async {
      var calls = 0;
      await tester.pumpWidget(
        _host(KibGlassButton(label: 'Send', onPressed: () => calls++)),
      );
      await tester.tap(find.text('Send'));
      expect(calls, 1);
      await tester.pumpWidget(
        _host(
          KibGlassButton(
            label: 'Send',
            loading: true,
            onPressed: () => calls++,
          ),
        ),
      );
      await tester.tap(find.byType(KibGlassButton));
      expect(calls, 1);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
    },
  );

  testWidgets(
    'tab selection is controlled and programmatic updates do not echo',
    (tester) async {
      final selections = <int>[];
      const items = [
        KibGlassTabItem(label: 'Computers', icon: Icons.computer),
        KibGlassTabItem(label: 'Sessions', icon: Icons.chat),
        KibGlassTabItem(label: 'Account', icon: Icons.person),
      ];
      await tester.pumpWidget(
        _host(
          KibGlassTabBar(
            items: items,
            selectedIndex: 0,
            onSelected: selections.add,
          ),
        ),
      );
      expect(selections, isEmpty);
      await tester.tap(find.text('Sessions'));
      expect(selections, [1]);
      await tester.pumpWidget(
        _host(
          KibGlassTabBar(
            items: items,
            selectedIndex: 2,
            onSelected: selections.add,
          ),
        ),
      );
      expect(selections, [1]);
    },
  );

  testWidgets(
    'segment maps labels to domain values and respects disabled state',
    (tester) async {
      final changes = <int>[];
      final segments = [
        const KibGlassSegment(value: 10, label: 'All'),
        const KibGlassSegment(value: 20, label: 'Running'),
      ];
      await tester.pumpWidget(
        _host(
          KibGlassSegmentedControl(
            segments: segments,
            selected: 10,
            onChanged: changes.add,
          ),
        ),
      );
      await tester.tap(find.text('Running'));
      expect(changes, [20]);
      await tester.pumpWidget(
        _host(
          KibGlassSegmentedControl(
            segments: segments,
            selected: 20,
            onChanged: null,
          ),
        ),
      );
      await tester.tap(find.text('All'));
      expect(changes, [20]);
    },
  );

  testWidgets('navigation action remains reachable with disabled sibling', (
    tester,
  ) async {
    var called = false;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          appBar: KibGlassNavigationBar(
            title: 'Sessions',
            actions: [
              KibGlassAction(
                id: 'search',
                label: 'Search',
                icon: Icons.search,
                onPressed: () => called = true,
              ),
              const KibGlassAction(id: 'add', label: 'Add', icon: Icons.add),
            ],
          ),
        ),
      ),
    );
    await tester.tap(find.byIcon(Icons.search));
    expect(called, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('large text fits narrow tabs without losing labels', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(
        SizedBox(
          width: 320,
          child: KibGlassTabBar(
            items: const [
              KibGlassTabItem(label: 'Computers', icon: Icons.computer),
              KibGlassTabItem(label: 'Sessions', icon: Icons.chat),
              KibGlassTabItem(label: 'Account', icon: Icons.person),
            ],
            selectedIndex: 0,
            onSelected: (_) {},
          ),
        ),
        textScale: 2,
      ),
    );
    expect(find.text('Computers'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('observer safely handles dialogs on fallback platforms', (
    tester,
  ) async {
    final observer = KibGlassNavigatorObserver();
    addTearDown(observer.dispose);
    await tester.pumpWidget(
      MaterialApp(
        navigatorObservers: [observer],
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => showDialog<void>(
                context: context,
                builder: (context) => AlertDialog(
                  title: const Text('Popup'),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(context),
                      child: const Text('Close'),
                    ),
                  ],
                ),
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(find.text('Popup'), findsOneWidget);
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}

Widget _host(
  Widget child, {
  KibGlassMode mode = KibGlassMode.fallback,
  bool highContrast = false,
  double textScale = 1,
}) => MaterialApp(
  home: MediaQuery(
    data: MediaQueryData(
      highContrast: highContrast,
      textScaler: TextScaler.linear(textScale),
    ),
    child: KibGlassTheme(
      data: KibGlassThemeData(mode: mode),
      child: Scaffold(body: Center(child: child)),
    ),
  ),
);
