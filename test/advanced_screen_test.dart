import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/conversations/advanced_screen.dart';
import 'package:agentkib_remote/conversations/advanced_strings.dart';
import 'package:agentkib_remote/conversations/conversation_controller.dart';
import 'package:agentkib_remote/conversations/conversation_controls.dart';
import 'package:agentkib_remote/conversations/conversation_screen.dart'
    show ResourcePicker;
import 'package:agentkib_remote/conversations/queue_sheet.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:agentkib_remote/ui/pickers.dart';
import 'package:agentkib_remote/ui/sheets.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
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
  late int queueChanges;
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
    when(() => controller.title).thenAnswer((_) => controller.session.title);
    when(() => controller.live).thenAnswer((_) => live);
    queueChanges = 0;
    when(() => controller.queueChanges).thenAnswer((_) => queueChanges);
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
  testWidgets('DeepSeek Harness settings offer only the model and its effort', (
    tester,
  ) async {
    when(() => controller.session).thenReturn(
      SessionSummary.fromJson({
        'id': 's',
        'agent': 'deepseek-harness',
        'title': 'Fixture',
      }),
    );
    when(
      () => client.sessionSettings('s', agent: 'deepseek-harness'),
    ).thenAnswer((_) async => settings());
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
    Finder row(String field) => find.byWidgetPredicate(
      (widget) =>
          widget is AppPickerRow && '${widget.key}'.contains("'$field:"),
    );
    expect(row('model'), findsOneWidget);
    for (final field in ['policy', 'mode', 'serviceTier', 'permissionMode']) {
      expect(row(field), findsNothing, reason: field);
    }
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
  testWidgets(
    'DeepSeek Harness permission presets change during a turn; the model waits',
    (tester) async {
      when(() => controller.session).thenReturn(
        SessionSummary.fromJson({
          'id': 's',
          'agent': 'deepseek-harness',
          'title': 'Fixture',
        }),
      );
      live = live.merge({'status': 'running'});
      const busy = {'available': false, 'reason': 'session-busy'};
      when(
        () => client.sessionSettings('s', agent: 'deepseek-harness'),
      ).thenAnswer(
        (_) async => SessionSettings.fromJson({
          'sessionId': 's',
          'available': true,
          'revision': 1,
          'current': {
            'modelId': 'm1',
            'effort': 'high',
            'policyId': 'workspace-write',
          },
          'writable': {
            'model': busy,
            'effort': busy,
            'policy': {'available': true},
          },
          'options': {
            'models': [
              {
                'id': 'm1',
                'name': 'Model One',
                'efforts': ['high', 'low'],
              },
            ],
            'policies': [
              {'id': 'read-only', 'name': 'Read only · ask when needed'},
              {
                'id': 'workspace-write',
                'name': 'Workspace write · ask when needed',
              },
            ],
          },
        }),
      );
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
      AppPickerRow<String> row(String field) => tester.widget(
        find.byWidgetPredicate(
          (widget) =>
              widget is AppPickerRow && '${widget.key}'.contains("'$field:"),
        ),
      );
      expect(row('policy').onChanged, isNotNull);
      expect(row('model').onChanged, isNull);
      expect(
        find.text(
          'The model and reasoning effort can be changed when the conversation is idle',
        ),
        findsOneWidget,
      );
      expect(
        find.text('Settings can be changed when the conversation is idle'),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
  testWidgets('the permission menu writes the chosen permission at once', (
    tester,
  ) async {
    when(() => controller.session).thenReturn(
      SessionSummary.fromJson({
        'id': 's',
        'agent': 'claude-code',
        'title': 'Fixture',
      }),
    );
    when(
      () => client.sessionSettings('s', agent: 'claude-code'),
    ).thenAnswer((_) async => settings());
    when(() => controller.refreshSettings()).thenAnswer((_) async {});
    when(() => controller.run(any())).thenAnswer(
      (invocation) =>
          (invocation.positionalArguments.single
              as Future<ControlResult> Function(ControlContext))(_ctx),
    );
    when(
      () => client.sessionAction(
        'settings',
        any(),
        agent: 'claude-code',
        parameters: any(named: 'parameters'),
      ),
    ).thenAnswer((_) async => ControlResult.fromJson({'accepted': true}));
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () =>
                  chooseSessionPermission(context, context, controller),
              child: const Text('Permission'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Permission'));
    await tester.pumpAndSettle();
    // Claude's modes as in the settings sheet; bypassing is not offered.
    expect(find.text('bypassPermissions'), findsNothing);
    await tester.tap(find.text('plan').last);
    await tester.pumpAndSettle();
    verify(
      () => client.sessionAction(
        'settings',
        any(),
        agent: 'claude-code',
        parameters: {'permissionMode': 'plan'},
      ),
    ).called(1);
    verify(() => controller.refreshSettings()).called(1);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
  testWidgets('a model that offers no reasoning effort shows no effort row', (
    tester,
  ) async {
    // A choice is written at once; the form then shows what the computer
    // reports, here the model just chosen.
    var current = 'm0';
    when(() => controller.run(any())).thenAnswer(
      (invocation) =>
          (invocation.positionalArguments.single
              as Future<ControlResult> Function(ControlContext))(_ctx),
    );
    when(
      () => client.sessionAction(
        'settings',
        any(),
        agent: 'codex',
        parameters: any(named: 'parameters'),
      ),
    ).thenAnswer((_) async {
      current = 'm1';
      return ControlResult.fromJson({'accepted': true});
    });
    when(() => client.sessionSettings('s', agent: 'codex')).thenAnswer(
      (_) async => SessionSettings.fromJson({
        'sessionId': 's',
        'available': true,
        'revision': 1,
        'current': {'modelId': current},
        'writable': {
          'model': {'available': true},
          'effort': {'available': true},
        },
        'options': {
          'models': [
            {'id': 'm0', 'name': 'Model Zero', 'efforts': []},
            {
              'id': 'm1',
              'name': 'Model One',
              'efforts': ['high', 'low'],
            },
          ],
        },
      }),
    );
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
    expect(find.text('Model Zero'), findsOneWidget);
    expect(find.text('Reasoning effort'), findsNothing);
    await tester.tap(find.text('Model Zero'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Model One').last);
    await tester.pumpAndSettle();
    expect(find.text('Reasoning effort'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
  testWidgets(
    'an open settings sheet locks its choices after live state changes',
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
      AppPickerRow<String> model() => tester.widget(
        find.byWidgetPredicate(
          (widget) =>
              widget is AppPickerRow && '${widget.key}'.contains("'model:"),
        ),
      );
      expect(model().onChanged, isNotNull);
      live = live.merge({'revision': 2});
      controller.changes.notifyListeners();
      await tester.pump();
      expect(
        find.text(
          'The conversation changed. Reload this form before submitting',
        ),
        findsWidgets,
      );
      // Each choice is written when made: a changed conversation locks them.
      expect(model().onChanged, isNull);
      expect(find.byKey(const ValueKey('settings-save')), findsNothing);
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
      IconButton button(String key) =>
          tester.widget<IconButton>(find.byKey(ValueKey(key)));
      // The running item and the item with attachments cannot be edited.
      expect(button('queue-edit-1').onPressed, isNull);
      expect(button('queue-edit-2').onPressed, isNull);
      expect(button('queue-edit-3').onPressed, isNotNull);
      expect(
        find.text('Contains attachments; text editing is unavailable'),
        findsOneWidget,
      );
      // Only a pending item after the first pending one moves up.
      expect(button('queue-up-1').onPressed, isNull);
      expect(button('queue-up-2').onPressed, isNull);
      await tester.tap(find.byKey(const ValueKey('queue-up-3')));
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

  testWidgets('the queue is read again when the computer says it changed', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(800, 1800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    var items = [
      {'id': 'first', 'text': 'Run the tests', 'status': 'pending'},
    ];
    when(
      () => client.sessionQueue('s', agent: 'codex'),
    ).thenAnswer((_) async => SessionQueue.fromJson({'data': items}));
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
    expect(find.widgetWithText(AppSheetHeader, '1'), findsOneWidget);
    // The agent reports the removal after the action returned: the revision
    // moves past the one this queue was read at.
    live = live.merge({'revision': 2});
    controller.changes.notifyListeners();
    await tester.pump();
    expect(find.byKey(const ValueKey('queue-stale')), findsOneWidget);
    items = [];
    queueChanges++;
    controller.changes.notifyListeners();
    await tester.pumpAndSettle();
    expect(find.widgetWithText(AppSheetHeader, '0'), findsOneWidget);
    expect(find.byKey(const ValueKey('queue-stale')), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('the goal shows its status and budget and asks before clearing', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(400, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    when(() => controller.capabilities).thenReturn(
      SessionCapabilities.fromJson({
        'sessionId': 's',
        'features': {
          for (final action in ['goal-set', 'goal-pause', 'goal-clear'])
            action: {'available': true},
        },
      }),
    );
    var reads = 0;
    when(() => client.sessionGoals('s', agent: 'codex')).thenAnswer((_) async {
      reads++;
      return SessionGoalState.fromJson({
        'sessionId': 's',
        'available': true,
        'revision': live.revision,
        'goal': {
          'objective': 'Ship the redesign',
          'status': 'active',
          'tokenBudget': 50000,
          'tokensUsed': 18400,
        },
        'actions': {
          for (final action in ['set', 'pause', 'clear'])
            action: {'available': true},
        },
      });
    });
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showGoalSheet(context, controller),
              child: const Text('Open goal'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open goal'));
    await tester.pumpAndSettle();
    expect(find.text('Active'), findsOneWidget);
    expect(find.text('18.4K of 50K tokens used'), findsOneWidget);
    expect(find.text('37%'), findsOneWidget);
    expect(find.byKey(const ValueKey('goal-pause')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('goal-clear')));
    await tester.pumpAndSettle();
    expect(
      find.text('Clear this goal? This does not delete the conversation'),
      findsOneWidget,
    );
    await tester.tap(find.text('Cancel').last);
    await tester.pumpAndSettle();
    verifyNever(() => controller.run(any()));
    // A form nobody edited follows the conversation, as on the web and desktop.
    live = live.merge({'revision': 2});
    controller.changes.notifyListeners();
    await tester.pumpAndSettle();
    expect(reads, 2);
    expect(find.byKey(const ValueKey('goal-stale')), findsNothing);
    // An edited one keeps its draft and says the conversation changed.
    await tester.enterText(
      find.byKey(const ValueKey('goal-objective')),
      'Ship the new redesign',
    );
    live = live.merge({'revision': 3});
    controller.changes.notifyListeners();
    await tester.pump();
    expect(reads, 2);
    expect(find.byKey(const ValueKey('goal-stale')), findsOneWidget);
    expect(sheetActionEnabled(tester, 'goal-save'), isFalse);
    await tester.tap(find.byKey(const ValueKey('goal-reload')));
    await tester.pumpAndSettle();
    expect(reads, 3);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'a DeepSeek Harness goal shows its rounds and takes no token budget',
    (tester) async {
      when(() => controller.session).thenReturn(
        SessionSummary.fromJson({
          'id': 's',
          'agent': 'deepseek-harness',
          'title': 'Fixture',
        }),
      );
      when(
        () => client.sessionGoals('s', agent: 'deepseek-harness'),
      ).thenAnswer(
        (_) async => SessionGoalState.fromJson({
          'sessionId': 's',
          'available': true,
          'revision': 1,
          'budget': 'rounds',
          'goal': {
            'objective': 'Ship the release',
            'status': 'blocked',
            'rounds': {'used': 3, 'limit': 256},
            'detail': 'Which branch should I release from?',
          },
          'actions': {
            for (final action in ['set', 'resume', 'clear'])
              action: {'available': true},
          },
        }),
      );
      when(() => controller.run(any())).thenAnswer(
        (invocation) =>
            (invocation.positionalArguments.single
                as Future<ControlResult> Function(ControlContext))(_ctx),
      );
      when(
        () => client.sessionAction(
          'goal-set',
          any(),
          agent: 'deepseek-harness',
          parameters: any(named: 'parameters'),
        ),
      ).thenAnswer((_) async => ControlResult.fromJson({'accepted': true}));
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showGoalSheet(context, controller),
                child: const Text('Open goal'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open goal'));
      await tester.pumpAndSettle();
      expect(find.text('3 of 256 rounds started'), findsOneWidget);
      expect(find.text('Which branch should I release from?'), findsOneWidget);
      // DSH bounds a goal by rounds, so there is no token budget to set.
      expect(find.byKey(const ValueKey('goal-budget')), findsNothing);
      expect(find.byKey(const ValueKey('goal-resume')), findsOneWidget);
      await tester.enterText(
        find.byKey(const ValueKey('goal-objective')),
        'Ship 1.0',
      );
      await tester.pump();
      await tapSheetAction(tester, 'goal-save');
      await tester.pumpAndSettle();
      final parameters =
          verify(
                () => client.sessionAction(
                  'goal-set',
                  any(),
                  agent: 'deepseek-harness',
                  parameters: captureAny(named: 'parameters'),
                ),
              ).captured.single
              as JsonMap;
      expect(parameters, {
        'objective': 'Ship 1.0',
        'intent': 'update',
        'tokenBudget': null,
      });
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('taking control waits until the handoff is ticked', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(400, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    when(
      () => client.managedOptions(agent: 'codex'),
    ).thenAnswer((_) async => ManagedOptions.fromJson({'available': true}));
    when(() => controller.run(any())).thenAnswer(
      (invocation) =>
          (invocation.positionalArguments.single
              as Future<ControlResult> Function(ControlContext))(_ctx),
    );
    when(
      () => client.managedAction(
        any(),
        agent: any(named: 'agent'),
        sessionId: any(named: 'sessionId'),
        expectedRevision: any(named: 'expectedRevision'),
        handoffConfirmed: any(named: 'handoffConfirmed'),
        handoffFingerprint: any(named: 'handoffFingerprint'),
      ),
    ).thenAnswer((_) async => ControlResult.fromJson({'accepted': true}));
    when(() => controller.initialize()).thenAnswer((_) async {});
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: AdvancedScreen(controller: controller),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('The original client controls execution'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('managed-adopt')));
    await tester.pumpAndSettle();
    expect(sheetActionEnabled(tester, 'takeover-confirm'), isFalse);
    expect(
      find.text(
        'I have ended the current turn, handled approvals and background commands, and closed the original execution client',
      ),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('takeover-check')));
    await tester.pumpAndSettle();
    expect(sheetActionEnabled(tester, 'takeover-confirm'), isTrue);
    await tapSheetAction(tester, 'takeover-confirm');
    await tester.pumpAndSettle();
    final confirmed = verify(
      () => client.managedAction(
        'adopt',
        agent: 'codex',
        sessionId: 's',
        expectedRevision: 1,
        handoffConfirmed: captureAny(named: 'handoffConfirmed'),
        handoffFingerprint: any(named: 'handoffFingerprint'),
      ),
    ).captured.single;
    expect(confirmed, isTrue);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a paused Claude queue resumes from its header and adds text', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(400, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    when(() => controller.session).thenReturn(
      SessionSummary.fromJson({
        'id': 's',
        'agent': 'claude-code',
        'title': 'Fixture',
      }),
    );
    when(() => client.sessionQueue('s', agent: 'claude-code')).thenAnswer(
      (_) async => SessionQueue.fromJson({
        'paused': true,
        'data': [
          {'id': 'first', 'text': 'Sort the component table'},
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
        any(),
        any(),
        agent: 'claude-code',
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
    expect(find.widgetWithText(AppSheetHeader, '1'), findsOneWidget);
    expect(find.byKey(const ValueKey('queue-paused')), findsOneWidget);
    expect(find.byKey(const ValueKey('queue-resume')), findsOneWidget);
    expect(find.byKey(const ValueKey('queue-start')), findsNothing);
    expect(sheetActionEnabled(tester, 'queue-add'), isFalse);
    await tester.enterText(
      find.byKey(const ValueKey('queue-draft')),
      'Run the tests',
    );
    await tester.pump();
    expect(sheetActionEnabled(tester, 'queue-add'), isTrue);
    await tapSheetAction(tester, 'queue-add');
    await tester.pumpAndSettle();
    final sent = verify(
      () => client.sessionAction(
        'queue-add',
        _ctx,
        agent: 'claude-code',
        parameters: captureAny(named: 'parameters'),
      ),
    ).captured.single;
    expect(sent, {'text': 'Run the tests'});
    expect(
      tester
          .widget<TextFormField>(find.byKey(const ValueKey('queue-draft')))
          .controller!
          .text,
      isEmpty,
    );
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('resources are chosen a folder at a time and added together', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(400, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    when(() => controller.capabilities).thenReturn(
      SessionCapabilities.fromJson({
        'sessionId': 's',
        'features': {
          'resources': {'available': true},
        },
      }),
    );
    when(() => controller.resourceIds).thenReturn([]);
    when(() => controller.toggleResource(any())).thenReturn(null);
    when(
      () => client.sessionResources(
        's',
        agent: 'codex',
        directoryId: any(named: 'directoryId'),
      ),
    ).thenAnswer((invocation) async {
      final directory = invocation.namedArguments[#directoryId] as String?;
      return SessionResources.fromJson({
        'sessionId': 's',
        'revision': 1,
        if (directory != null) 'parentId': 'root',
        'resources': directory == null
            ? [
                {
                  'id': 'dir-lib',
                  'name': 'lib',
                  'kind': 'directory',
                  'navigationId': 'lib',
                  'available': true,
                },
              ]
            : [
                {
                  'id': 'file-chrome',
                  'name': 'chrome.dart',
                  'kind': 'file',
                  'available': true,
                },
                {
                  'id': 'file-icon',
                  'name': 'icon.psd',
                  'kind': 'file',
                  'available': false,
                },
              ],
      });
    });
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: ResourcePicker(controller: controller),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('0 selected'), findsOneWidget);
    await tester.tap(find.text('lib'));
    await tester.pumpAndSettle();
    expect(find.text('Parent folder'), findsOneWidget);
    expect(
      find.text('This host does not support this operation'),
      findsOneWidget,
    );
    await tester.tap(find.text('icon.psd'));
    await tester.tap(find.text('chrome.dart'));
    await tester.pumpAndSettle();
    expect(find.text('1 selected'), findsOneWidget);
    verifyNever(() => controller.toggleResource(any()));
    tester
        .widget<LiquidGlassButton>(find.byKey(const ValueKey('resources-add')))
        .onPressed!();
    await tester.pumpAndSettle();
    verify(() => controller.toggleResource('file-chrome')).called(1);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  test('execution modes read as who runs the conversation', () {
    final s = lookupAppLocalizations(const Locale('en'));
    for (final mode in ['codex-follower', 'claude-follower']) {
      expect(s.executionModeName(mode), s.executionModeFollower);
    }
    for (final mode in ['codex-managed', 'claude-managed', 'acp-managed']) {
      expect(s.executionModeName(mode), s.executionModeManaged);
    }
    expect(s.executionModeName('managed-resume'), s.executionModeResume);
    // A mode the app does not know stays as the host names it.
    expect(s.executionModeName('future-mode'), 'future-mode');
  });

  for (final locale in const [
    Locale('en'),
    Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hans'),
    Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'),
    Locale('ja'),
  ]) {
    testWidgets(
      'session controls fit 320 wide at 1.8x in ${locale.toLanguageTag()}',
      (tester) async {
        tester.view.physicalSize = const Size(320, 640);
        tester.view.devicePixelRatio = 1;
        tester.platformDispatcher.textScaleFactorTestValue = 1.8;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        live = live.merge({'executionMode': 'codex-managed'});
        when(() => controller.capabilities).thenReturn(
          SessionCapabilities.fromJson({
            'sessionId': 's',
            'executionMode': 'codex-managed',
            'status': 'idle',
            'features': {
              'fork': {'available': false, 'reason': 'Turn this on first'},
              'settings': {'available': false},
              'inspect': {'available': true},
            },
          }),
        );
        await tester.pumpWidget(
          MaterialApp(
            locale: locale,
            supportedLocales: const [
              Locale('en'),
              Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hans'),
              Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'),
              Locale('ja'),
            ],
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            home: AdvancedScreen(controller: controller),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('managed-release')), findsOneWidget);
        // The mode reads as who runs the conversation, not the host's value.
        expect(
          find.text(
            lookupAppLocalizations(locale).executionModeManaged,
            skipOffstage: false,
          ),
          findsOneWidget,
        );
        expect(find.text('codex-managed', skipOffstage: false), findsNothing);
        await tester.ensureVisible(
          find.byKey(const ValueKey('unavailable-actions')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('unavailable-actions')));
        await tester.pumpAndSettle();
        // The reasons open below the row, past the bottom at this size.
        expect(
          find.text('Turn this on first', skipOffstage: false),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }
}
