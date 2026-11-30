import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/ui/approval_card.dart';
import 'package:agentkib_remote/ui/approval_file_changes.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/ui_harness.dart';

Approval _approval([Map<String, Object?> extra = const {}]) =>
    Approval.fromJson({
      'requestId': 'a',
      'turnId': 'turn',
      'method': 'item/commandExecution/requestApproval',
      'supported': true,
      'toolName': 'exec_command',
      'cwd': '/Users/dev/synthetic',
      'command': 'flutter build ios',
      ...extra,
    });

List<ApprovalDecision> _decisions(List<String> pressed) => [
  ApprovalDecision(
    'Always allow',
    ApprovalDecisionRole.allowBroad,
    () => pressed.add('always'),
  ),
  ApprovalDecision(
    'Allow once',
    ApprovalDecisionRole.allow,
    () => pressed.add('once'),
  ),
  ApprovalDecision(
    'Deny',
    ApprovalDecisionRole.deny,
    () => pressed.add('deny'),
  ),
];

void main() {
  testWidgets('approval headings use the category and hide wire methods', (
    tester,
  ) async {
    const cases = [
      ('item/commandExecution/requestApproval', null, 'Run a command'),
      ('item/fileChange/requestApproval', null, 'Change files'),
      ('item/permissions/requestApproval', null, 'Permissions'),
      ('session/request_permission', null, 'Use a tool'),
      ('native/future/requestApproval', 'files', 'Change files'),
      ('native/future/requestApproval', null, 'Approval'),
    ];
    for (final (method, presentation, label) in cases) {
      await pumpComponent(
        tester,
        ApprovalCard(
          approval: _approval({
            'method': method,
            'toolName': method,
            'presentation': presentation,
          }),
          decisions: const [],
        ),
      );
      expect(find.text(label), findsOneWidget);
      expect(find.text(method), findsNothing);
    }
  });

  group('decision roles', () {
    test('native options: refusals, one-time and broader grants', () {
      DecisionOption option(Map<String, Object?> json) =>
          DecisionOption.fromJson(json);
      expect(
        approvalOptionRole(
          option({'id': 'deny', 'scope': 'once', 'decision': 'decline'}),
        ),
        ApprovalDecisionRole.deny,
      );
      expect(
        approvalOptionRole(
          option({
            'id': 'reject-all',
            'scope': 'session',
            'decision': {'kind': 'other'},
          }),
        ),
        ApprovalDecisionRole.deny,
      );
      expect(
        approvalOptionRole(
          option({'id': 'once', 'scope': 'once', 'decision': 'accept'}),
        ),
        ApprovalDecisionRole.allow,
      );
      expect(
        approvalOptionRole(
          option({
            'id': 'session',
            'scope': 'session',
            'decision': 'acceptForSession',
          }),
        ),
        ApprovalDecisionRole.allowBroad,
      );
    });

    test('available decisions use their ID and option kind', () {
      final approval = _approval({
        'options': [
          {'optionId': 'keep', 'name': 'Keep', 'kind': 'allow_always'},
        ],
      });
      expect(
        approvalDecisionRole(approval, 'accept'),
        ApprovalDecisionRole.allow,
      );
      expect(
        approvalDecisionRole(approval, 'acceptForSession'),
        ApprovalDecisionRole.allowBroad,
      );
      expect(
        approvalDecisionRole(approval, 'keep'),
        ApprovalDecisionRole.allowBroad,
      );
      expect(
        approvalDecisionRole(approval, 'decline'),
        ApprovalDecisionRole.deny,
      );
      expect(
        approvalDecisionRole(approval, 'cancel'),
        ApprovalDecisionRole.deny,
      );
    });
  });

  testWidgets(
    'a refusal sits beside the one-time grant; broader grants below',
    (tester) async {
      final pressed = <String>[];
      await pumpComponent(
        tester,
        ApprovalCard(approval: _approval(), decisions: _decisions(pressed)),
      );
      expect(find.widgetWithText(FilledButton, 'Allow once'), findsOneWidget);
      expect(find.widgetWithText(OutlinedButton, 'Deny'), findsOneWidget);
      expect(
        find.widgetWithText(OutlinedButton, 'Always allow'),
        findsOneWidget,
      );
      final deny = tester.getTopLeft(find.text('Deny'));
      final once = tester.getTopLeft(find.text('Allow once'));
      final always = tester.getTopLeft(find.text('Always allow'));
      expect(deny.dy, once.dy);
      expect(deny.dx, lessThan(once.dx));
      expect(always.dy, greaterThan(once.dy));
      // The command and where it runs come before any decision.
      expect(tester.getTopLeft(find.byType(CodeBox)).dy, lessThan(once.dy));
      expect(find.text('/Users/dev/synthetic'), findsOneWidget);
      expect(find.text('Awaiting approval'), findsOneWidget);
      await tester.tap(find.text('Allow once'));
      await tester.tap(find.text('Deny'));
      await tester.tap(find.text('Always allow'));
      expect(pressed, ['once', 'deny', 'always']);
    },
  );

  testWidgets('more options keeps broader grants off the card', (tester) async {
    var more = 0;
    await pumpComponent(
      tester,
      ApprovalCard(
        approval: _approval(),
        decisions: _decisions([]),
        onMoreOptions: () => more++,
      ),
    );
    expect(find.text('Always allow'), findsNothing);
    expect(find.text('Allow once'), findsOneWidget);
    expect(find.text('Deny'), findsOneWidget);
    await tester.tap(find.text('More options'));
    expect(more, 1);
  });

  testWidgets('a request the app cannot render offers no decisions', (
    tester,
  ) async {
    await pumpComponent(
      tester,
      ApprovalCard(
        approval: _approval(),
        decisions: _decisions([]),
        supported: false,
      ),
    );
    expect(
      find.text('This computer does not support this operation'),
      findsNothing,
    );
    expect(find.text('Read only'), findsOneWidget);
    expect(find.byType(FilledButton), findsNothing);
    expect(find.byType(OutlinedButton), findsNothing);
    // The command stays readable.
    expect(find.byType(CodeBox), findsOneWidget);
  });

  testWidgets('the complete request shows only when asked for', (tester) async {
    String selectable() => tester
        .widgetList<SelectableText>(find.byType(SelectableText))
        .map((value) => value.data ?? '')
        .join();
    await pumpComponent(
      tester,
      ApprovalCard(approval: _approval(), decisions: const []),
    );
    expect(selectable(), isNot(contains('requestId')));
    await pumpComponent(
      tester,
      ApprovalCard(
        approval: _approval(),
        decisions: const [],
        showRequest: true,
      ),
    );
    expect(selectable(), contains('requestId'));
    expect(find.text('Details'), findsOneWidget);
  });

  testWidgets('explanation and risk are reserved and hidden by default', (
    tester,
  ) async {
    await pumpComponent(
      tester,
      ApprovalCard(approval: _approval(), decisions: const []),
    );
    final plain = tester.getSize(find.byType(ApprovalCard)).height;
    await pumpComponent(
      tester,
      ApprovalCard(
        approval: _approval(),
        decisions: const [],
        explanation: 'Rebuilds the synthetic app',
        risk: const Text('High risk'),
      ),
    );
    expect(find.text('Rebuilds the synthetic app'), findsOneWidget);
    expect(find.text('High risk'), findsOneWidget);
    expect(
      tester.getSize(find.byType(ApprovalCard)).height,
      greaterThan(plain),
    );
  });

  testWidgets('read-only details are still accessible but choices are inert', (
    tester,
  ) async {
    final pressed = <String>[];
    var detailsOpened = 0;
    await pumpComponent(
      tester,
      ApprovalCard(
        approval: _approval(),
        decisions: _decisions(pressed),
        state: RequestCardState.readOnly,
        stateMessage: 'Approval is unavailable from this device',
        onMoreOptions: () => detailsOpened++,
      ),
    );
    expect(
      find.text('Approval is unavailable from this device'),
      findsOneWidget,
    );
    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, 'Allow once'))
          .onPressed,
      isNull,
    );
    expect(
      tester
          .widget<OutlinedButton>(find.widgetWithText(OutlinedButton, 'Deny'))
          .onPressed,
      isNull,
    );
    await tester.tap(find.text('Details'));
    expect(detailsOpened, 1);
    expect(pressed, isEmpty);
  });

  testWidgets('U118: checking state shows automatic status without manual verify button or decisions', (
    tester,
  ) async {
    final pressed = <String>[];
    await pumpComponent(
      tester,
      ApprovalCard(
        approval: _approval(),
        decisions: _decisions(pressed),
        state: RequestCardState.checking,
      ),
    );
    expect(find.text('Allow once'), findsNothing);
    expect(find.text('Deny'), findsNothing);
    expect(find.text('Checking'), findsOneWidget);
    expect(find.byKey(const ValueKey('request-check')), findsNothing);
    expect(find.byType(TextButton), findsNothing);
    expect(pressed, isEmpty);
  });

  testWidgets('a native file approval previews the supplied patch', (
    tester,
  ) async {
    final files = approvalFileChanges(
      _approval({
        'method': 'item/fileChange/requestApproval',
        'changes': [
          {
            'path': '/workspace/demo/notes.md',
            'kind': {'type': 'update'},
            'diff': '@@ -41 +41 @@\n-old wording\n+new wording',
          },
          {
            'path': '/workspace/demo/archive.md',
            'kind': {'type': 'update', 'movePath': '/workspace/demo/moved.md'},
          },
        ],
      }),
    );
    expect(files.first.kind, 'update');
    expect(files.last.movePath, '/workspace/demo/moved.md');
    final diff = files.first.toDiff();
    expect(diff.additions, 1);
    expect(diff.deletions, 1);
    await pumpComponent(
      tester,
      ApprovalFileChanges(files: files, expanded: true),
    );
    expect(find.text('notes.md'), findsOneWidget);
    expect(find.text('old wording'), findsOneWidget);
    expect(find.text('new wording'), findsOneWidget);
    expect(find.text('moved.md'), findsOneWidget);
    await tester.tap(find.text('Show diff'));
    await tester.pumpAndSettle();
    expect(find.text('@@ -41 +41 @@'), findsOneWidget);
  });

  for (final brightness in Brightness.values) {
    testWidgets('card and command box use the tokens (${brightness.name})', (
      tester,
    ) async {
      await pumpComponent(
        tester,
        ApprovalCard(approval: _approval(), decisions: _decisions([])),
        brightness: brightness,
      );
      final tokens = tokensFor(brightness);
      final box = tester.widget<Container>(
        find.descendant(
          of: find.byType(CodeBox),
          matching: find.byType(Container),
        ),
      );
      expect((box.decoration as BoxDecoration).color, tokens.surface2);
      final context = tester.element(find.byType(ApprovalCard));
      expect(Theme.of(context).cardTheme.color, tokens.surface);
    });
  }

  for (final locale in appLocales) {
    testWidgets('fits 320 wide with 1.8x text ($locale)', (tester) async {
      await pumpComponent(
        tester,
        ApprovalCard(
          approval: _approval({
            'command':
                'flutter build ios --release --dart-define=SYNTHETIC=true',
          }),
          agent: 'codex',
          subtitle: 'Synthetic conversation · 2 min',
          decisions: [
            ApprovalDecision(
              'Yes, and do not ask again for this command in this session',
              ApprovalDecisionRole.allowBroad,
              () {},
            ),
            ApprovalDecision('Allow once', ApprovalDecisionRole.allow, () {}),
            ApprovalDecision(
              'No, and tell the agent what to do instead',
              ApprovalDecisionRole.deny,
              () {},
            ),
          ],
          showRequest: true,
        ),
        locale: locale,
        size: const Size(320, 640),
        textScale: 1.8,
      );
      expect(tester.takeException(), isNull);
    });
  }
}
