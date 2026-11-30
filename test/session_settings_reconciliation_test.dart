import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/conversations/conversation_screen.dart';
import 'package:agentkib_remote/core/strings.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:agentkib_remote/ui/pickers.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';
import 'support/sheet_actions.dart';

JsonMap _settings({String? selected, int revision = 1}) => {
  'sessionId': 'session-test',
  'available': true,
  'revision': revision,
  'current': {'modelId': 'model-a', 'mode': 'default'},
  'selected': {'mode': ?selected},
  'writable': {
    'mode': {'available': true},
  },
  'options': {
    'collaborationModes': [
      {'id': 'default', 'name': 'Default'},
      {'id': 'plan', 'name': 'Plan'},
    ],
  },
};

LiveState _live({
  String? selected,
  int revision = 1,
  bool identifiedSummary = false,
}) => LiveState.fromJson({
  ...idleLive(revision).json,
  'settings': {
    if (identifiedSummary) 'sessionId': 'session-test',
    'revision': revision,
    'current': {'model': 'model-a', 'mode': 'default'},
    'selected': {'mode': ?selected},
    'applicationStatus': 'confirmed',
  },
});

/// A computer whose conversation may switch its next-turn settings.
class _PlanClient extends FakeHostClient {
  _PlanClient(super.connection, {required this.read}) {
    identity = Access.fromJson({
      ...approvedAccess().json,
      'device': {
        ...approvedAccess().device!.json,
        'accessMode': 'scoped',
        'settings': true,
        'advancedControl': false,
      },
    });
  }

  JsonMap read;
  int reads = 0;
  bool failSettings = false;
  final actions = <JsonMap>[];

  @override
  Future<SessionCapabilities> sessionCapabilities(
    String sessionId, {
    String agent = 'codex',
  }) async => SessionCapabilities.fromJson({
    'sessionId': sessionId,
    'features': {
      'send': {'available': true},
      'settings': {'available': true},
    },
  });

  @override
  Future<SessionSettings> sessionSettings(
    String sessionId, {
    String agent = 'codex',
  }) async {
    reads++;
    return SessionSettings.fromJson(read);
  }

  @override
  Future<ControlResult> sessionAction(
    String action,
    ControlContext context, {
    String agent = 'codex',
    JsonMap parameters = const {},
  }) async {
    actions.add({
      'action': action,
      'revision': context.expectedRevision,
      ...parameters,
    });
    if (failSettings) {
      pending = const [
        PendingControl(
          requestId: '12345678-1234-1234-1234-123456789abc',
          kind: 'settings',
          sessionId: 'session-test',
        ),
      ];
      throw const ApiException(
        'outcome_unknown',
        statusCode: 504,
        controlOutcome: 'unknown',
        requestId: '12345678-1234-1234-1234-123456789abc',
      );
    }
    return ControlResult.fromJson({'accepted': true, 'requestId': 'settings'});
  }

  /// The computer publishes [live] as the conversation's live state.
  void publish(LiveState live) {
    state = live;
    ready();
  }
}

void main() {
  late _PlanClient client;

  Future<void> open(WidgetTester tester) async {
    tester.view.physicalSize = const Size(393, 852);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final host = HostRepository(
      MemorySecrets(),
      clientFactory: (connection, _, _) =>
          client = _PlanClient(connection, read: _settings())..state = _live(),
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

  for (final identifiedSummary in [false, true]) {
    testWidgets(
      'settings timeout follows the controller read and saves only the next choice (summary identifies session: $identifiedSummary)',
      (tester) async {
        await open(tester);
        await tester.tap(find.byKey(const ValueKey('conversation-controls')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('menu-settings')));
        await tester.pumpAndSettle();
        final mode = find.byWidgetPredicate(
          (widget) =>
              widget is AppPickerRow<String> &&
              '${widget.key}'.contains("'mode:"),
        );
        await tester.ensureVisible(mode);
        await tester.tap(mode);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Plan').hitTestable());
        await tester.pumpAndSettle();
        expect(sheetActionEnabled(tester, 'settings-save'), isTrue);
        client.failSettings = true;
        await tapSheetAction(tester, 'settings-save');
        await tester.pumpAndSettle();
        expect(client.actions, [
          {'action': 'settings', 'revision': 1, 'mode': 'plan'},
        ]);
        expect(find.text('Outcome unconfirmed'), findsWidgets);

        final oldReads = client.reads;
        client.read = _settings(selected: 'plan', revision: 2);
        client.publish(
          _live(
            selected: 'plan',
            revision: 2,
            identifiedSummary: identifiedSummary,
          ),
        );
        await tester.pumpAndSettle();

        expect(
          client.reads,
          oldReads + 1,
          reason: 'one automatic settings read',
        );
        expect(find.text('Reload form'), findsNothing);
        expect(find.byKey(const ValueKey('error-refresh')), findsNothing);
        expect(tester.widget<AppPickerRow<String>>(mode).value, 'plan');
        expect(tester.widget<AppPickerRow<String>>(mode).onChanged, isNotNull);
        expect(sheetActionEnabled(tester, 'settings-save'), isFalse);
        expect(client.actions, [
          {'action': 'settings', 'revision': 1, 'mode': 'plan'},
        ]);

        client.failSettings = false;
        await tester.tap(mode);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Default').hitTestable());
        await tester.pumpAndSettle();
        await tapSheetAction(tester, 'settings-save');
        await tester.pumpAndSettle();
        expect(client.actions, [
          {'action': 'settings', 'revision': 1, 'mode': 'plan'},
          {'action': 'settings', 'revision': 2, 'mode': 'default'},
        ]);
        expect(tester.takeException(), isNull);
      },
    );
  }
}
