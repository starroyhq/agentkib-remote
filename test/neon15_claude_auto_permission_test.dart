import 'dart:io' show zlib;
import 'dart:typed_data';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/conversations/advanced_screen.dart';
import 'package:agentkib_remote/conversations/conversation_controller.dart';
import 'package:agentkib_remote/conversations/conversation_screen.dart';
import 'package:agentkib_remote/conversations/policy_labels.dart';
import 'package:agentkib_remote/core/strings.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:agentkib_remote/ui/app_theme.dart';
import 'package:agentkib_remote/ui/menu_icons.dart';
import 'package:agentkib_remote/ui/pickers.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';
import 'support/sheet_actions.dart';

class _ClaudeAutoClient extends FakeHostClient {
  _ClaudeAutoClient(super.connection);

  late SessionSettings currentSettings;
  final List<JsonMap> savedParameters = [];

  @override
  Future<SessionCapabilities> sessionCapabilities(
    String sessionId, {
    String agent = 'codex',
  }) async => SessionCapabilities.fromJson({
    'sessionId': sessionId,
    'executionMode': state.executionMode ?? 'claude-managed',
    'features': {
      'settings': {'available': !state.isTerminalClaude},
      'settings-state': {'available': true},
    },
  });

  @override
  Future<SessionSettings> sessionSettings(
    String sessionId, {
    String agent = 'codex',
  }) async => currentSettings;

  @override
  Future<SessionSettings> prepareSessionSettings(
    String sessionId, {
    required int expectedRevision,
  }) async => currentSettings;

  @override
  Future<ControlResult> sessionAction(
    String action,
    ControlContext context, {
    String agent = 'codex',
    JsonMap parameters = const {},
  }) async {
    if (action == 'settings') savedParameters.add(parameters);
    return ControlResult.fromJson({'accepted': true});
  }
}

SessionSettings _claudeSettings({
  required bool autoAvailable,
  String currentMode = 'default',
  String? selectedMode,
  int revision = 1,
}) => SessionSettings.fromJson({
  'sessionId': 'session-test',
  'available': true,
  'revision': revision,
  'current': {'modelId': 'claude-sonnet-4-6', 'permissionMode': currentMode},
  if (selectedMode != null) 'selected': {'permissionMode': selectedMode},
  'writable': {
    'model': {'available': true},
    'permissionMode': {'available': true},
  },
  'options': {
    'models': [
      {'id': 'claude-sonnet-4-6', 'name': 'Claude Sonnet 4.6'},
    ],
    'permissionModes': [
      {'id': 'default', 'name': 'default'},
      {'id': 'acceptEdits', 'name': 'acceptEdits'},
      {'id': 'auto', 'name': 'auto', 'available': autoAvailable},
      {'id': 'plan', 'name': 'plan'},
    ],
  },
});

void main() {
  test('NamedOption.available and LiveState.permission parse wire fields', () {
    expect(NamedOption.fromJson({'id': 'default'}).available, isTrue);
    expect(
      NamedOption.fromJson({'id': 'auto', 'available': true}).available,
      isTrue,
    );
    expect(
      NamedOption.fromJson({'id': 'auto', 'available': false}).available,
      isFalse,
    );
    final live = LiveState.fromJson({
      ...idleLive().json,
      'permission': {'mode': 'auto', 'previous': true},
    });
    expect(live.permission?.mode, 'auto');
    expect(live.permission?.previous, isTrue);
    expect(live.permission?.possiblyAuto, isFalse);
  });

  test('AdvancedSettingsDraft gates Claude auto strictly on availability', () {
    final unavailable = AdvancedSettingsDraft(
      _claudeSettings(autoAvailable: false),
      claude: true,
    )
      ..permission = 'auto'
      ..edited.add('permissionMode');
    expect(unavailable.parameters(), isEmpty);

    final available = AdvancedSettingsDraft(
      _claudeSettings(autoAvailable: true),
      claude: true,
    )
      ..permission = 'auto'
      ..edited.add('permissionMode');
    expect(available.parameters(), {'permissionMode': 'auto'});

    final bypass = AdvancedSettingsDraft(
      _claudeSettings(autoAvailable: true),
      claude: true,
    )
      ..permission = 'bypassPermissions'
      ..edited.add('permissionMode');
    expect(bypass.parameters(), isEmpty);
  });

  test('Claude Auto approval labels match desktop across four locales', () {
    expect(claudePermissionLabel('auto', const Locale('zh')), '自动批准');
    expect(
      claudePermissionLabel(
        'auto',
        const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'),
      ),
      '自動核准',
    );
    expect(claudePermissionLabel('auto', const Locale('en')), 'Auto approval');
    expect(claudePermissionLabel('auto', const Locale('ja')), '自動承認');
    expect(isClaudeRiskyPermissionMode('auto'), isTrue);
    expect(isClaudeRiskyPermissionMode('default'), isFalse);
    expect(isClaudeRiskyPermissionMode('acceptEdits'), isFalse);
  });

  test('riskyMenuIconPng renders valid RGBA PNG tinted with amber waiting accent', () {
    for (final expected in [AppColors.light.waiting.main, AppColors.dark.waiting.main]) {
      final png = riskyMenuIconPng(expected);
      expect(png.sublist(0, 8), const [137, 80, 78, 71, 13, 10, 26, 10]);
      // Locate IDAT payload and inflate scanlines to verify exact amber RGB.
      var offset = 8;
      Uint8List? idat;
      while (offset + 8 <= png.length) {
        final len = ByteData.sublistView(png, offset, offset + 4).getUint32(0);
        final type = String.fromCharCodes(png.sublist(offset + 4, offset + 8));
        if (type == 'IDAT') {
          idat = png.sublist(offset + 8, offset + 8 + len);
          break;
        }
        offset += 12 + len;
      }
      expect(idat, isNotNull);
      final raw = zlib.decode(idat!);
      final expR = (expected.r * 255).round();
      final expG = (expected.g * 255).round();
      final expB = (expected.b * 255).round();
      var paintedPixels = 0;
      const stride = 1 + 66 * 4;
      for (var y = 0; y < 66; y++) {
        for (var x = 0; x < 66; x++) {
          final p = y * stride + 1 + x * 4;
          if (raw[p + 3] > 0) {
            paintedPixels++;
            expect(raw[p], expR);
            expect(raw[p + 1], expG);
            expect(raw[p + 2], expB);
          }
        }
      }
      expect(paintedPixels, greaterThan(100));
    }
  });

  for (final (locale, expectedLabel) in const [
    (Locale('zh'), '自动批准'),
    (Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'), '自動核准'),
    (Locale('en'), 'Auto approval'),
    (Locale('ja'), '自動承認'),
  ]) {
    testWidgets(
      'Claude settings sheet handles unavailable vs available Auto approval in $locale without reason text',
      (tester) async {
        late _ClaudeAutoClient client;
        final host = HostRepository(
          MemorySecrets(),
          clientFactory: (conn, _, _) {
            client = _ClaudeAutoClient(conn);
            client.identity = Access.fromJson({
              ...approvedAccess().json,
              'device': {
                ...approvedAccess().device!.json,
                'settings': true,
                'advancedControl': true,
              },
            });
            client.state = LiveState.fromJson({
              ...idleLive(1).json,
              'executionMode': 'claude-managed',
            });
            client.currentSettings = _claudeSettings(autoAvailable: false);
            return client;
          },
        );
        addTearDown(host.dispose);
        await host.connect('https://auto.example.test', name: 'Studio');
        final controller = ConversationController(
          host,
          testSession(agent: 'claude-code'),
          loadHistory: false,
          watch: false,
        );
        addTearDown(controller.dispose);
        await controller.initialize();
        await controller.refreshCapabilities();

        await tester.pumpWidget(
          MaterialApp(
            locale: locale,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: buildAppTheme(Brightness.light),
            home: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () => showSessionSettings(context, controller),
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
        );

        // 1) Unavailable auto: dimmed grey (not risky amber), unselectable, no reason text.
        await tester.tap(find.text('Open'));
        await tester.pumpAndSettle();
        final picker = find.byWidgetPredicate(
          (w) => w is AppPickerRow && '${w.key}'.contains("'permissionMode:"),
        );
        expect(picker, findsOneWidget);
        await tester.tap(picker);
        await tester.pumpAndSettle();

        final disabledLabel = find.text(expectedLabel);
        expect(disabledLabel, findsOneWidget);
        final disabledRow = find.byKey(const ValueKey('auto'));
        expect(
          tester
              .widget<InkWell>(
                find.descendant(
                  of: disabledRow,
                  matching: find.byType(InkWell),
                ),
              )
              .onTap,
          isNull,
        );
        expect(
          tester
              .widget<Opacity>(
                find.descendant(
                  of: disabledRow,
                  matching: find.byType(Opacity),
                ),
              )
              .opacity,
          lessThan(1),
        );
        expect(
          find.descendant(of: disabledRow, matching: find.byType(Image)),
          findsNothing,
        );
        expect(find.byIcon(Icons.lock_outline), findsNothing);
        await tester.tap(disabledLabel);
        await tester.pumpAndSettle();
        // Menu stays open because item is disabled; dismiss sheet.
        Navigator.of(tester.element(disabledLabel)).pop();
        await tester.pumpAndSettle();
        Navigator.of(tester.element(picker)).pop();
        await tester.pumpAndSettle();
        expect(client.savedParameters, isEmpty);

        // 2) Available auto: amber risky icon, selectable, saves permissionMode: 'auto'.
        client.currentSettings = _claudeSettings(autoAvailable: true);
        await tester.tap(find.text('Open'));
        await tester.pumpAndSettle();
        await tester.tap(picker);
        await tester.pumpAndSettle();
        final enabledLabel = find.text(expectedLabel);
        expect(enabledLabel, findsOneWidget);
        final enabledRow = find.byKey(const ValueKey('auto'));
        expect(
          tester
              .widget<InkWell>(
                find.descendant(
                  of: enabledRow,
                  matching: find.byType(InkWell),
                ),
              )
              .onTap,
          isNotNull,
        );
        final riskyIcon = tester.widget<Image>(
          find.descendant(of: enabledRow, matching: find.byType(Image)),
        );
        expect(riskyIcon.image, isA<MemoryImage>());
        expect(
          (riskyIcon.image as MemoryImage).bytes,
          riskyMenuIconPng(AppColors.light.waiting.main),
        );
        await tester.tap(enabledLabel);
        await tester.pumpAndSettle();
        expect(sheetActionEnabled(tester, 'settings-save'), isTrue);
        await tapSheetAction(tester, 'settings-save');
        await tester.pumpAndSettle();
        expect(client.savedParameters, [
          {'permissionMode': 'auto'},
        ]);
      },
    );
  }

  testWidgets(
    'composer permission chip shows risky accent when auto selected (managed & terminal) and greys out when running (U44)',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(430, 932));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      late _ClaudeAutoClient client;
      final host = HostRepository(
        MemorySecrets(),
        clientFactory: (conn, _, _) {
          client = _ClaudeAutoClient(conn);
          client.identity = Access.fromJson({
            ...approvedAccess().json,
            'device': {
              ...approvedAccess().device!.json,
              'settings': true,
              'advancedControl': true,
            },
          });
          client.currentSettings = _claudeSettings(
            autoAvailable: true,
            currentMode: 'auto',
            selectedMode: 'auto',
            revision: 2,
          );
          client.state = LiveState.fromJson({
            ...idleLive(2).json,
            'executionMode': 'claude-managed',
            'settings': client.currentSettings.json,
          });
          return client;
        },
      );
      await host.connect('https://chip.example.test', name: 'Studio');

      final container = ProviderContainer(
        overrides: [hostProvider.overrideWith((ref) => host)],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            locale: const Locale('zh'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: buildAppTheme(Brightness.light),
            home: ConversationScreen(session: testSession(agent: 'claude-code')),
          ),
        ),
      );
      await tester.pumpAndSettle();
      client.ready();
      await tester.pumpAndSettle();

      // Expand composer by tapping text input so permission chip is shown.
      await tester.tap(find.byType(TextField));
      await tester.pumpAndSettle();

      final chip = find.byKey(const ValueKey('composer-permission'));
      expect(chip, findsOneWidget);
      final managedLabel = tester.widget<Text>(
        find.descendant(of: chip, matching: find.text('自动批准')),
      );
      expect(managedLabel.style?.color, AppColors.light.waiting.main);
      expect(tester.widget<InkWell>(chip).onTap, isNotNull);

      // Running turn (U44): chip greys out and cannot open settings.
      client.state = LiveState.fromJson({
        ...client.state.json,
        'status': 'running',
        'sendEnabled': false,
        'stopEnabled': true,
      });
      client.ready();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      final runningLabel = tester.widget<Text>(
        find.descendant(of: chip, matching: find.text('自动批准')),
      );
      expect(runningLabel.style?.color, AppColors.light.textTertiary);
      expect(tester.widget<InkWell>(chip).onTap, isNull);

      // Terminal Claude session observing auto while idle: orange accent, read-only.
      client.state = LiveState.fromJson({
        'sessionId': 'session-test',
        'revision': 3,
        'status': 'idle',
        'executionMode': 'claude-follower',
        'executionLocation': 'terminal',
        'sendEnabled': false,
        'stopEnabled': false,
        'permission': {'mode': 'auto'},
      });
      client.ready();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      final terminalLabel = tester.widget<Text>(
        find.descendant(of: chip, matching: find.text('自动批准')),
      );
      expect(terminalLabel.style?.color, AppColors.light.waiting.main);
      expect(tester.widget<InkWell>(chip).onTap, isNull);
    },
  );
}
