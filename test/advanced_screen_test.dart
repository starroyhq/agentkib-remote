import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/conversations/advanced_screen.dart';
import 'package:agentkib_remote/conversations/conversation_controller.dart';
import 'package:agentkib_remote/conversations/conversation_controls.dart';
import 'package:agentkib_remote/conversations/queue_sheet.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'support/sheet_actions.dart';
import 'package:agentkib_remote/l10n/app_localizations.dart';

class _Host extends Mock implements HostRepository {}

class _Client extends Mock implements AgentKibClient {}

class _Controller extends Mock implements ConversationController {
  final changes = ChangeNotifier();
  @override
  void addListener(VoidCallback listener) => changes.addListener(listener);
  @override
  void removeListener(VoidCallback listener) =>
      changes.removeListener(listener);
}

const _ctx = ControlContext(
  sessionId: 's',
  bootId: 'boot',
  expectedRevision: 1,
);
SessionSettings settings() => SessionSettings.fromJson({
  'sessionId': 's',
  'available': true,
  'revision': 1,
  'current': {'modelId': 'm1', 'effort': 'high', 'permissionMode': 'default'},
  'writable': {
    for (final key in [
      'model',
      'effort',
      'mode',
      'policy',
      'serviceTier',
      'permissionMode',
      'restoreDefaults',
    ])
      key: {'available': true},
  },
  'options': {
    'models': [
      {
        'id': 'm1',
        'name': 'Model One',
        'efforts': ['high', 'low'],
      },
      {
        'id': 'm2',
        'name': 'Model Two',
        'efforts': ['low'],
        'defaultEffort': 'low',
      },
    ],
    'permissionModes': [
      {'id': 'default'},
      {'id': 'plan'},
      {'id': 'acceptEdits'},
      {'id': 'bypassPermissions'},
    ],
  },
});

void main() {
  late _Host host;
  late _Client client;
  late _Controller controller;
  late LiveState live;
  late Access access;
  setUpAll(() {
    registerFallbackValue(_ctx);
    registerFallbackValue(
      (ControlContext _) async => ControlResult.fromJson({}),
    );
  });
  setUp(() {
    host = _Host();
    client = _Client();
    controller = _Controller();
    live = LiveState.fromJson({
      'sessionId': 's',
      'revision': 1,
      'status': 'idle',
      'turnId': 't',
    });
    access = Access.fromJson({
      'status': 'approved',
      'experimentalEnabled': true,
      'device': {
        'manage': true,
        'organize': true,
        'settings': true,
        'advancedControl': true,
        'send': true,
        'accessMode': 'full',
      },
    });
    when(() => host.access).thenAnswer((_) => access);
    when(() => host.catalog).thenReturn(null);
    when(() => controller.host).thenReturn(host);
    when(() => controller.client).thenReturn(client);
    when(() => controller.session).thenReturn(
      SessionSummary.fromJson({
        'id': 's',
        'agent': 'codex',
        'title': 'Fixture',
      }),
    );
    when(() => controller.live).thenAnswer((_) => live);
    when(() => controller.canControl).thenReturn(true);
    when(() => controller.valid).thenReturn(true);
    when(() => controller.acting).thenReturn(false);
    when(() => controller.error).thenReturn(null);
    when(() => controller.pending).thenReturn([]);
    when(() => controller.capabilities).thenReturn(
      SessionCapabilities.fromJson({
        'sessionId': 's',
        'features': {
          for (final action in [
            'settings',
            'queue-add',
            'queue-update',
            'queue-delete',
            'queue-reorder',
            'queue-pause',
            'queue-resume',
            'steer',
            'resume',
            'fork',
            'goal-set',
          ])
            action: {'available': true},
        },
      }),
    );
    when(() => controller.refreshCapabilities()).thenAnswer((_) async {});
    when(() => client.supportsControl).thenReturn(true);
    when(
      () => client.sessionQueue('s', agent: 'codex'),
    ).thenAnswer((_) async => SessionQueue.fromJson({'data': []}));
    when(
      () => client.sessionSettings('s', agent: 'codex'),
    ).thenAnswer((_) async => settings());
  });

  test('live revision, capability and permission changes close controls', () {
    expect(
      advancedActionAvailable(controller, 'settings', readRevision: 1),
      isTrue,
    );
    expect(
      advancedActionAvailable(controller, 'settings', readRevision: 0),
      isFalse,
    );
    expect(advancedActionAvailable(controller, 'unadvertised'), isFalse);
    live = live.merge({'status': 'running'});
    expect(advancedActionAvailable(controller, 'settings'), isFalse);
    live = live.merge({'activity': 'compacting'});
    expect(advancedActionAvailable(controller, 'steer'), isFalse);
    expect(advancedActionAvailable(controller, 'queue-add'), isTrue);
    access = Access.fromJson({
      'experimentalEnabled': true,
      'device': {'manage': true, 'organize': false, 'advancedControl': true},
    });
    expect(advancedActionAvailable(controller, 'fork'), isFalse);
    expect(
      advancedActionAvailable(controller, 'resume'),
      isFalse,
    ); // compacting
    live = live.merge({'activity': null});
    expect(advancedActionAvailable(controller, 'resume'), isTrue);
  });
  test('Codex cannot use Claude queue pause and resume', () {
    expect(advancedActionAvailable(controller, 'queue-pause'), isFalse);
    when(
      () => controller.session,
    ).thenReturn(SessionSummary.fromJson({'id': 's', 'agent': 'claude-code'}));
    expect(advancedActionAvailable(controller, 'queue-pause'), isTrue);
  });
  test(
    'settings only sends edited writable fields, and resets invalid effort',
    () {
      final draft = AdvancedSettingsDraft(settings(), claude: false);
      expect(draft.parameters(), isEmpty);
      draft.setModel('m2');
      expect(draft.parameters(), {'model': 'm2', 'effort': 'low'});
      final readOnly = AdvancedSettingsDraft(
        SessionSettings.fromJson({
          ...settings().json,
          'writable': {
            'model': {'available': false},
            'effort': {'available': false},
          },
        }),
        claude: false,
      )..setModel('m2');
      expect(readOnly.parameters(), isEmpty);
    },
  );
  test('Claude can inherit effort without exposing bypass permissions', () {
    final draft = AdvancedSettingsDraft(settings(), claude: true)
      ..effort = ''
      ..permission = 'bypassPermissions'
      ..edited.addAll(['effort', 'permissionMode']);
    expect(draft.parameters(), {'effort': null});
    final codex = AdvancedSettingsDraft(settings(), claude: false)
      ..effort = ''
      ..edited.add('effort');
    expect(codex.parameters(), isEmpty);
  });
  test('advanced copy uses the four app locales', () {
    expect(
      lookupAppLocalizations(const Locale('en')).reloadDraft,
      'Reload form',
    );
    expect(
      lookupAppLocalizations(
        const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'),
      ).reloadDraft,
      '重新載入表單',
    );
    expect(lookupAppLocalizations(const Locale('zh')).reloadDraft, '重新加载表单');
    expect(
      lookupAppLocalizations(const Locale('ja')).reloadDraft,
      'フォームを再読み込み',
    );
  });
  testWidgets(
    'managed reconciliation remains reachable while normal controls are uncertain',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(800, 1800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      live = live.merge({
        'executionMode': 'codex-managed',
        'status': 'unknown',
      });
      when(() => controller.canControl).thenReturn(false);
      when(
        () => controller.reconcileManaged(),
      ).thenAnswer((_) async => ControlResult.fromJson({'reconciled': false}));
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: AdvancedScreen(controller: controller),
        ),
      );
      await tester.pumpAndSettle();
      final reconcile = find.byKey(const ValueKey('managed-reconcile'));
      await tester.ensureVisible(reconcile);
      await tester.tap(reconcile);
      await tester.pumpAndSettle();
      verify(() => controller.reconcileManaged()).called(1);
      verifyNever(() => controller.run(any()));
      expect(
        find.text(
          'The host cannot confirm the previous execution yet. Do not resend it',
        ),
        findsOneWidget,
      );
      expect(find.text('Execution state verified'), findsNothing);
      when(
        () => controller.reconcileManaged(),
      ).thenAnswer((_) async => ControlResult.fromJson({'reconciled': true}));
      await tester.ensureVisible(reconcile);
      await tester.tap(reconcile);
      await tester.pumpAndSettle();
      expect(find.text('Execution state verified'), findsOneWidget);
      access = Access.fromJson({
        'status': 'approved',
        'experimentalEnabled': true,
        'device': {'manage': false},
      });
      controller.changes.notifyListeners();
      await tester.pumpAndSettle();
      expect(reconcile, findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
  testWidgets(
    'an open settings draft becomes unsendable after live state changes',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showSessionSettings(context, controller),
                child: const Text('Open settings'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open settings'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Model One'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Model Two').last);
      await tester.pumpAndSettle();
      expect(sheetActionEnabled(tester, 'settings-save'), isTrue);
      live = live.merge({'revision': 2});
      controller.changes.notifyListeners();
      await tester.pump();
      expect(
        find.text(
          'The conversation changed. Reload this form before submitting',
        ),
        findsWidgets,
      );
      expect(sheetActionEnabled(tester, 'settings-save'), isFalse);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
  testWidgets(
    'queue reorder sends pending IDs and attached text remains protected',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(800, 1800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      when(() => client.sessionQueue('s', agent: 'codex')).thenAnswer(
        (_) async => SessionQueue.fromJson({
          'data': [
            {'id': 'executing', 'text': 'Running', 'status': 'running'},
            {'id': 'first', 'text': 'Has attachment', 'hasAttachments': true},
            {'id': 'second', 'text': 'Second pending'},
          ],
        }),
      );
      when(() => controller.run(any())).thenAnswer(
        (invocation) =>
            (invocation.positionalArguments.single
                as Future<ControlResult> Function(ControlContext))(_ctx),
      );
      when(
        () => client.sessionAction(
          'queue-reorder',
          any(),
          agent: 'codex',
          parameters: any(named: 'parameters'),
        ),
      ).thenAnswer((_) async => ControlResult.fromJson({'accepted': true}));
      final controls = ConversationControls(controller);
      addTearDown(controls.dispose);
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showQueueSheet(context, controls),
                child: const Text('Open queue'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open queue'));
      await tester.pumpAndSettle();
      final edits = tester
          .widgetList<OutlinedButton>(
            find.widgetWithText(OutlinedButton, 'Edit'),
          )
          .toList();
      expect(edits[0].onPressed, isNull);
      expect(edits[1].onPressed, isNull);
      expect(edits[2].onPressed, isNotNull);
      await tester.tap(find.widgetWithText(OutlinedButton, 'Move up'));
      await tester.pumpAndSettle();
      final captured = verify(
        () => client.sessionAction(
          'queue-reorder',
          _ctx,
          agent: 'codex',
          parameters: captureAny(named: 'parameters'),
        ),
      ).captured.single;
      expect(captured, {
        'queuedSubmissionIds': ['second', 'first'],
      });
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
