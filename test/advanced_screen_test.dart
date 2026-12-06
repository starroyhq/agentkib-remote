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
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'support/sheet_actions.dart';
import 'package:agentkib_remote/l10n/app_localizations.dart';

class _Host extends Mock implements HostRepository {}

class _Client extends Mock implements AgentKibClient {}

class _Controller extends Mock implements ConversationController {
  @override
  bool get stagesModelChoice => false;

  @override
  SessionSettings? get composerModelSettings => this.settings;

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
  test('effort labels match the desktop vocabulary in all four locales', () {
    const labels = {
      'en': ('Extra high', 'Max'),
      'ja': ('超高', '最大'),
      'zh': ('极高', '最高'),
      'zh-Hant': ('極高', '最高'),
    };
    for (final locale in AppLocalizations.supportedLocales) {
      final strings = lookupAppLocalizations(locale);
      expect((
        strings.effortXhigh,
        strings.effortMax,
      ), labels[locale.toLanguageTag()]);
    }
  });

  test(
    'effort uses observations and advertised defaults for the same model',
    () {
      SessionSettings from({
        Map<String, Object?> current = const {'modelId': 'm2'},
        Map<String, Object?>? selected,
        List<String> efforts = const ['low'],
      }) => SessionSettings.fromJson({
        ...settings().json,
        'current': current,
        'selected': ?selected,
        'options': {
          'models': [
            settings().options.models.first.json,
            {...settings().options.models.last.json, 'efforts': efforts},
          ],
        },
      });
      expect(composerModelDisplay(from(), terminalClaude: false), (
        model: 'Model Two',
        effort: null,
        defaultEffort: 'low',
      ));
      expect(composerModelDisplay(from(), terminalClaude: true), (
        model: 'Model Two',
        effort: null,
        defaultEffort: null,
      ));
      expect(composerModelDisplay(from(efforts: []), terminalClaude: false), (
        model: 'Model Two',
        effort: null,
        defaultEffort: null,
      ));
      const current = {'modelId': 'm2', 'effort': 'high'};
      expect(
        composerModelDisplay(
          from(current: current, selected: {'modelId': 'm2'}),
          terminalClaude: false,
        ).effort,
        'high',
      );
      expect(
        composerModelDisplay(
          from(current: current, selected: {'modelId': 'm2', 'effort': null}),
          terminalClaude: false,
        ),
        (model: 'Model Two', effort: null, defaultEffort: 'low'),
      );
    },
  );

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
    when(() => controller.connected).thenReturn(true);
    when(() => controller.valid).thenReturn(true);
    when(() => controller.acting).thenReturn(false);
    when(() => controller.reconciling).thenReturn(false);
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

  Future<void> openComposerSheet(
    WidgetTester tester,
    SessionSettingsPanel panel,
  ) async {
    const size = Size(320, 640);
    await tester.binding.setSurfaceSize(size);
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () =>
                  showSessionSettings(context, controller, panel: panel),
              child: const Text('Open composer settings'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open composer settings'));
    await tester.pumpAndSettle();
  }

  testWidgets(
    'composer approval shows only host presets and saves one policy',
    (tester) async {
      const policy = 'full-access-on-request';
      final projected = SessionSettings.fromJson({
        ...settings().json,
        'current': {
          ...settings().current.json,
          'policyId': 'workspace-write-on-request',
        },
        'options': {
          ...settings().options.json,
          'policies': [
            {'id': 'workspace-write-on-request'},
            {'id': policy},
            {'id': 'workspace-write-auto-review', 'available': false},
          ],
        },
      });
      when(
        () => client.sessionSettings('s', agent: 'codex'),
      ).thenAnswer((_) async => projected);
      when(() => controller.refreshSettings()).thenAnswer((_) async {});
      when(() => controller.run(any())).thenAnswer(
        (invocation) =>
            (invocation.positionalArguments.single
                as Future<ControlResult> Function(ControlContext))(_ctx),
      );
      when(
        () => client.sessionAction(
          'settings',
          _ctx,
          parameters: {'policyId': policy},
        ),
      ).thenAnswer((_) async => ControlResult.fromJson({'accepted': true}));

      await openComposerSheet(tester, SessionSettingsPanel.approval);
      final sheet = find.byKey(const ValueKey('composer-approval-sheet'));
      expect(find.text('Approval mode'), findsOneWidget);
      expect(tester.getSize(sheet).height, lessThanOrEqualTo(320));
      expect(find.text('Ask for approval'), findsOneWidget);
      expect(find.text('Approve for me'), findsOneWidget);
      expect(find.text('Custom (config.toml)'), findsNothing);
      expect(find.text('Model'), findsNothing);
      expect(
        tester.getTopLeft(find.text('Approve for me')).dy,
        lessThan(tester.getTopLeft(find.text('Full access')).dy),
      );

      await tester.tap(find.text('Approve for me'));
      await tester.pumpAndSettle();
      verifyNever(() => controller.run(any()));
      expect(sheet, findsOneWidget);
      await tester.tap(find.text('Full access'));
      await tester.pumpAndSettle();
      verify(
        () => client.sessionAction(
          'settings',
          _ctx,
          parameters: {'policyId': policy},
        ),
      ).called(1);
      expect(sheet, findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  for (final agent in ['codex', 'claude-code', 'devin']) {
    testWidgets(
      'composer model panel offers stand-alone speed only on Codex ($agent)',
      (tester) async {
        when(() => controller.session).thenReturn(
          SessionSummary.fromJson({
            'id': 's',
            'agent': agent,
            'title': 'Fixture',
          }),
        );
        when(() => controller.refreshSettings()).thenAnswer((_) async {});
        when(() => client.sessionSettings('s', agent: agent)).thenAnswer(
          (_) async => SessionSettings.fromJson({
            ...settings().json,
            'current': {
              ...settings().current.json,
              'serviceTierId': 'standard',
            },
            'options': {
              ...settings().options.json,
              'models': [
                {
                  ...settings().options.models.first.json,
                  'serviceTierIds': ['standard', 'priority'],
                },
                settings().options.models.last.json,
              ],
              'serviceTiers': [
                {'id': 'standard'},
                {'id': 'priority'},
                {'id': 'ultrafast'},
              ],
            },
          }),
        );
        await openComposerSheet(tester, SessionSettingsPanel.model);
        final sheet = find.byKey(const ValueKey('composer-model-sheet'));
        expect(find.text('Advanced'), findsOneWidget);
        expect(find.text('Model'), findsOneWidget);
        expect(
          find.text('Reasoning effort'),
          agent == 'devin' ? findsNothing : findsOneWidget,
        );
        expect(find.text('Approval mode'), findsNothing);
        expect(tester.getSize(sheet).height, lessThanOrEqualTo(320));
        if (agent == 'codex') {
          expect(find.text('Speed'), findsOneWidget);
          await tester.ensureVisible(find.text('Standard'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Standard'));
          await tester.pumpAndSettle();
          expect(find.text('Fast'), findsOneWidget);
          expect(find.text('Ultrafast'), findsNothing);
        } else {
          expect(find.text('Speed'), findsNothing);
        }
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  testWidgets(
    'composer model sheet turns off Codex fast speed without resetting the model',
    (tester) async {
      live = live.merge({'executionMode': 'codex-managed'});
      final projected = SessionSettings.fromJson({
        ...settings().json,
        'current': {...settings().current.json, 'serviceTierId': 'priority'},
        'options': {
          ...settings().options.json,
          'models': [
            {
              ...settings().options.models.first.json,
              'serviceTierIds': ['priority'],
            },
            settings().options.models.last.json,
          ],
          'serviceTiers': [
            {'id': 'priority'},
          ],
        },
      });
      when(
        () => client.sessionSettings('s', agent: 'codex'),
      ).thenAnswer((_) async => projected);
      when(() => controller.refreshSettings()).thenAnswer((_) async {});
      when(() => controller.run(any())).thenAnswer(
        (invocation) =>
            (invocation.positionalArguments.single
                as Future<ControlResult> Function(ControlContext))(_ctx),
      );
      when(
        () => client.sessionAction(
          'settings',
          _ctx,
          parameters: {'serviceTierId': null},
        ),
      ).thenAnswer((_) async => ControlResult.fromJson({'accepted': true}));

      await openComposerSheet(tester, SessionSettingsPanel.model);
      await tester.ensureVisible(find.text('Fast'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Fast').hitTestable());
      await tester.pumpAndSettle();
      await tester.tap(find.text('Standard').hitTestable());
      await tester.pumpAndSettle();
      await tapSheetAction(tester, 'settings-save');
      await tester.pumpAndSettle();
      verify(
        () => client.sessionAction(
          'settings',
          _ctx,
          parameters: {'serviceTierId': null},
        ),
      ).called(1);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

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
    'U118: advanced screen shows passive status without manual managed reconciliation button',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(800, 1800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      live = live.merge({
        'executionMode': 'codex-managed',
        'status': 'unknown',
      });
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: AdvancedScreen(controller: controller),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('managed-reconcile')), findsNothing);
      expect(find.text('Verification failed'), findsNothing);
      expect(find.text('Execution state verified'), findsNothing);
      verifyNever(() => controller.reconcileManaged());
      verifyNever(() => controller.run(any()));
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
        findsNothing,
      );
      expect(
        find.text('Settings can be changed when the conversation is idle'),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
  testWidgets('a model that offers no reasoning effort shows no effort row', (
    tester,
  ) async {
    when(() => client.sessionSettings('s', agent: 'codex')).thenAnswer(
      (_) async => SessionSettings.fromJson({
        'sessionId': 's',
        'available': true,
        'revision': 1,
        'current': {'modelId': 'm0'},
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
    'an open settings draft waits for matching settings and keeps unsent edits',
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
      expect(find.text('Conversation updated'), findsWidgets);
      expect(sheetActionEnabled(tester, 'settings-save'), isFalse);
      expect(find.text('Reload form'), findsNothing);
      when(() => controller.settings).thenReturn(
        SessionSettings.fromJson({...settings().json, 'revision': 2}),
      );
      controller.changes.notifyListeners();
      await tester.pumpAndSettle();
      expect(find.text('Conversation updated'), findsNothing);
      expect(find.text('Model Two'), findsOneWidget);
      expect(sheetActionEnabled(tester, 'settings-save'), isTrue);

      // The device lost write access to its edited fields. Keep them visible,
      // but exclude them from a new save.
      when(() => controller.settings).thenReturn(
        SessionSettings.fromJson({
          ...settings().json,
          'revision': 2,
          'writable': {
            'model': {'available': false},
            'effort': {'available': false},
          },
        }),
      );
      controller.changes.notifyListeners();
      await tester.pumpAndSettle();
      expect(find.text('Model Two'), findsOneWidget);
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
      IconButton button(String key) =>
          tester.widget<IconButton>(find.byKey(ValueKey(key)));
      // The running item and the item with attachments cannot be edited.
      expect(button('queue-edit-1').onPressed, isNull);
      expect(button('queue-edit-2').onPressed, isNull);
      expect(button('queue-edit-3').onPressed, isNotNull);
      expect(find.text('With attachments'), findsOneWidget);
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
    expect(find.text('Queue · 1'), findsOneWidget);
    // A turn change rechecks the queue even without a queue invalidation.
    live = live.merge({'revision': 2, 'turnId': 'next-turn'});
    controller.changes.notifyListeners();
    await tester.pumpAndSettle();
    expect(find.text('Queue · 1'), findsOneWidget);
    expect(controls.queueRevision, 2);
    expect(find.byKey(const ValueKey('queue-stale')), findsNothing);
    // A queue invalidation still rechecks the list at the same live revision.
    items = [];
    queueChanges++;
    controller.changes.notifyListeners();
    await tester.pumpAndSettle();
    expect(find.text('Queue · 0'), findsOneWidget);
    expect(controls.queueRevision, 2);
    expect(find.byKey(const ValueKey('queue-stale')), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  Future<void> openQueue(WidgetTester tester) async {
    final controls = ConversationControls(controller);
    addTearDown(controls.dispose);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showQueueSheet(context, controls),
              child: const Text('Queue fixture'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Queue fixture'));
    await tester.pumpAndSettle();
  }

  testWidgets('the queue sheet flags only the unknown outcome', (tester) async {
    when(() => client.sessionQueue('s', agent: 'codex')).thenAnswer(
      (_) async => SessionQueue.fromJson({
        'data': [
          {'id': 'q1', 'text': 'Already dispatched', 'status': 'dispatched'},
          {'id': 'q2', 'text': 'Still queued'},
          {'id': 'q3', 'text': 'Unknown outcome', 'status': 'unknown'},
        ],
      }),
    );
    await openQueue(tester);

    Finder statusOf(String id) => find.descendant(
      of: find.byKey(ValueKey('queue-item-$id')),
      matching: find.text('Outcome unconfirmed'),
    );
    expect(find.text('Already dispatched'), findsOneWidget);
    expect(find.text('Still queued'), findsOneWidget);
    expect(statusOf('q1'), findsNothing);
    expect(statusOf('q3'), findsOneWidget);
  });

  test(
    'a declared queue needs live read authority and the current session',
    () async {
      final controls = ConversationControls(controller);
      addTearDown(controls.dispose);
      void report(String sessionId, bool readable) {
        when(() => controller.capabilities).thenReturn(
          SessionCapabilities.fromJson({
            'sessionId': sessionId,
            'provider': {
              'queue': {
                'actions': ['list', 'add'],
              },
            },
            'features': {
              'queue-list': {'available': readable},
              'queue-add': {'available': true},
              'queue-reorder': {'available': true},
            },
          }),
        );
      }

      report('other-session', true);
      expect(controls.queueReadable, isFalse);
      report('s', false);
      expect(controls.queueReadable, isFalse);
      await controls.load(capabilities: false);
      verifyNever(() => client.sessionQueue('s', agent: 'codex'));

      report('s', true);
      expect(controls.queueReadable, isTrue);
      expect(controls.allowed('queue-add'), isTrue);
      expect(controls.allowed('queue-reorder'), isFalse);
      await controls.load(capabilities: false);
      expect(controls.queueFresh, isTrue);
      access = Access.fromJson({
        ...access.json,
        'device': {
          ...access.device!.json,
          'advancedControl': false,
          'send': false,
        },
      });
      controller.changes.notifyListeners();
      expect(controls.queueReadable, isFalse);
      expect(controls.queue, isNull);
    },
  );

  testWidgets('a serial queue pauses, resumes and uses the host item rules', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(330, 1450));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    when(
      () => controller.session,
    ).thenReturn(SessionSummary.fromJson({'id': 's', 'agent': 'devin'}));
    final actions = [
      'list',
      'add',
      'update',
      'delete',
      'reorder',
      'pause',
      'resume',
    ];
    when(() => controller.capabilities).thenReturn(
      SessionCapabilities.fromJson({
        'sessionId': 's',
        'executionMode': 'devin-print',
        'provider': {
          'queue': {'actions': actions},
        },
        'features': {
          for (final action in actions) 'queue-$action': {'available': true},
        },
      }),
    );
    var paused = false;
    when(() => client.sessionQueue('s', agent: 'devin')).thenAnswer(
      (_) async => SessionQueue.fromJson({
        'sessionId': 's',
        'paused': paused,
        'data': [
          {
            'id': 'first',
            'status': 'pending',
            'text': 'Run the narrower layout checks',
          },
          {
            'id': 'fixed',
            'status': 'pending',
            'text': 'Not movable',
            'actions': {
              'reorder': {'available': false},
              'update': {'available': false},
            },
          },
          {
            'id': 'unsure',
            'status': 'unknown',
            'text': 'Result pending verification',
            'actions': {
              'delete': {'available': true},
            },
          },
          {'id': 'next', 'status': 'pending', 'text': 'Check the widgets'},
        ],
      }),
    );
    when(() => controller.run(any())).thenAnswer(
      (call) =>
          (call.positionalArguments.single
              as Future<ControlResult> Function(ControlContext))(_ctx),
    );
    final dispatched = <(String, JsonMap)>[];
    when(
      () => client.sessionAction(
        any(),
        any(),
        agent: 'devin',
        parameters: any(named: 'parameters'),
      ),
    ).thenAnswer((call) async {
      final action = call.positionalArguments.first as String;
      dispatched.add((action, call.namedArguments[#parameters] as JsonMap));
      if (action == 'queue-pause') paused = true;
      if (action == 'queue-resume') paused = false;
      return ControlResult.fromJson({'accepted': true});
    });
    await openQueue(tester);
    IconButton button(String key) =>
        tester.widget<IconButton>(find.byKey(ValueKey(key)));
    expect(button('queue-edit-2').onPressed, isNull);
    expect(button('queue-up-2').onPressed, isNull);
    expect(button('queue-edit-3').onPressed, isNull);
    expect(button('queue-remove-3').onPressed, isNotNull);
    expect(find.byKey(const ValueKey('queue-steer-1')), findsNothing);

    await tester.tap(find.byKey(const ValueKey('queue-up-4')));
    await tester.pumpAndSettle();
    expect(dispatched.single.$1, 'queue-reorder');
    expect(dispatched.single.$2, {
      'queuedSubmissionIds': ['next', 'first'],
    });
    await tester.tap(find.byKey(const ValueKey('queue-pause')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('queue-paused')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('queue-resume')));
    await tester.pumpAndSettle();
    expect(dispatched.map((entry) => entry.$1), [
      'queue-reorder',
      'queue-pause',
      'queue-resume',
    ]);
    expect(find.byKey(const ValueKey('queue-paused')), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'inserting a queued item needs its grant and checks an unknown receipt',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(400, 1250));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      when(() => controller.session).thenReturn(
        SessionSummary.fromJson({'id': 's', 'agent': 'claude-code'}),
      );
      when(() => controller.capabilities).thenReturn(
        SessionCapabilities.fromJson({
          'sessionId': 's',
          'executionMode': 'claude-managed',
          'provider': {
            'queue': {
              'actions': ['list', 'steer'],
            },
          },
          'features': {
            'queue-list': {'available': true},
            'queue-steer': {'available': true},
          },
        }),
      );
      final queue = SessionQueue.fromJson({
        'sessionId': 's',
        'data': [
          {'id': 'unverified', 'status': 'pending', 'text': 'No item grant'},
          {
            'id': 'allowed',
            'status': 'pending',
            'text': 'Authorized for this turn',
            'actions': {
              'steer': {'available': true},
            },
          },
        ],
      });
      when(
        () => client.sessionQueue('s', agent: 'claude-code'),
      ).thenAnswer((_) async => SessionQueue.fromJson(queue.json));
      var pending = <PendingControl>[];
      when(() => controller.pending).thenAnswer((_) => pending);
      when(() => controller.canControl).thenAnswer((_) => pending.isEmpty);
      when(() => controller.run(any())).thenAnswer(
        (call) =>
            (call.positionalArguments.single
                as Future<ControlResult> Function(ControlContext))(_ctx),
      );
      when(() => controller.reconcile()).thenAnswer((_) async {
        pending = [];
        controller.changes.notifyListeners();
      });
      when(
        () => client.sessionAction(
          'queue-steer',
          any(),
          agent: 'claude-code',
          parameters: {'queuedSubmissionId': 'allowed'},
        ),
      ).thenAnswer((_) async {
        pending = const [
          PendingControl(
            requestId: '00000000-0000-4000-8000-000000000001',
            kind: 'queue-steer',
            sessionId: 's',
          ),
        ];
        controller.changes.notifyListeners();
        throw const ApiException('network_unknown', controlOutcome: 'unknown');
      });
      await openQueue(tester);
      final missing = find.byKey(const ValueKey('queue-steer-1'));
      final allowed = find.byKey(const ValueKey('queue-steer-2'));
      expect(tester.widget<IconButton>(missing).onPressed, isNull);
      expect(tester.widget<IconButton>(allowed).onPressed, isNotNull);

      // Host invalidation can replace the queue at the same live revision.
      final oldAction = tester.widget<IconButton>(allowed).onPressed!;
      queueChanges++;
      controller.changes.notifyListeners();
      await tester.pumpAndSettle();
      oldAction();
      await tester.pumpAndSettle();
      verifyNever(
        () => client.sessionAction(
          'queue-steer',
          any(),
          agent: 'claude-code',
          parameters: any(named: 'parameters'),
        ),
      );

      await tester.tap(allowed);
      await tester.pumpAndSettle();
      final verifyBanner = find.byKey(const ValueKey('queue-verify'));
      expect(verifyBanner, findsOneWidget);
      // U118: no manual verify button inside the queue banner; clears when
      // automatic reconciliation clears pending entries.
      expect(
        find.descendant(
          of: verifyBanner,
          matching: find.byType(OutlinedButton),
        ),
        findsNothing,
      );
      await controller.reconcile();
      controller.changes.notifyListeners();
      await tester.pumpAndSettle();
      expect(verifyBanner, findsNothing);
      verify(
        () => client.sessionAction(
          'queue-steer',
          _ctx,
          agent: 'claude-code',
          parameters: {'queuedSubmissionId': 'allowed'},
        ),
      ).called(1);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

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

  testWidgets('details retain the execution mode without legacy handoff', (
    tester,
  ) async {
    when(() => controller.capabilities).thenReturn(
      SessionCapabilities.fromJson({
        'sessionId': 's',
        'executionMode': 'codex-follower',
        'features': {
          'resume': {'available': true},
          'adopt': {'available': true},
        },
      }),
    );
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: AdvancedScreen(controller: controller),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Details'), findsOneWidget);
    expect(find.text('Following the original client'), findsOneWidget);
    expect(find.byKey(const ValueKey('managed-adopt')), findsNothing);
    expect(find.byKey(const ValueKey('managed-release')), findsNothing);
    expect(find.byKey(const ValueKey('handoff-resume')), findsNothing);
    verifyNever(() => controller.run(any()));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('terminal Claude shows only remotely available handover', (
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
    when(
      () => client.sessionQueue('s', agent: 'claude-code'),
    ).thenAnswer((_) async => SessionQueue.fromJson({'data': []}));
    when(
      () => controller.commandAction(
        'handover-terminal',
        parameters: any(named: 'parameters'),
      ),
    ).thenAnswer((_) async => ControlResult.fromJson({'accepted': true}));
    when(() => controller.initialize()).thenAnswer((_) async {});

    live = live.merge({
      'executionMode': 'claude-follower',
      'terminalHandover': {'available': true},
    });
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: AdvancedScreen(controller: controller),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('managed-adopt')), findsNothing);
    expect(find.byKey(const ValueKey('terminal-handover')), findsNothing);
    expect(find.textContaining('Taking over while'), findsNothing);

    live = live.merge({
      'terminalHandover': {'remoteAvailable': true},
    });
    controller.changes.notifyListeners();
    await tester.pumpAndSettle();
    final action = find.byKey(const ValueKey('terminal-handover'));
    await tester.tap(action);
    await tester.pumpAndSettle();
    expect(find.textContaining('ends the Claude Code session'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    verifyNever(
      () =>
          controller.commandAction(any(), parameters: any(named: 'parameters')),
    );

    await tester.tap(action);
    await tester.pumpAndSettle();
    live = live.merge({'revision': live.revision + 1});
    await tester.tap(find.text('Confirm'));
    await tester.pumpAndSettle();
    verifyNever(
      () =>
          controller.commandAction(any(), parameters: any(named: 'parameters')),
    );

    await tester.tap(action);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Confirm'));
    await tester.pumpAndSettle();
    expect(
      verify(
        () => controller.commandAction(
          'handover-terminal',
          parameters: captureAny(named: 'parameters'),
        ),
      ).captured.single,
      {'handoffConfirmed': true},
    );
    verify(() => controller.initialize()).called(1);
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
    expect(find.text('Queue · 1'), findsOneWidget);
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
      find.text('This computer does not support this operation'),
      findsNothing,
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
        expect(find.byKey(const ValueKey('managed-release')), findsNothing);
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
        // The unavailable operation stays visible without the host's hint.
        expect(
          find.text(
            lookupAppLocalizations(locale).featureName('fork'),
            skipOffstage: false,
          ),
          findsOneWidget,
        );
        expect(
          find.text('Turn this on first', skipOffstage: false),
          findsNothing,
        );
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }
}
