import 'dart:async';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/account/account_repository.dart';
import 'package:agentkib_remote/conversations/conversation_screen.dart';
import 'package:agentkib_remote/core/config.dart';
import 'package:agentkib_remote/core/preferences.dart';
import 'package:agentkib_remote/core/providers.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:agentkib_remote/inbox/inbox_screen.dart';
import 'package:agentkib_remote/main.dart';
import 'package:agentkib_remote/ui/common.dart';
import 'package:agentkib_remote/ui/sheets.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/testing.dart';

import 'support/fakes.dart';

const _geometryChannelName = 'flutter_adaptive_liquid_glass/window-geometry';
const _geometryChannel = MethodChannel(_geometryChannelName);
const _codec = StandardMethodCodec();
final _ios = TargetPlatformVariant.only(TargetPlatform.iOS);

const _duoClosedSize = Size(466, 678);
const _duoLandscapeSize = Size(951, 669);
const _duoPortraitSize = Size(669, 951);

Map<String, Object?> _region(
  Rect bounds,
  String kind, {
  required bool active,
  String? posture,
}) => {
  'kind': kind,
  'x': bounds.left,
  'y': bounds.top,
  'width': bounds.width,
  'height': bounds.height,
  'active': active,
  'posture': ?posture,
};

Map<String, Object?> _duoClosedSnapshot({String edge = 'trailing'}) => {
  'width': _duoClosedSize.width,
  'height': _duoClosedSize.height,
  'horizontalSizeClass': 'compact',
  'verticalSizeClass': 'regular',
  'verticalBarEdge': edge,
  'reservedRegions': [
    _region(
      edge == 'trailing'
          ? const Rect.fromLTWH(386, 12, 80, 84)
          : const Rect.fromLTWH(0, 12, 80, 84),
      'occlusion',
      active: true,
    ),
    _region(
      edge == 'trailing'
          ? const Rect.fromLTWH(386, 100, 80, 68)
          : const Rect.fromLTWH(0, 100, 80, 68),
      'occlusion',
      active: true,
    ),
  ],
};

Map<String, Object?> _duoInnerLandscapeFlatSnapshot({
  String edge = 'trailing',
}) => {
  'width': _duoLandscapeSize.width,
  'height': _duoLandscapeSize.height,
  'horizontalSizeClass': 'regular',
  'verticalSizeClass': 'regular',
  'verticalBarEdge': edge,
  'reservedRegions': [
    _region(
      const Rect.fromLTWH(455.5, 0, 40, 669),
      'division',
      active: false,
      posture: 'flat',
    ),
    _region(
      edge == 'trailing'
          ? const Rect.fromLTWH(875, 12, 76, 92)
          : const Rect.fromLTWH(0, 12, 76, 92),
      'occlusion',
      active: true,
    ),
  ],
};

Map<String, Object?> _duoInnerPortraitFlatSnapshot() => {
  'width': _duoPortraitSize.width,
  'height': _duoPortraitSize.height,
  'horizontalSizeClass': 'regular',
  'verticalSizeClass': 'regular',
  'reservedRegions': [
    _region(
      const Rect.fromLTWH(0, 455.5, 669, 40),
      'division',
      active: false,
      posture: 'flat',
    ),
  ],
};

Map<String, Object?> _duoHalfOpenLandscapeSnapshot({
  Rect fold = const Rect.fromLTWH(455.5, 0, 40, 669),
  String edge = 'trailing',
}) => {
  'width': _duoLandscapeSize.width,
  'height': _duoLandscapeSize.height,
  'horizontalSizeClass': 'regular',
  'verticalSizeClass': 'regular',
  'verticalBarEdge': edge,
  'reservedRegions': [
    _region(fold, 'division', active: true, posture: 'halfOpened'),
    _region(
      edge == 'trailing'
          ? const Rect.fromLTWH(875, 12, 76, 92)
          : const Rect.fromLTWH(0, 12, 76, 92),
      'occlusion',
      active: true,
    ),
  ],
};

Map<String, Object?> _duoHalfOpenPortraitSnapshot({
  Rect fold = const Rect.fromLTWH(0, 455.5, 669, 40),
}) => {
  'width': _duoPortraitSize.width,
  'height': _duoPortraitSize.height,
  'horizontalSizeClass': 'regular',
  'verticalSizeClass': 'regular',
  'reservedRegions': [
    _region(fold, 'division', active: true, posture: 'halfOpened'),
  ],
};

Future<void> _pumpLayout(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  await tester.pump();
}

void _mockGeometryChannel(WidgetTester tester) {
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    _geometryChannel,
    (_) async => null,
  );
  addTearDown(() {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      _geometryChannel,
      null,
    );
  });
}

Future<void> _emitGeometry(
  WidgetTester tester,
  Size size,
  Map<String, Object?> snapshot,
) async {
  tester.view.physicalSize = size;
  await tester.pump();
  await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
    _geometryChannelName,
    _codec.encodeSuccessEnvelope(snapshot),
    (_) {},
  );
  await _pumpLayout(tester);
}

Future<({HostRepository host, FakeHostClient client})> _pumpApp(
  WidgetTester tester, {
  required Size initialSize,
  bool readOnlyFiles = false,
  bool manageAllowed = true,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = initialSize;
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetViewInsets);
  addTearDown(tester.view.resetDisplayFeatures);
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  final secrets = MemorySecrets();
  late FakeHostClient client;
  final host = HostRepository(
    secrets,
    clientFactory: (connection, _, _) {
      final base = approvedAccess();
      client = FakeHostClient(connection)
        ..identity = Access.fromJson({
          ...base.json,
          'device': {
            ...base.device!.json,
            'files': !readOnlyFiles,
            'manage': manageAllowed,
          },
        })
        ..page = ConversationEventPage.fromJson({
          'events': [
            for (var index = 0; index < 60; index++)
              {
                'id': 'message-$index',
                'kind': index.isEven ? 'user-message' : 'agent-message',
                'content': 'Duo synthetic message $index',
              },
          ],
          'next_cursor': null,
        });
      return client;
    },
  );
  await host.connect('https://example.test', name: 'MacBook Pro');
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
              clientId: 'agentkib-remote-ios',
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
            ..reduceMotion = true
            ..reduceTransparency = true,
        ),
      ],
      child: const AgentKibApp(),
    ),
  );
  await _pumpLayout(tester);
  return (host: host, client: client);
}

void main() {
  testWidgets(
    '17.1 Duo outer screen merges actions, tabs, and search into the safe-area rail',
    (tester) async {
      _mockGeometryChannel(tester);
      await _pumpApp(tester, initialSize: _duoClosedSize);
      await _emitGeometry(tester, _duoClosedSize, _duoClosedSnapshot());

      final rail = find.byKey(const ValueKey('duo-vertical-rail'));
      final inbox = find.byType(InboxScreen);
      final verticalTabs = find.byKey(const ValueKey('duo-vertical-tab-bar'));
      final verticalSearch = find.byKey(const ValueKey('duo-vertical-search'));
      final createButton = find.byKey(const ValueKey('home-create'));

      expect(rail, findsOneWidget);
      expect(find.byType(LiquidGlassTabBar), findsNothing);
      expect(verticalTabs, findsOneWidget);
      expect(verticalSearch, findsOneWidget);
      expect(createButton, findsOneWidget);

      final railRect = tester.getRect(rail);
      final inboxRect = tester.getRect(inbox);
      final createRect = tester.getRect(createButton);
      final tabsRect = tester.getRect(verticalTabs);
      final searchRect = tester.getRect(verticalSearch);

      // Rail sits at trailing edge (80pt wide to clear the two occlusions).
      expect(railRect.right, _duoClosedSize.width);
      expect(railRect.width, greaterThanOrEqualTo(80));
      // Content stays outside the vertical rail.
      expect(inboxRect.right, lessThanOrEqualTo(railRect.left));
      // Actions sit strictly below the active occlusions (bottom = 168 + 8 = 176).
      expect(createRect.top, greaterThanOrEqualTo(176));
      expect(createRect.left, greaterThanOrEqualTo(railRect.left));
      // Tabs sit at the bottom of the rail, with search below them.
      expect(searchRect.top, greaterThan(tabsRect.bottom));
      // Home create is NOT duplicated inside the detail title row.
      expect(
        find.descendant(of: inbox, matching: createButton),
        findsNothing,
      );

      // Icon-only buttons expose tooltips for accessibility.
      expect(
        find.descendant(of: rail, matching: find.byType(Tooltip)),
        findsAtLeastNWidgets(5),
      );

      // Switch to Conversations tab via vertical rail; rail actions update.
      await tester.tap(
        find.descendant(
          of: verticalTabs,
          matching: find.byIcon(Icons.chat_bubble_outline),
        ),
      );
      await _pumpLayout(tester);
      expect(
        find.descendant(
          of: rail,
          matching: find.byKey(const ValueKey('catalog-create')),
        ),
        findsOneWidget,
      );

      // Rotating 180 degrees moves the vertical rail to the leading (left) edge.
      await _emitGeometry(
        tester,
        _duoClosedSize,
        _duoClosedSnapshot(edge: 'leading'),
      );
      final leadingRailRect = tester.getRect(rail);
      final shiftedCatalogRect = tester.getRect(find.byType(RefreshIndicator));
      expect(leadingRailRect.left, 0);
      expect(
        shiftedCatalogRect.left,
        greaterThanOrEqualTo(leadingRailRect.right),
      );
      expect(tester.takeException(), isNull);
    },
    variant: _ios,
  );

  testWidgets(
    '17.1 compact size class keeps narrow windows compact and unavailable actions stay visible disabled',
    (tester) async {
      _mockGeometryChannel(tester);
      await _pumpApp(
        tester,
        initialSize: const Size(620, 680),
        manageAllowed: false,
      );
      // Even though 620x680 exceeds 600x640, UIKit compact size class forces compact.
      await _emitGeometry(tester, const Size(620, 680), {
        'width': 620.0,
        'height': 680.0,
        'horizontalSizeClass': 'compact',
        'verticalSizeClass': 'regular',
        'verticalBarEdge': 'trailing',
        'reservedRegions': [
          _region(const Rect.fromLTWH(540, 12, 80, 120), 'occlusion', active: true),
        ],
      });

      expect(find.byKey(const ValueKey('adaptive-sidebar')), findsNothing);
      expect(find.byKey(const ValueKey('duo-vertical-tab-bar')), findsOneWidget);
      // Disabled create button stays present (grayed out, not hidden).
      final create = find.byKey(const ValueKey('home-create'));
      expect(create, findsOneWidget);
      expect(tester.widget<InkWell>(create).onTap, isNull);
      expect(tester.takeException(), isNull);
    },
    variant: _ios,
  );

  testWidgets(
    '17.2-17.5 Duo postures keep conversation, draft, and scroll while relocating overlays and modals',
    (tester) async {
      _mockGeometryChannel(tester);
      final env = await _pumpApp(tester, initialSize: _duoClosedSize);
      await _emitGeometry(tester, _duoClosedSize, _duoClosedSnapshot());

      final router = GoRouter.of(tester.element(find.byType(InboxScreen)));
      unawaited(router.push<void>('/conversation/session-test'));
      await _pumpLayout(tester);
      env.client.ready();
      await _pumpLayout(tester);

      final conversation = find.byType(ConversationScreen);
      final composer = find.descendant(
        of: conversation,
        matching: find.byType(TextField),
      );
      final editor = find.descendant(
        of: composer,
        matching: find.byType(EditableText),
      );
      final transcript = find.descendant(
        of: conversation,
        matching: find.byWidgetPredicate(
          (widget) => widget is ListView && widget.controller != null,
        ),
      );
      final rail = find.byKey(const ValueKey('duo-vertical-rail'));
      final sidebar = find.byKey(const ValueKey('adaptive-sidebar'));
      final overlayCard = find.byKey(const ValueKey('duo-overlay-sidebar'));
      final dismissSidebar = find.byKey(const ValueKey('sidebar-dismiss'));
      final backInRail = find.descendant(
        of: rail,
        matching: find.byKey(const ValueKey('page-back')),
      );
      final filesInRail = find.descendant(
        of: rail,
        matching: find.byKey(const ValueKey('conversation-files')),
      );
      final moreInRail = find.descendant(
        of: rail,
        matching: find.byIcon(Icons.more_horiz),
      );
      final titleMenu = find.byKey(const ValueKey('conversation-controls'));
      final titleChevron = find.descendant(
        of: titleMenu,
        matching: find.byIcon(Icons.keyboard_arrow_down),
      );

      // 17.2 Duo outer screen · conversation (U37 title menu + Files in rail, no More button)
      expect(rail, findsOneWidget);
      expect(sidebar, findsNothing);
      expect(backInRail, findsOneWidget);
      expect(filesInRail, findsOneWidget);
      expect(moreInRail, findsNothing);
      expect(titleMenu, findsOneWidget);
      expect(titleChevron, findsOneWidget);
      expect(tester.getRect(backInRail).top, greaterThanOrEqualTo(176));
      expect(
        tester.getRect(conversation).right,
        lessThanOrEqualTo(tester.getRect(rail).left),
      );

      const draft = 'Keep this draft across all Duo postures';
      await tester.enterText(composer, draft);
      await _pumpLayout(tester);
      final screenState = tester.state(conversation);
      final editable = tester.widget<EditableText>(editor);
      final position = tester.widget<ListView>(transcript).controller!.position;
      expect(position.maxScrollExtent, greaterThan(300));
      position.jumpTo(150);
      await _pumpLayout(tester);
      final route = ModalRoute.of(tester.element(conversation));
      final uri = GoRouterState.of(tester.element(conversation)).uri;
      final reads = env.client.eventReads;

      void expectStatePreserved() {
        expect(ModalRoute.of(tester.element(conversation)), same(route));
        expect(GoRouterState.of(tester.element(conversation)).uri, uri);
        expect(tester.state(conversation), same(screenState));
        final currentEditor = tester.widget<EditableText>(editor);
        expect(currentEditor.controller, same(editable.controller));
        expect(currentEditor.controller.text, draft);
        expect(currentEditor.focusNode, same(editable.focusNode));
        expect(
          tester.widget<ListView>(transcript).controller!.position,
          same(position),
        );
        expect(position.pixels, closeTo(150, 1));
        expect(env.client.eventReads, reads);
        expect(env.client.sends, 0);
        expect(tester.takeException(), isNull);
      }

      // 17.3 Duo inner landscape flat: 300pt docked sidebar + conversation + vertical rail
      await _emitGeometry(
        tester,
        _duoLandscapeSize,
        _duoInnerLandscapeFlatSnapshot(),
      );
      expectStatePreserved();
      expect(sidebar, findsOneWidget);
      expect(overlayCard, findsNothing);
      expect(tester.getRect(sidebar).width, closeTo(300, 0.5));
      expect(tester.getRect(conversation).left, closeTo(300, 0.5));
      expect(
        tester.getRect(conversation).right,
        lessThanOrEqualTo(tester.getRect(rail).left),
      );
      expect(backInRail, findsNothing);
      expect(filesInRail, findsOneWidget);
      expect(moreInRail, findsNothing);
      expect(titleMenu, findsOneWidget);
      expect(titleChevron, findsOneWidget);

      // 17.4 Duo inner portrait: sidebar hidden by default, opens as floating rounded overlay
      await _emitGeometry(
        tester,
        _duoPortraitSize,
        _duoInnerPortraitFlatSnapshot(),
      );
      expectStatePreserved();
      expect(rail, findsNothing);
      expect(sidebar, findsNothing);
      expect(titleMenu, findsOneWidget);
      expect(titleChevron, findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('conversation-actions')),
          matching: find.byIcon(Icons.more_horiz),
        ),
        findsNothing,
      );
      final portraitViewport = tester.getRect(transcript);
      final toggle = find.byWidgetPredicate(
        (widget) =>
            widget is LiquidGlassButtonGroup &&
            widget.actions.any((action) => action.id == 'sidebar-toggle'),
      );
      expect(toggle, findsOneWidget);
      await tester.tap(toggle);
      await _pumpLayout(tester);
      expectStatePreserved();
      expect(overlayCard, findsOneWidget);
      final overlayRect = tester.getRect(overlayCard);
      expect(overlayRect.left, greaterThan(0));
      expect(overlayRect.top, greaterThan(0));
      expect(tester.getRect(transcript), portraitViewport);
      await tester.tap(dismissSidebar);
      await _pumpLayout(tester);
      expectStatePreserved();
      expect(overlayCard, findsNothing);

      // 17.5 Duo half-open landscape (book posture, off-center fold so midpoint guessing fails)
      const offCenterFold = Rect.fromLTWH(380, 0, 40, 669);
      await _emitGeometry(
        tester,
        _duoLandscapeSize,
        _duoHalfOpenLandscapeSnapshot(fold: offCenterFold),
      );
      expectStatePreserved();
      expect(sidebar, findsOneWidget);
      expect(rail, findsOneWidget);
      final halfSidebarRect = tester.getRect(sidebar);
      final halfConvRect = tester.getRect(conversation);
      final halfRailRect = tester.getRect(rail);
      expect(halfSidebarRect.right, closeTo(offCenterFold.left, 0.5));
      expect(halfConvRect.left, closeTo(offCenterFold.right, 0.5));
      expect(halfConvRect.right, lessThanOrEqualTo(halfRailRect.left));

      // Title menu opens popover inside the right half (never straddling the 40pt fold).
      expect(moreInRail, findsNothing);
      expect(titleMenu, findsOneWidget);
      expect(titleChevron, findsOneWidget);
      await tester.tap(titleMenu);
      await _pumpLayout(tester);
      final popover = find.byKey(const ValueKey('liquid-glass-popover-surface'));
      expect(popover, findsOneWidget);
      final popoverRect = tester.getRect(popover);
      expect(popoverRect.left, greaterThanOrEqualTo(offCenterFold.right));
      expect(popoverRect.right, lessThanOrEqualTo(halfRailRect.left));
      await tester.tapAt(const Offset(20, 20));
      await _pumpLayout(tester);
      expect(popover, findsNothing);

      // Alert dialog moves into the right half.
      final convContext = tester.element(conversation);
      final alertFuture = confirmAction(convContext, 'Archive', 'Confirm?');
      await _pumpLayout(tester);
      final alert = find.byKey(const ValueKey('duo-pane-alert-surface'));
      expect(alert, findsOneWidget);
      final alertRect = tester.getRect(alert);
      expect(alertRect.left, greaterThanOrEqualTo(offCenterFold.right));
      expect(alertRect.right, lessThanOrEqualTo(halfRailRect.left));
      await tester.tap(find.text('Cancel'));
      await _pumpLayout(tester);
      expect(await alertFuture, isFalse);

      // Sheet moves into the right half.
      final sheetFuture = showAppSheet<void>(
        convContext,
        title: 'Sheet',
        builder: (context) => AppSheetPage(
          title: 'Sheet',
          actions: [
            LiquidGlassAction(
              id: 'sheet-ok',
              label: 'Done',
              onPressed: () => Navigator.pop(context),
            ),
          ],
          children: const [Text('Right-half sheet body')],
        ),
      );
      await _pumpLayout(tester);
      final sheet = find.byKey(const ValueKey('liquid-glass-sheet-surface'));
      expect(sheet, findsOneWidget);
      final sheetRect = tester.getRect(sheet);
      expect(sheetRect.left, greaterThanOrEqualTo(offCenterFold.right));
      expect(sheetRect.right, lessThanOrEqualTo(halfRailRect.left));
      await tester.tap(find.text('Done'));
      await _pumpLayout(tester);
      await sheetFuture;
      expectStatePreserved();

      // Standard Duo 455.5..495.5 half-open fold aligns both panes cleanly.
      await _emitGeometry(
        tester,
        _duoLandscapeSize,
        _duoHalfOpenLandscapeSnapshot(),
      );
      expectStatePreserved();
      expect(tester.getRect(sidebar).right, closeTo(455.5, 0.5));
      expect(tester.getRect(conversation).left, closeTo(495.5, 0.5));

      // Opening fully flat restores the 300pt sidebar.
      await _emitGeometry(
        tester,
        _duoLandscapeSize,
        _duoInnerLandscapeFlatSnapshot(),
      );
      expectStatePreserved();
      expect(tester.getRect(sidebar).width, closeTo(300, 0.5));

      // 17.5 Duo half-open portrait (horizontal fold): unsplit content above fold.
      await _emitGeometry(
        tester,
        _duoPortraitSize,
        _duoHalfOpenPortraitSnapshot(),
      );
      expectStatePreserved();
      expect(tester.getRect(conversation).bottom, lessThanOrEqualTo(455.5));

      // Closing back to Duo outer screen keeps the conversation and restores back button.
      await _emitGeometry(tester, _duoClosedSize, _duoClosedSnapshot());
      expectStatePreserved();
      expect(sidebar, findsNothing);
      expect(backInRail, findsOneWidget);

      await tester.tap(backInRail);
      await _pumpLayout(tester);
      expect(find.byType(InboxScreen), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
    variant: _ios,
  );

  testWidgets(
    'non-Duo iOS without geometry falls back to existing bottom tab and iPad layouts',
    (tester) async {
      await _pumpApp(tester, initialSize: const Size(390, 844));
      expect(find.byType(LiquidGlassTabBar), findsOneWidget);
      expect(find.byKey(const ValueKey('duo-vertical-rail')), findsNothing);

      tester.view.physicalSize = const Size(1024, 768);
      await _pumpLayout(tester);
      expect(find.byType(LiquidGlassTabBar), findsNothing);
      expect(find.byKey(const ValueKey('duo-vertical-rail')), findsNothing);
      expect(find.byKey(const ValueKey('adaptive-sidebar')), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
    variant: _ios,
  );
}
