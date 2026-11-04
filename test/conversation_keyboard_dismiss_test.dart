import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/conversations/conversation_screen.dart';
import 'package:agentkib_remote/core/strings.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

class _Client extends FakeHostClient {
  _Client(super.connection);

  final approvals = <Object?>[];

  @override
  Future<SessionQueue> sessionQueue(
    String sessionId, {
    String agent = 'codex',
  }) async => SessionQueue.fromJson({'sessionId': sessionId, 'data': []});

  @override
  Future<ControlResult> approve(
    ControlContext context, {
    required Approval approval,
    String? decision,
    Object? nativeDecision,
    bool confirmExtendedScope = false,
  }) async {
    approvals.add(nativeDecision ?? decision);
    return ControlResult.fromJson({'accepted': true});
  }
}

void main() {
  late _Client client;

  final field = find.byType(TextField);
  final editor = find.descendant(
    of: field,
    matching: find.byType(EditableText),
  );
  final body = find.byType(ListView).first;

  Future<void> open(
    WidgetTester tester, {
    int messages = 24,
    bool approval = false,
  }) async {
    tester.view.physicalSize = const Size(393, 852);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final host = HostRepository(
      MemorySecrets(),
      clientFactory: (connection, _, _) {
        client = _Client(connection)
          ..state = LiveState.fromJson({
            ...idleLive().json,
            if (approval)
              'approvals': [
                {
                  'requestId': 'approval-one',
                  'turnId': 'turn-current',
                  'method': 'item/commandExecution/requestApproval',
                  'supported': true,
                  'toolName': 'exec_command',
                  'command': 'echo synthetic',
                  'cwd': '/synthetic/workspace',
                  'availableDecisions': ['accept', 'decline'],
                },
              ],
          })
          ..page = ConversationEventPage.fromJson({
            'events': [
              for (var i = 0; i < messages; i++)
                {
                  'id': 'message-$i',
                  'kind': 'agent-message',
                  'turn_id': 'turn-$i',
                  'content': messages == 1
                      ? 'One short synthetic reply.'
                      : 'Synthetic reply $i. ${List.filled(8, 'Reading text.').join(' ')}',
                },
            ],
            'next_cursor': null,
          });
        return client;
      },
    );
    await host.connect('https://synthetic.example.test');
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
    });
    await tester.pumpWidget(
      ProviderScope(
        overrides: [hostProvider.overrideWith((_) => host)],
        child: MaterialApp(
          locale: const Locale('en'),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(disableAnimations: true),
            child: child!,
          ),
          home: ConversationScreen(session: testSession()),
        ),
      ),
    );
    await tester.pumpAndSettle();
    client.ready();
    await tester.pumpAndSettle();
  }

  FocusNode focus(WidgetTester tester) =>
      tester.widget<EditableText>(editor).focusNode;

  TextEditingController text(WidgetTester tester) =>
      tester.widget<TextField>(field).controller!;

  ScrollPosition reader(WidgetTester tester) =>
      tester.widget<ListView>(body).controller!.position;

  // Use the transcript's blank padding so text-selection gestures, links and
  // the floating return-to-bottom button do not participate in the drag.
  Offset bodyPoint(WidgetTester tester) {
    final rect = tester.getRect(body);
    final footer = tester.getRect(
      find.byKey(const ValueKey('conversation-floating-footer')),
    );
    // The transcript now paints behind the footer. Start the gesture in its
    // unobstructed region rather than on an approval card over the viewport.
    final visibleBottom = footer.top.clamp(rect.top, rect.bottom);
    return Offset(rect.left + 8, (rect.top + visibleBottom) / 2);
  }

  Future<void> focusComposer(WidgetTester tester, {String draft = ''}) async {
    await tester.tap(field);
    await tester.pumpAndSettle();
    if (draft.isNotEmpty) {
      await tester.enterText(field, draft);
      await tester.pumpAndSettle();
    }
    expect(focus(tester).hasFocus, isTrue);
    expect(tester.testTextInput.isVisible, isTrue);
  }

  testWidgets(
    'a downward transcript drag closes the keyboard and keeps the draft',
    (tester) async {
      await open(tester);
      await focusComposer(tester, draft: 'Keep this unsent draft');
      final position = reader(tester);
      position.jumpTo(position.maxScrollExtent / 2);
      await tester.pumpAndSettle();
      final before = position.pixels;
      await tester.dragFrom(bodyPoint(tester), const Offset(0, 120));
      await tester.pumpAndSettle();
      expect(focus(tester).hasFocus, isFalse);
      expect(tester.testTextInput.isVisible, isFalse);
      expect(text(tester).text, 'Keep this unsent draft');
      expect(position.pixels, lessThan(before - 20));
      expect(client.sends, 0);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('an empty composer returns to one line after a transcript drag', (
    tester,
  ) async {
    await open(tester);
    expect(tester.widget<TextField>(field).minLines, 1);
    await focusComposer(tester);
    expect(tester.widget<TextField>(field).minLines, greaterThan(1));
    await tester.dragFrom(bodyPoint(tester), const Offset(0, 120));
    await tester.pumpAndSettle();
    expect(focus(tester).hasFocus, isFalse);
    expect(tester.widget<TextField>(field).minLines, 1);
    expect(text(tester).text, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a light touch on the transcript keeps the keyboard open', (
    tester,
  ) async {
    await open(tester);
    await focusComposer(tester, draft: 'Draft survives a touch');
    await tester.tapAt(bodyPoint(tester));
    await tester.pumpAndSettle();
    expect(focus(tester).hasFocus, isTrue);
    expect(tester.testTextInput.isVisible, isTrue);
    expect(text(tester).text, 'Draft survives a touch');
  });

  for (final distance in [8.0, 24.0]) {
    testWidgets('$distance-pixel movement keeps the keyboard open', (
      tester,
    ) async {
      await open(tester);
      await focusComposer(tester);
      final gesture = await tester.startGesture(bodyPoint(tester));
      await gesture.moveBy(Offset(0, distance));
      await tester.pump(const Duration(milliseconds: 80));
      await gesture.up();
      await tester.pumpAndSettle();
      expect(focus(tester).hasFocus, isTrue);
      expect(tester.testTextInput.isVisible, isTrue);
    });
  }

  testWidgets('an upward transcript drag keeps the keyboard open', (
    tester,
  ) async {
    await open(tester);
    await focusComposer(tester, draft: 'Keep editing while reading above');
    final position = reader(tester);
    position.jumpTo(position.maxScrollExtent / 2);
    await tester.pumpAndSettle();
    final before = position.pixels;
    await tester.dragFrom(bodyPoint(tester), const Offset(0, -120));
    await tester.pumpAndSettle();
    expect(position.pixels, greaterThan(before + 20));
    expect(focus(tester).hasFocus, isTrue);
    expect(tester.testTextInput.isVisible, isTrue);
    expect(text(tester).text, 'Keep editing while reading above');
  });

  testWidgets(
    'a downward drag at the transcript bottom still closes the keyboard',
    (tester) async {
      await open(tester);
      await focusComposer(tester, draft: 'Keep a draft at the bottom');
      final position = reader(tester);
      position.jumpTo(position.maxScrollExtent);
      await tester.pumpAndSettle();
      expect(position.extentAfter, lessThan(1));
      await tester.dragFrom(bodyPoint(tester), const Offset(0, 120));
      await tester.pumpAndSettle();
      expect(focus(tester).hasFocus, isFalse);
      expect(tester.testTextInput.isVisible, isFalse);
      expect(text(tester).text, 'Keep a draft at the bottom');
    },
  );

  testWidgets(
    'downward overscroll at the transcript top still closes the keyboard',
    (tester) async {
      await open(tester);
      await focusComposer(tester, draft: 'Keep a draft at the top');
      final position = reader(tester);
      position.jumpTo(0);
      await tester.pumpAndSettle();
      expect(position.pixels, 0);
      await tester.dragFrom(bodyPoint(tester), const Offset(0, 120));
      await tester.pumpAndSettle();
      expect(focus(tester).hasFocus, isFalse);
      expect(tester.testTextInput.isVisible, isFalse);
      expect(text(tester).text, 'Keep a draft at the top');
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('programmatic transcript scrolling does not close the keyboard', (
    tester,
  ) async {
    await open(tester);
    await focusComposer(tester, draft: 'Keep editing');
    final position = reader(tester);
    position.jumpTo(position.maxScrollExtent / 2);
    await tester.pumpAndSettle();
    expect(focus(tester).hasFocus, isTrue);
    expect(tester.testTextInput.isVisible, isTrue);
    expect(text(tester).text, 'Keep editing');
  });

  for (final distance in [-80.0, 80.0]) {
    testWidgets(
      'scrolling a multiline draft by $distance does not dismiss its own keyboard',
      (tester) async {
        await open(tester);
        final draft = List.generate(32, (i) => 'Draft line $i').join('\n');
        await focusComposer(tester, draft: draft);
        final inner = tester.state<ScrollableState>(
          find.descendant(of: editor, matching: find.byType(Scrollable)).first,
        );
        expect(inner.position.maxScrollExtent, greaterThan(0));
        inner.position.jumpTo(inner.position.maxScrollExtent / 2);
        await tester.pumpAndSettle();
        final before = inner.position.pixels;
        await tester.drag(editor, Offset(0, distance));
        await tester.pumpAndSettle();
        expect(
          inner.position.pixels,
          distance > 0 ? lessThan(before) : greaterThan(before),
        );
        expect(focus(tester).hasFocus, isTrue);
        expect(tester.testTextInput.isVisible, isTrue);
        expect(text(tester).text, draft);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'short transcripts also accept the downward keyboard-dismiss drag',
    (tester) async {
      await open(tester, messages: 1);
      await focusComposer(tester);
      expect(reader(tester).maxScrollExtent, 0);
      await tester.dragFrom(bodyPoint(tester), const Offset(0, 120));
      await tester.pumpAndSettle();
      expect(focus(tester).hasFocus, isFalse);
      expect(tester.testTextInput.isVisible, isFalse);
      expect(tester.widget<TextField>(field).minLines, 1);
      expect(find.text('One short synthetic reply.'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('dismissing the keyboard preserves a pending approval action', (
    tester,
  ) async {
    await open(tester, messages: 1, approval: true);
    await focusComposer(tester, draft: 'Keep this alongside the approval');
    await tester.dragFrom(bodyPoint(tester), const Offset(0, 120));
    await tester.pumpAndSettle();
    expect(focus(tester).hasFocus, isFalse);
    expect(text(tester).text, 'Keep this alongside the approval');
    expect(find.text('Waiting for approval'), findsOneWidget);
    expect(find.text('echo synthetic'), findsOneWidget);
    expect(client.approvals, isEmpty);
    await tester.ensureVisible(find.text('Allow once'));
    await tester.tap(find.text('Allow once'));
    await tester.pumpAndSettle();
    expect(client.approvals, ['accept']);
    expect(client.sends, 0);
    expect(tester.takeException(), isNull);
  });
}
