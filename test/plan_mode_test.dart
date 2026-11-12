import 'dart:async';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/conversations/conversation_screen.dart';
import 'package:agentkib_remote/core/strings.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

/// A settings read that offers plan mode: Codex's collaboration mode, or
/// Claude Code's permission mode.
JsonMap _settings({required bool claude, String? selected, int revision = 1}) {
  final key = claude ? 'permissionMode' : 'mode';
  return {
    'sessionId': 'session-test',
    'available': true,
    'revision': revision,
    'current': {'modelId': 'model-a', 'effort': 'low', key: 'default'},
    'selected': {key: ?selected},
    'writable': {
      key: {'available': true},
    },
    'options': {
      'models': [],
      claude ? 'permissionModes' : 'collaborationModes': [
        {'id': 'default', 'name': 'Default'},
        {'id': 'plan', 'name': 'Plan'},
      ],
    },
  };
}

/// What a managed Codex or Claude Code session's live state carries of its
/// settings: the values in effect, without what may change.
JsonMap _liveSettings({required bool claude, String? selected}) {
  final key = claude ? 'permissionMode' : 'mode';
  return {
    'current': {'model': 'model-a', 'effort': 'low', key: 'default'},
    'selected': {key: ?selected},
    'applicationStatus': 'confirmed',
  };
}

/// A computer whose conversation may switch its next-turn settings.
class _PlanClient extends FakeHostClient {
  _PlanClient(super.connection, {required this.read}) {
    identity = Access.fromJson({
      ...approvedAccess().json,
      'device': {...approvedAccess().device!.json, 'settings': true},
    });
  }

  /// What a settings read returns, once [hold] (if any) completes.
  JsonMap read;
  Completer<void>? hold;
  int reads = 0;
  final actions = <String>[];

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
    await hold?.future;
    return SessionSettings.fromJson(read);
  }

  @override
  Future<ControlResult> sessionAction(
    String action,
    ControlContext context, {
    String agent = 'codex',
    JsonMap parameters = const {},
  }) async {
    actions.add(
      '$action ${[for (final e in parameters.entries) '${e.key}=${e.value}'].join(' ')}',
    );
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

  /// Opens a conversation whose settings read says [selected]; its live state
  /// carries [live] as its settings, a managed session's values by default.
  Future<void> open(
    WidgetTester tester, {
    String agent = 'codex',
    String? selected,
    JsonMap? live,
  }) async {
    tester.view.physicalSize = const Size(393, 852);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final claude = agent == 'claude-code';
    final host = HostRepository(
      MemorySecrets(),
      clientFactory: (connection, _, _) => client =
          _PlanClient(
              connection,
              read: _settings(claude: claude, selected: selected),
            )
            ..state = LiveState.fromJson({
              ...idleLive().json,
              'settings':
                  live ?? _liveSettings(claude: claude, selected: selected),
            }),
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
          home: ConversationScreen(
            session: SessionSummary.fromJson({
              ...testSession().json,
              'agent': agent,
            }),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    client.ready();
    await tester.pumpAndSettle();
  }

  Future<void> type(WidgetTester tester, String text) async {
    await tester.enterText(find.byType(TextField), text);
    await tester.pumpAndSettle();
  }

  String draft(WidgetTester tester) =>
      tester.widget<TextField>(find.byType(TextField)).controller!.text;

  final chip = find.byKey(const ValueKey('composer-plan'));

  testWidgets('plan mode shows in the composer and a tap there turns it off', (
    tester,
  ) async {
    await open(tester, selected: 'plan');
    expect(chip, findsOneWidget);
    expect(find.text('Plan'), findsOneWidget);
    await tester.tap(chip);
    await tester.pumpAndSettle();
    expect(client.actions, ['settings mode=default']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('without plan mode the composer shows nothing for it', (
    tester,
  ) async {
    await open(tester);
    expect(chip, findsNothing);
  });

  testWidgets(
    '/plan typed after a space turns plan mode on and leaves the draft',
    (tester) async {
      await open(tester);
      await type(tester, 'Fix the flaky test /pl');
      expect(find.byKey(const ValueKey('slash-plan')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('slash-plan')));
      await tester.pumpAndSettle();
      expect(draft(tester), 'Fix the flaky test');
      expect(client.actions, ['settings mode=plan']);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    "Claude Code's menu offers plan mode, which is its permission mode",
    (tester) async {
      await open(tester, agent: 'claude-code');
      await type(tester, '/pl');
      expect(find.byKey(const ValueKey('slash-plan')), findsOneWidget);
      expect(find.text('Turn on Plan mode'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('slash-plan')));
      await tester.pumpAndSettle();
      expect(draft(tester), '');
      expect(client.actions, ['settings permissionMode=plan']);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('once the computer has switched plan mode the settings are read '
      'again', (tester) async {
    await open(tester, selected: 'plan');
    await tester.tap(chip);
    await tester.pumpAndSettle();
    final reads = client.reads;
    client.read = _settings(claude: false, revision: 2);
    client.publish(
      LiveState.fromJson({
        ...idleLive(2).json,
        'settings': _liveSettings(claude: false),
      }),
    );
    await tester.pumpAndSettle();
    expect(client.reads, reads + 1);
    expect(chip, findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a read from an earlier revision shows plan mode but does not '
      'switch it', (tester) async {
    await open(tester, selected: 'plan');
    client.hold = Completer<void>();
    client.publish(
      LiveState.fromJson({
        ...idleLive(2).json,
        'settings': _liveSettings(claude: false, selected: 'plan'),
      }),
    );
    await tester.pumpAndSettle();
    expect(chip, findsOneWidget);
    await tester.tap(chip);
    await tester.pumpAndSettle();
    expect(client.actions, isEmpty);
    client.read = _settings(claude: false, selected: 'plan', revision: 2);
    client.hold!.complete();
    await tester.pumpAndSettle();
    await tester.tap(chip);
    await tester.pumpAndSettle();
    expect(client.actions, ['settings mode=default']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a live state that carries the full settings is used as it is', (
    tester,
  ) async {
    await open(tester, live: _settings(claude: false, selected: 'plan'));
    expect(chip, findsOneWidget);
  });
}
