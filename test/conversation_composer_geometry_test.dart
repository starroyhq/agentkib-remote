import 'dart:math' as math;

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

  @override
  Future<SessionQueue> sessionQueue(
    String sessionId, {
    String agent = 'codex',
  }) async => SessionQueue.fromJson({'sessionId': sessionId, 'data': []});
}

void main() {
  const windowHeight = 852.0;
  late _Client client;
  late double windowWidth;

  final surface = find.byKey(const ValueKey('composer-surface'));
  final field = find.byType(TextField);
  final editor = find.descendant(
    of: field,
    matching: find.byType(EditableText),
  );
  final body = find.byType(ListView).first;

  void setInsets(
    WidgetTester tester, {
    required double safeBottom,
    double keyboard = 0,
  }) {
    // Match the engine's padding=max(viewPadding-viewInsets, 0). Keep the
    // metrics on FlutterView so Scaffold can remove keyboard space itself.
    tester.view.viewPadding = FakeViewPadding(top: 47, bottom: safeBottom);
    tester.view.viewInsets = FakeViewPadding(bottom: keyboard);
    tester.view.padding = FakeViewPadding(
      top: 47,
      bottom: math.max(0, safeBottom - keyboard),
    );
  }

  Future<void> open(
    WidgetTester tester, {
    double safeBottom = 34,
    double width = 393,
    double textScale = 1,
    bool readOnly = false,
  }) async {
    windowWidth = width;
    tester.view.physicalSize = Size(width, windowHeight);
    tester.view.devicePixelRatio = 1;
    setInsets(tester, safeBottom: safeBottom);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPadding);
    addTearDown(tester.view.resetViewPadding);
    addTearDown(tester.view.resetViewInsets);
    final host = HostRepository(
      MemorySecrets(),
      clientFactory: (connection, _, _) {
        client = _Client(connection)
          ..page = ConversationEventPage.fromJson({
            'events': [
              {
                'id': 'message-one',
                'kind': 'agent-message',
                'turn_id': 'turn-one',
                'content': 'One synthetic reply remains readable.',
              },
            ],
            'next_cursor': null,
          });
        if (readOnly) {
          client.identity = Access.fromJson({
            ...approvedAccess().json,
            'device': {...approvedAccess().device!.json, 'send': false},
          });
        }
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
            data: MediaQuery.of(context).copyWith(
              disableAnimations: true,
              textScaler: TextScaler.linear(textScale),
            ),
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

  double bottomGap(WidgetTester tester, {double keyboard = 0}) =>
      windowHeight - keyboard - tester.getRect(surface).bottom;

  void expectCentered(WidgetTester tester) {
    expect(tester.getRect(surface).center.dx, closeTo(windowWidth / 2, .5));
    expect(tester.takeException(), isNull);
  }

  Future<void> focusComposer(WidgetTester tester) async {
    await tester.tap(field);
    await tester.pumpAndSettle();
    expect(focus(tester).hasFocus, isTrue);
  }

  Offset bodyPoint(WidgetTester tester) {
    final rect = tester.getRect(body);
    return Offset(rect.left + 8, rect.top + rect.height * .35);
  }

  testWidgets(
    'the compact composer is narrower and moves closer to the bottom',
    (tester) async {
      await open(tester);
      expect(tester.widget<TextField>(field).minLines, 1);
      expect(bottomGap(tester), closeTo(22, .5));
      expect(
        tester.getRect(surface).width,
        closeTo((windowWidth - 24) * .88, .5),
      );
      expectCentered(tester);
      expect(
        find.text('One synthetic reply remains readable.'),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'focusing expands to full width and restores the safe bottom gap',
    (tester) async {
      await open(tester);
      final original = tester.element(editor);
      final originalFocus = focus(tester);
      await focusComposer(tester);
      expect(tester.element(editor), same(original));
      expect(focus(tester), same(originalFocus));
      expect(tester.widget<TextField>(field).minLines, greaterThan(1));
      expect(bottomGap(tester), closeTo(34, .5));
      expect(tester.getRect(surface).width, closeTo(windowWidth - 24, .5));
      expectCentered(tester);
    },
  );

  testWidgets(
    'devices without a bottom inset keep a four-point gap in both modes',
    (tester) async {
      await open(tester, safeBottom: 0);
      expect(bottomGap(tester), closeTo(4, .5));
      await focusComposer(tester);
      expect(bottomGap(tester), closeTo(4, .5));
      expectCentered(tester);
    },
  );

  testWidgets(
    'Scaffold avoids the keyboard once and leaves only the local gap',
    (tester) async {
      await open(tester);
      await focusComposer(tester);
      setInsets(tester, safeBottom: 34, keyboard: 300);
      await tester.pumpAndSettle();
      expect(bottomGap(tester, keyboard: 300), closeTo(4, .5));
      expect(tester.getRect(surface).bottom, closeTo(windowHeight - 304, .5));
      expect(focus(tester).hasFocus, isTrue);
      expect(
        find.text('One synthetic reply remains readable.'),
        findsOneWidget,
      );
      expectCentered(tester);
    },
  );

  testWidgets(
    'inset changes preserve the editor, draft, selection and composition',
    (tester) async {
      await open(tester);
      final original = tester.element(editor);
      await focusComposer(tester);
      const draft = TextEditingValue(
        text: 'Synthetic composing draft',
        selection: TextSelection(baseOffset: 2, extentOffset: 6),
        composing: TextRange(start: 0, end: 9),
      );
      tester.testTextInput.updateEditingValue(draft);
      await tester.pumpAndSettle();
      setInsets(tester, safeBottom: 34, keyboard: 300);
      await tester.pumpAndSettle();
      expect(tester.element(editor), same(original));
      expect(text(tester).value, draft);
      expect(focus(tester).hasFocus, isTrue);
      expect(bottomGap(tester, keyboard: 300), closeTo(4, .5));
      setInsets(tester, safeBottom: 34);
      await tester.pumpAndSettle();
      expect(tester.element(editor), same(original));
      expect(text(tester).value, draft);
      expect(focus(tester).hasFocus, isTrue);
      expect(bottomGap(tester), closeTo(34, .5));
      expectCentered(tester);
    },
  );

  testWidgets('downward body dragging still collapses an empty composer', (
    tester,
  ) async {
    await open(tester);
    final original = tester.element(editor);
    await focusComposer(tester);
    setInsets(tester, safeBottom: 34, keyboard: 300);
    await tester.pumpAndSettle();
    await tester.dragFrom(bodyPoint(tester), const Offset(0, 120));
    await tester.pumpAndSettle();
    expect(focus(tester).hasFocus, isFalse);
    expect(tester.testTextInput.isVisible, isFalse);
    // The test keyboard does not write engine insets when it hides.
    setInsets(tester, safeBottom: 34);
    await tester.pumpAndSettle();
    expect(tester.element(editor), same(original));
    expect(tester.widget<TextField>(field).minLines, 1);
    expect(text(tester).text, isEmpty);
    expect(bottomGap(tester), closeTo(22, .5));
    expect(
      tester.getRect(surface).width,
      closeTo((windowWidth - 24) * .88, .5),
    );
    expectCentered(tester);
  });

  testWidgets(
    'a retained draft keeps the expanded geometry after keyboard dismissal',
    (tester) async {
      await open(tester);
      await focusComposer(tester);
      await tester.enterText(field, 'Keep this draft while reading');
      await tester.pumpAndSettle();
      setInsets(tester, safeBottom: 34, keyboard: 300);
      await tester.pumpAndSettle();
      await tester.dragFrom(bodyPoint(tester), const Offset(0, 120));
      await tester.pumpAndSettle();
      expect(focus(tester).hasFocus, isFalse);
      setInsets(tester, safeBottom: 34);
      await tester.pumpAndSettle();
      expect(text(tester).text, 'Keep this draft while reading');
      expect(bottomGap(tester), closeTo(34, .5));
      expect(tester.getRect(surface).width, closeTo(windowWidth - 24, .5));
      expectCentered(tester);
    },
  );

  testWidgets('disabled composers retain the full bottom safety area', (
    tester,
  ) async {
    await open(tester, readOnly: true);
    final notice = find.byKey(const ValueKey('composer-read-only'));
    expect(notice, findsOneWidget);
    expect(surface, findsNothing);
    expect(field, findsNothing);
    expect(find.text('View only'), findsOneWidget);
    expect(tester.getRect(notice).bottom, lessThanOrEqualTo(windowHeight - 34));
    expect(find.text('One synthetic reply remains readable.'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'compact and expanded layouts remain usable on a narrow large-text device',
    (tester) async {
      await open(tester, width: 320, textScale: 1.8);
      expect(bottomGap(tester), closeTo(22, .5));
      expectCentered(tester);
      await focusComposer(tester);
      setInsets(tester, safeBottom: 34, keyboard: 300);
      await tester.pumpAndSettle();
      expect(bottomGap(tester, keyboard: 300), closeTo(4, .5));
      expect(tester.getRect(surface).left, greaterThanOrEqualTo(12));
      expect(tester.getRect(surface).right, lessThanOrEqualTo(308));
      expectCentered(tester);
    },
  );
}
