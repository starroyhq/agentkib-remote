import 'dart:ui' show CheckedState;

import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/ui/app_theme.dart';
import 'package:agentkib_remote/ui/approval_card.dart';
import 'package:agentkib_remote/ui/computer_switcher.dart';
import 'package:agentkib_remote/ui/form_fields.dart' show ChoiceOption;
import 'package:agentkib_remote/ui/group.dart';
import 'package:agentkib_remote/ui/question_card.dart';
import 'package:agentkib_remote/ui/session_row.dart';
import 'package:agentkib_remote/ui/settings_row.dart';
import 'package:agentkib_remote/ui/status_strip.dart';
import 'package:agentkib_remote/ui/status_tag.dart';
import 'package:agentkib_remote/ui/verify_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/ui_harness.dart';

// All names and values are synthetic.
const _longTitle =
    'A long synthetic conversation title that keeps going well past the two '
    'lines a phone row can show';

UserQuestionRequest _question({bool multi = false, bool custom = true}) =>
    UserQuestionRequest.fromJson({
      'requestId': 'question',
      'turnId': 'turn',
      'supported': true,
      'method': 'item/tool/requestUserInput',
      'questions': [
        {
          'id': 'nav',
          'question': 'Which navigation style?',
          'multiSelect': multi,
          'allowCustom': custom,
          'options': [
            {'label': 'Native tab bar', 'description': 'Recommended'},
            {'label': 'Floating bar'},
          ],
        },
      ],
    });

/// Every new component at once, for layout checks.
Widget _gallery() => Column(
  crossAxisAlignment: CrossAxisAlignment.stretch,
  children: [
    Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [for (final s in AppStatus.values) StatusTag(s)],
    ),
    ComputerSwitcher(
      name: 'Synthetic workstation with a long name',
      connection: ComputerConnection.online,
      onPressed: () {},
    ),
    StatusStrip(
      tone: StatusTone.waiting,
      label: 'Waiting for your approval',
      detail: 'Context 42%',
      onTap: () {},
    ),
    WorkspaceGroupHeader(
      name: 'synthetic-workspace-with-a-long-name',
      count: 12,
      onToggle: () {},
    ),
    AppGroup(
      separatorIndent: SessionRow.textInset,
      children: [
        SessionRow(
          title: _longTitle,
          agent: 'codex',
          status: AppStatus.waiting,
          statusLabel: 'Awaiting approval',
          subtitle: 'Rebuild the synthetic app after cleaning the build',
          meta: 'synthetic/branch · 2 min',
          contextPercent: 42,
          onTap: () {},
        ),
        SessionRow(
          title: 'Short title',
          agent: 'claude-code',
          status: AppStatus.completed,
          meta: '12 min',
          onTap: () {},
        ),
      ],
    ),
    ApprovalCard(
      approval: Approval.fromJson({
        'requestId': 'a',
        'turnId': 'turn',
        'method': 'item/commandExecution/requestApproval',
        'supported': true,
        'cwd': '/Users/dev/synthetic',
        'command': 'flutter build ios --release',
      }),
      agent: 'codex',
      title: 'Synthetic conversation',
      decisions: [
        ApprovalDecision('Allow once', ApprovalDecisionRole.allow, () {}),
        ApprovalDecision('Deny', ApprovalDecisionRole.deny, () {}),
      ],
      onMoreOptions: () {},
    ),
    QuestionCard(
      request: _question(),
      title: 'Synthetic conversation',
      agent: 'claude-code',
      onSubmit: (_) {},
      onCustomAnswer: () {},
    ),
    VerifyCard(onVerify: () {}),
    AppGroup(
      header: 'Preferences',
      separatorIndent: SettingsRow.textInset,
      children: [
        SettingsRow(
          icon: Icons.shield_outlined,
          label: 'Security',
          value: 'Two-step verification on',
          onTap: () {},
        ),
        SettingsRow.toggle(
          icon: Icons.blur_off,
          label: 'Reduce transparency',
          subtitle: 'Glass controls use solid backgrounds',
          selected: true,
          onChanged: (_) {},
        ),
        SettingsRow(label: 'Sign out', destructive: true, onTap: () {}),
      ],
    ),
  ],
);

void main() {
  for (final brightness in Brightness.values) {
    for (final locale in appLocales) {
      testWidgets(
        'components fit 320 wide with 1.8x text (${brightness.name}, $locale)',
        (tester) async {
          await pumpComponent(
            tester,
            _gallery(),
            brightness: brightness,
            locale: locale,
            size: const Size(320, 640),
            textScale: 1.8,
          );
          expect(tester.takeException(), isNull);
        },
      );
    }
  }

  group('SessionRow', () {
    testWidgets('the title stops at two lines', (tester) async {
      await pumpComponent(
        tester,
        const Column(
          children: [
            SessionRow(title: 'Short', agent: 'codex'),
            SessionRow(
              title: _longTitle,
              agent: 'codex',
              status: AppStatus.idle,
            ),
          ],
        ),
      );
      final one = tester.getSize(find.text('Short')).height;
      expect(tester.getSize(find.text(_longTitle)).height, closeTo(one * 2, 1));
      expect(
        tester.renderObject<RenderParagraph>(find.text(_longTitle)).maxLines,
        2,
      );
    });

    testWidgets('reads as one button with agent, title and status', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      var taps = 0;
      await pumpComponent(
        tester,
        SessionRow(
          title: 'Synthetic title',
          agent: 'codex',
          status: AppStatus.completed,
          meta: '12 min',
          contextPercent: 42,
          onTap: () => taps++,
        ),
      );
      final node = tester.getSemantics(find.byType(SessionRow));
      final data = node.getSemanticsData();
      // The title comes first, then the agent.
      expect(data.label, startsWith('Synthetic title'));
      expect(data.label, contains('Codex'));
      expect(data.label, contains('Completed'));
      expect(data.label, contains('Context 42%'));
      expect(data.flagsCollection.isButton, isTrue);
      expect(data.flagsCollection.isImage, isFalse);
      await tester.tap(find.byType(SessionRow));
      expect(taps, 1);
      expect(tester.getSize(find.byType(SessionRow)).height, greaterThan(48));
      semantics.dispose();
    });
  });

  testWidgets('a workspace header names its group and folds it', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    var toggled = 0;
    await pumpComponent(
      tester,
      Column(
        children: [
          const WorkspaceGroupHeader(name: 'synthetic', count: 1),
          WorkspaceGroupHeader(
            name: 'workspace',
            count: 4,
            onToggle: () => toggled++,
          ),
        ],
      ),
    );
    await tester.tap(find.text('workspace'));
    expect(toggled, 1);
    expect(
      tester.getSemantics(find.text('synthetic')).label,
      'synthetic, 1 conversation',
    );
    expect(
      tester.getSemantics(find.text('workspace')).label,
      'workspace, 4 conversations',
    );
    expect(
      tester.getSize(find.byType(WorkspaceGroupHeader).first).height,
      greaterThanOrEqualTo(48),
    );
    semantics.dispose();
  });
  testWidgets('a group separates its rows with inset hairlines', (
    tester,
  ) async {
    await pumpComponent(
      tester,
      AppGroup(
        separatorIndent: 46,
        children: [
          for (final label in ['One', 'Two', 'Three'])
            SettingsRow(label: label),
        ],
      ),
    );
    final dividers = tester.widgetList<Divider>(find.byType(Divider));
    expect(dividers, hasLength(2));
    expect(dividers.first.indent, 46);
  });

  group('QuestionCard', () {
    testWidgets('one choice replaces another and is submitted', (tester) async {
      Map<String, List<String>>? answers;
      await pumpComponent(
        tester,
        QuestionCard(request: _question(), onSubmit: (v) => answers = v),
      );
      FilledButton submit() => tester.widget(find.byType(FilledButton));
      expect(submit().onPressed, isNull);
      await tester.tap(find.text('Native tab bar'));
      await tester.pump();
      await tester.tap(find.text('Floating bar'));
      await tester.pump();
      await tester.tap(find.text('Submit'));
      expect(answers, {
        'nav': ['Floating bar'],
      });
    });

    testWidgets('several choices are kept when the question allows them', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      Map<String, List<String>>? answers;
      await pumpComponent(
        tester,
        QuestionCard(
          request: _question(multi: true),
          onSubmit: (v) => answers = v,
        ),
      );
      await tester.tap(find.text('Native tab bar'));
      await tester.tap(find.text('Floating bar'));
      await tester.pump();
      final option = tester.getSemantics(find.text('Floating bar'));
      expect(option.flagsCollection.isChecked, CheckedState.isTrue);
      expect(option.flagsCollection.isInMutuallyExclusiveGroup, isFalse);
      await tester.tap(find.text('Submit'));
      expect(
        answers!['nav'],
        unorderedEquals(['Native tab bar', 'Floating bar']),
      );
      semantics.dispose();
    });

    testWidgets('a new request clears the selection', (tester) async {
      final key = GlobalKey();
      await pumpComponent(
        tester,
        QuestionCard(key: key, request: _question(), onSubmit: (_) {}),
      );
      await tester.tap(find.text('Native tab bar'));
      await tester.pump();
      expect(
        tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNotNull,
      );
      await pumpComponent(
        tester,
        QuestionCard(
          key: key,
          request: _question(multi: true),
          onSubmit: (_) {},
        ),
      );
      expect(
        tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNull,
      );
    });

    testWidgets('disabled and unsupported questions cannot be answered', (
      tester,
    ) async {
      var custom = 0;
      await pumpComponent(
        tester,
        QuestionCard(
          request: _question(),
          enabled: false,
          onSubmit: (_) {},
          onCustomAnswer: () => custom++,
        ),
      );
      await tester.tap(find.text('Native tab bar'));
      await tester.pump();
      expect(
        tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNull,
      );
      await tester.tap(find.text('Custom answer'));
      expect(custom, 0);
      await pumpComponent(
        tester,
        QuestionCard(request: _question(), supported: false),
      );
      expect(
        find.text('This computer does not support this operation'),
        findsNothing,
      );
      expect(find.text('Read only'), findsOneWidget);
      expect(find.byType(FilledButton), findsNothing);
      expect(find.text('Native tab bar'), findsNothing);
    });

    testWidgets('an expired question preserves context but clears selection', (
      tester,
    ) async {
      final key = GlobalKey();
      var details = 0, submitted = 0;
      await pumpComponent(
        tester,
        QuestionCard(
          key: key,
          request: _question(),
          onSubmit: (_) => submitted++,
        ),
      );
      await tester.tap(find.text('Native tab bar'));
      await tester.pump();
      await pumpComponent(
        tester,
        QuestionCard(
          key: key,
          request: _question(),
          state: RequestCardState.expired,
          onDetails: () => details++,
          onSubmit: (_) => submitted++,
        ),
      );
      expect(find.byKey(const ValueKey('request-expired')), findsOneWidget);
      expect(find.text('Native tab bar'), findsOneWidget);
      final option = tester.widget<ChoiceOption>(
        find.widgetWithText(ChoiceOption, 'Native tab bar'),
      );
      expect(option.selected, isFalse);
      expect(option.onTap, isNull);
      expect(
        tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNull,
      );
      await tester.tap(find.text('Details'));
      expect(details, 1);
      expect(submitted, 0);
    });

    testWidgets('custom answers are offered only where allowed', (
      tester,
    ) async {
      var custom = 0;
      await pumpComponent(
        tester,
        QuestionCard(
          request: _question(),
          onSubmit: (_) {},
          onCustomAnswer: () => custom++,
        ),
      );
      await tester.tap(find.text('Custom answer'));
      expect(custom, 1);
      await pumpComponent(
        tester,
        QuestionCard(
          request: _question(custom: false),
          onSubmit: (_) {},
          onCustomAnswer: () => custom++,
        ),
      );
      expect(find.text('Custom answer'), findsNothing);
    });

    test('answers stay within the host limits', () {
      expect(answerWithinLimits('a' * 4096), isTrue);
      expect(answerWithinLimits('a' * 4097), isFalse);
      // 3 bytes per character in UTF-8: 2731 characters exceed 8 KiB.
      expect(answerWithinLimits('界' * 2730), isTrue);
      expect(answerWithinLimits('界' * 2731), isFalse);
    });
  });

  testWidgets('a verify card uses the verify colours without manual verify buttons by default', (
    tester,
  ) async {
    await pumpComponent(tester, const VerifyCard.passive());
    expect(find.text('Outcome unconfirmed'), findsWidgets);
    expect(find.byType(OutlinedButton), findsNothing);
    final icon = tester.widget<Icon>(find.byIcon(Icons.help_outline));
    expect(icon.color, AppColors.light.verify.main);
    var acted = 0;
    await pumpComponent(
      tester,
      VerifyCard(actionLabel: 'Retry', onVerify: () => acted++),
    );
    await tester.tap(find.text('Retry'));
    expect(acted, 1);
    await pumpComponent(
      tester,
      const VerifyCard(actionLabel: 'Retry', onVerify: null),
    );
    expect(
      tester.widget<OutlinedButton>(find.byType(OutlinedButton)).onPressed,
      isNull,
    );
  });

  testWidgets('a tappable status strip keeps a 48 high target', (tester) async {
    final semantics = tester.ensureSemantics();
    var opened = 0;
    await pumpComponent(
      tester,
      Column(
        children: [
          StatusStrip(
            key: const ValueKey('tap'),
            tone: StatusTone.waiting,
            label: 'Needs your approval',
            detail: 'Context 42%',
            onTap: () => opened++,
          ),
          const StatusStrip(
            key: ValueKey('still'),
            tone: StatusTone.neutral,
            label: 'Offline',
            detail: 'Kept',
            spinning: true,
          ),
        ],
      ),
    );
    final tappable = find.byKey(const ValueKey('tap'));
    expect(tester.getSize(tappable).height, greaterThanOrEqualTo(48));
    final node = tester.getSemantics(tappable);
    expect(node.label, 'Needs your approval, Context 42%');
    expect(node.flagsCollection.isButton, isTrue);
    expect(node.flagsCollection.isLiveRegion, isTrue);
    await tester.tap(tappable);
    expect(opened, 1);
    final still = find.byKey(const ValueKey('still'));
    expect(tester.getSize(still).height, lessThan(48));
    expect(
      find.descendant(
        of: still,
        matching: find.byType(StatusMarkRing),
      ),
      findsOneWidget,
    );
    semantics.dispose();
  });

  testWidgets('the computer switcher names the computer and its state', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    var opened = 0;
    await pumpComponent(
      tester,
      ComputerSwitcher(
        name: 'Synthetic Mac',
        connection: ComputerConnection.online,
        onPressed: () => opened++,
      ),
    );
    final switcher = find.byType(ComputerSwitcher);
    final node = tester.getSemantics(switcher);
    expect(node.label, 'Synthetic Mac, Online');
    expect(node.hint, 'Switch computer');
    expect(node.flagsCollection.isButton, isTrue);
    expect(tester.getSize(switcher).height, greaterThanOrEqualTo(48));
    expect(find.byType(LiquidGlassSurface), findsOneWidget);
    await tester.tap(switcher);
    expect(opened, 1);
    await pumpComponent(
      tester,
      const ComputerSwitcher(
        name: 'Synthetic Mac',
        connection: ComputerConnection.connecting,
      ),
    );
    expect(find.byType(StatusMarkRing), findsOneWidget);
    expect(find.text('· Connecting'), findsOneWidget);
    semantics.dispose();
  });

  testWidgets('settings rows show values, chevrons and labelled switches', (
    tester,
  ) async {
    var opened = 0;
    bool? toggled;
    await pumpComponent(
      tester,
      AppGroup(
        children: [
          SettingsRow(
            icon: Icons.translate,
            label: 'Language',
            value: 'English',
            onTap: () => opened++,
          ),
          SettingsRow.toggle(
            label: 'Reduce motion',
            selected: false,
            onChanged: (value) => toggled = value,
          ),
          SettingsRow(label: 'Sign out', destructive: true, onTap: () {}),
          SettingsRow(label: 'Disconnect', chevron: false, onTap: () {}),
        ],
      ),
    );
    expect(find.text('English'), findsOneWidget);
    // Only the navigating row has a chevron; the others are actions.
    expect(find.byIcon(Icons.chevron_right), findsOneWidget);
    await tester.tap(find.text('Language'));
    expect(opened, 1);
    final toggle = tester.widget<LiquidGlassSwitch>(
      find.byType(LiquidGlassSwitch),
    );
    expect(toggle.semanticLabel, 'Reduce motion');
    toggle.onChanged!(true);
    expect(toggled, isTrue);
    expect(
      tester.widget<Text>(find.text('Sign out')).style?.color,
      AppColors.light.failed.main,
    );
    for (final row in tester.widgetList(find.byType(SettingsRow))) {
      expect(
        tester.getSize(find.byWidget(row)).height,
        greaterThanOrEqualTo(48),
      );
    }
  });
}
