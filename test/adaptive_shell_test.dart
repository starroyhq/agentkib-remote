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
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/testing.dart';

import 'support/fakes.dart';

Future<void> _pumpLayout(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  await tester.pump();
}

class _CatalogClient extends FakeHostClient {
  _CatalogClient(super.connection);

  int catalogReads = 0;

  @override
  Future<ConversationCatalog> catalog() {
    ++catalogReads;
    return super.catalog();
  }

  void invalidateCatalog() => updates.add(
    ConversationUpdate(
      state: ConversationState(sessionId: ''),
      event: const HostEvent(type: 'catalog-invalidated'),
    ),
  );
}

void main() {
  Future<void> checkSidebarOnResize(WidgetTester tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetViewInsets);
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });

    final secrets = MemorySecrets();
    late _CatalogClient client;
    final clock = tester.binding.clock, start = clock.now();
    final host = HostRepository(
      secrets,
      catalogElapsed: () => clock.now().difference(start),
      clientFactory: (connection, _, _) =>
          client = _CatalogClient(connection)
            ..page = ConversationEventPage.fromJson({
              'events': [
                for (var index = 0; index < 60; index++)
                  {
                    'id': 'message-$index',
                    'kind': index.isEven ? 'user-message' : 'agent-message',
                    'content': 'Archived message $index',
                  },
              ],
              'next_cursor': null,
            }),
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
    await _pumpLayout(tester);

    final router = GoRouter.of(tester.element(find.byType(InboxScreen)));
    // Check a pushed page, since swapping its Page subtype during a resize
    // would recreate the route, even with the same router key.
    unawaited(router.push<void>('/conversation/session-test'));
    await _pumpLayout(tester);
    client.ready();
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
    final sidebar = find.byKey(const ValueKey('adaptive-sidebar'));
    final dismissSidebar = find.byKey(const ValueKey('sidebar-dismiss'));
    final toggle = find.byWidgetPredicate(
      (widget) =>
          widget is LiquidGlassButtonGroup &&
          widget.actions.any((action) => action.id == 'sidebar-toggle'),
      description: 'sidebar toggle',
    );

    const draft = 'Keep the draft while the window changes';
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
    expect(uri.path, '/conversation/session-test');
    expect(editable.focusNode.hasFocus, isTrue);
    final reads = client.eventReads;

    void expectSameConversation() {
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
      expect(client.eventReads, reads);
      expect(client.sends, 0);
      expect(tester.takeException(), isNull);
    }

    Future<void> resize(Size size) async {
      tester.view.physicalSize = size;
      await _pumpLayout(tester);
      expectSameConversation();
    }

    Future<void> toggleSidebar() async {
      await tester.tap(toggle);
      await _pumpLayout(tester);
      expectSameConversation();
    }

    Future<void> directoryInvalidation({required bool shouldRead}) async {
      final before = client.catalogReads;
      client.invalidateCatalog();
      await tester.pump();
      await tester.pump(const Duration(seconds: 5));
      await _pumpLayout(tester);
      expect(client.catalogReads, before + (shouldRead ? 1 : 0));
    }

    expect(sidebar, findsNothing);
    expect(toggle, findsNothing);
    await directoryInvalidation(shouldRead: false);
    await resize(const Size(1024, 768));
    expect(sidebar, findsOneWidget);
    expect(editable.focusNode.hasFocus, isTrue);
    expect(
      client.catalogReads,
      2,
      reason: 'opening the dock drains the notice',
    );
    await directoryInvalidation(shouldRead: true);

    tester.view.viewInsets = const FakeViewPadding(bottom: 280);
    await _pumpLayout(tester);
    expect(sidebar, findsOneWidget);
    expectSameConversation();
    tester.view.resetViewInsets();
    await _pumpLayout(tester);

    await toggleSidebar();
    final android =
        Theme.of(tester.element(conversation)).platform ==
        TargetPlatform.android;
    expect(sidebar, android ? findsOneWidget : findsNothing);
    await directoryInvalidation(shouldRead: false);
    await toggleSidebar();
    expect(sidebar, findsOneWidget);

    await resize(const Size(800, 1194));
    expect(sidebar, android ? findsOneWidget : findsNothing);
    final portraitViewport = tester.getRect(transcript);
    await toggleSidebar();
    expect(sidebar, findsOneWidget);
    expect(tester.getRect(transcript), portraitViewport);
    await directoryInvalidation(shouldRead: true);
    await tester.tap(dismissSidebar);
    await _pumpLayout(tester);
    expectSameConversation();
    expect(sidebar, android ? findsOneWidget : findsNothing);
    await directoryInvalidation(shouldRead: false);

    await resize(const Size(390, 844));
    expect(sidebar, findsNothing);
    expect(toggle, findsNothing);
    router.pop();
    await _pumpLayout(tester);
    expect(find.byType(InboxScreen), findsOneWidget);
  }

  testWidgets(
    'resizing and toggling the sidebar keep the open conversation',
    checkSidebarOnResize,
    variant: const TargetPlatformVariant({
      TargetPlatform.iOS,
      TargetPlatform.android,
    }),
  );
}
