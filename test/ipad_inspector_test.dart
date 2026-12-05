import 'dart:async';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/account/account_repository.dart';
import 'package:agentkib_remote/conversations/advanced_screen.dart';
import 'package:agentkib_remote/conversations/conversation_screen.dart';
import 'package:agentkib_remote/core/config.dart';
import 'package:agentkib_remote/core/preferences.dart';
import 'package:agentkib_remote/core/providers.dart';
import 'package:agentkib_remote/files/files_screen.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:agentkib_remote/inbox/inbox_screen.dart';
import 'package:agentkib_remote/main.dart';
import 'package:agentkib_remote/ui/chrome.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/testing.dart';

import 'support/fakes.dart';

const _paneKey = ValueKey('conversation-inspector-pane');
const _barrierKey = ValueKey('inspector-barrier');

class _InspectorClient extends FakeHostClient {
  _InspectorClient(super.connection) {
    page = ConversationEventPage.fromJson({
      'events': [
        {
          'id': 'one',
          'kind': 'agent-message',
          'content': 'Inspect the change.',
        },
        {
          'id': 'tool-one',
          'kind': 'tool-call',
          'tool_name': 'exec_command',
          'content': 'Synthetic tool output',
        },
      ],
    });
  }

  int diffReads = 0, directoryReads = 0;

  @override
  Future<ArtifactListing> listFiles(
    String workspaceId, {
    String? directoryId,
  }) async {
    directoryReads++;
    return ArtifactListing.fromJson({
      'directoryId': 'root',
      'entries': [
        {'id': 'fixture-file', 'name': 'report.txt', 'kind': 'file'},
      ],
    });
  }

  @override
  Future<GitDiff?> diff(
    String workspaceId, {
    String kind = 'worktree',
    String? oid,
    String? path,
    bool includeContext = false,
  }) async {
    diffReads++;
    return GitDiff.fromJson({
      'patch': '''
diff --git a/private.txt b/private.txt
--- a/private.txt
+++ b/private.txt
@@ -1 +1 @@
-old
+new
''',
    });
  }
}

Future<_InspectorClient> _openConversation(WidgetTester tester) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(1210, 834);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  final secrets = MemorySecrets();
  late _InspectorClient client;
  final host = HostRepository(
    secrets,
    clientFactory: (connection, _, _) => client = _InspectorClient(connection),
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
  await tester.pumpAndSettle();
  final router = GoRouter.of(tester.element(find.byType(InboxScreen)));
  unawaited(router.push<void>('/conversation/session-test'));
  await tester.pumpAndSettle();
  client.ready();
  await tester.pumpAndSettle();
  return client;
}

VoidCallback? _headerAction(WidgetTester tester, String id) {
  final matches = tester
      .widgetList<LiquidGlassButtonGroup>(find.byType(LiquidGlassButtonGroup))
      .expand((group) => group.actions)
      .where((action) => action.id == id);
  return matches.isEmpty ? null : matches.single.onPressed;
}

Future<void> _choose(WidgetTester tester, String id) async {
  _headerAction(tester, 'conversation-controls')!();
  await tester.pumpAndSettle();
  final item = find.byKey(ValueKey(id));
  await tester.ensureVisible(item);
  await tester.tap(item);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'the inspector toolbar owns file actions and returns from a diff',
    (tester) async {
      final client = await _openConversation(tester);
      await _choose(tester, 'menu-files');

      final pane = find.byKey(_paneKey);
      Finder inPane(Finder matching) =>
          find.descendant(of: pane, matching: matching);
      final selector = inPane(find.byKey(const ValueKey('inspector-section')));
      final close = inPane(find.byKey(const ValueKey('inspector-close')));
      final back = inPane(find.byKey(const ValueKey('inspector-back')));
      final actions = inPane(
        find.byWidgetPredicate(
          (widget) =>
              widget is LiquidGlassButtonGroup &&
              widget.actions.any((action) => action.id == 'files-workspaces'),
        ),
      );
      expect(selector, findsOneWidget);
      expect(close, findsOneWidget);
      expect(back, findsNothing);
      expect(inPane(find.byType(AppPageHeader)), findsNothing);
      expect(tester.getCenter(actions).dy, tester.getCenter(selector).dy);
      expect(tester.getCenter(close).dy, tester.getCenter(selector).dy);
      expect(inPane(find.text('report.txt')), findsOneWidget);
      expect(client.directoryReads, 1);
      expect(client.diffReads, 0);

      await tester.tap(inPane(find.text('Changes')));
      await tester.pumpAndSettle();
      expect(
        inPane(find.byKey(const ValueKey('diff-read-only'))),
        findsOneWidget,
      );
      expect(
        find.text('To change files, ask the agent in a conversation'),
        findsNothing,
      );
      expect(_headerAction(tester, 'files-refresh'), isNull);

      await tester.tap(inPane(find.text('private.txt')));
      await tester.pumpAndSettle();
      expect(selector, findsOneWidget);
      expect(close, findsOneWidget);
      expect(back, findsOneWidget);
      expect(inPane(find.byType(AppPageHeader)), findsNothing);
      expect(
        tester.getCenter(back).dx,
        lessThan(tester.getCenter(selector).dx),
      );
      expect(tester.getCenter(back).dy, tester.getCenter(selector).dy);
      expect(_headerAction(tester, 'diff-wrap'), isNotNull);

      tester.widget<LiquidGlassButton>(back).onPressed!();
      await tester.pumpAndSettle();
      expect(inPane(find.text('private.txt')), findsOneWidget);
      expect(back, findsNothing);
      expect(_headerAction(tester, 'files-refresh'), isNull);
      expect(client.diffReads, 1);
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant({TargetPlatform.iOS}),
  );

  testWidgets(
    'wide inspector shares the open session and follows resize',
    (tester) async {
      final client = await _openConversation(tester);
      final conversation = find.byType(ConversationScreen);
      final draft = find.descendant(
        of: conversation,
        matching: find.byType(TextField),
      );
      await tester.enterText(draft, 'Keep this draft');
      await tester.pumpAndSettle();
      final state = tester.state(conversation);
      final reading = client.eventReads;
      final pane = find.byKey(_paneKey);
      final barrier = find.byKey(_barrierKey);

      await _choose(tester, 'menu-files');
      expect(pane, findsOneWidget);
      expect(barrier, findsNothing);
      expect(
        find.descendant(of: pane, matching: find.text('report.txt')),
        findsOneWidget,
      );
      final files = find.byType(FilesScreen);
      final fileElement = tester.element(files);
      expect(client.directoryReads, 1);
      expect(client.diffReads, 0);

      tester.view.physicalSize = const Size(834, 1210);
      await tester.pumpAndSettle();
      expect(barrier, findsOneWidget);
      expect(tester.element(files), same(fileElement));
      expect(client.directoryReads, 1);
      expect(client.diffReads, 0);
      expect(tester.state(conversation), same(state));
      expect(
        tester.widget<TextField>(draft).controller!.text,
        'Keep this draft',
      );

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(pane, findsNothing);
      expect(tester.state(conversation), same(state));
      expect(
        tester.widget<TextField>(draft).controller!.text,
        'Keep this draft',
      );
      expect(client.eventReads, reading);
      expect(client.sends, 0);

      await _choose(tester, 'menu-files');
      expect(pane, findsNothing);
      expect(files, findsOneWidget);
      expect(
        find.descendant(of: files, matching: find.byType(AppPageHeader)),
        findsOneWidget,
      );
      expect(ModalRoute.of(tester.element(files))?.isCurrent, isTrue);
    },
    variant: TargetPlatformVariant({TargetPlatform.iOS}),
  );

  testWidgets(
    'the wide header keeps only create and more and details reuse the pane',
    (tester) async {
      final client = await _openConversation(tester);
      final actions = tester.widget<LiquidGlassButtonGroup>(
        find.byKey(const ValueKey('conversation-actions')),
      );
      expect(actions.actions.map((action) => action.id), [
        'conversation-create',
        'conversation-controls',
      ]);
      final conversation = find.byType(ConversationScreen);
      final state = tester.state(conversation);
      final pane = find.byKey(_paneKey);

      await _choose(tester, 'menu-files');
      expect(
        find.descendant(of: pane, matching: find.byType(FilesScreen)),
        findsOneWidget,
      );
      expect(client.directoryReads, 1);

      await _choose(tester, 'menu-controls');
      expect(
        find.descendant(of: pane, matching: find.byType(AdvancedScreen)),
        findsOneWidget,
      );
      expect(find.byType(FilesScreen), findsNothing);
      expect(find.byType(AdvancedScreen), findsOneWidget);
      expect(tester.state(conversation), same(state));
      expect(client.directoryReads, 1);
      expect(client.diffReads, 0);
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant({TargetPlatform.iOS}),
  );

  testWidgets(
    'permission loss removes the file view and keeps tool output',
    (tester) async {
      final client = await _openConversation(tester);
      final pane = find.byKey(_paneKey);
      await _choose(tester, 'menu-files');
      expect(find.text('report.txt'), findsOneWidget);

      final access = approvedAccess();
      client.identity = Access.fromJson({
        ...access.json,
        'device': {...access.device!.json, 'files': false},
      });
      final scope = ProviderScope.containerOf(tester.element(pane));
      scope.read(hostProvider).synchronizeAccess();
      await tester.pumpAndSettle();
      expect(find.byType(FilesScreen), findsNothing);
      expect(find.text('report.txt'), findsNothing);
      expect(
        find.descendant(of: pane, matching: find.byType(ExpansionTile)),
        findsOneWidget,
      );

      await tester.tap(
        find.descendant(of: pane, matching: find.byType(ExpansionTile)),
      );
      await tester.pumpAndSettle();
      expect(
        find.descendant(of: pane, matching: find.text('Synthetic tool output')),
        findsWidgets,
      );
      expect(client.directoryReads, 1);
      expect(client.diffReads, 0);
    },
    variant: TargetPlatformVariant({TargetPlatform.iOS}),
  );
}
