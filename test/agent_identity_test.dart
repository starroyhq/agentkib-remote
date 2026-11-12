import 'dart:ui' as ui;

import 'package:agentkib_remote/ui/agent_identity.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:agentkib_remote/l10n/app_localizations.dart';

const _agents = {
  'codex': 'Codex',
  'claude-code': 'Claude Code',
  'antigravity': 'Antigravity',
  'cursor': 'Cursor',
  'opencode': 'OpenCode',
  'open-claw': 'OpenClaw',
  'hermes': 'Hermes',
  'grok-build': 'Grok Build',
  'deepseek-harness': 'DeepSeek Harness',
  'devin': 'Devin',
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('agent names match Web and preserve unrecognized source identities', () {
    for (final entry in _agents.entries) {
      expect(agentName(entry.key), entry.value);
    }
    expect(agentName('future-agent'), 'future-agent');
    expect(agentName('  future-agent  '), 'future-agent');
    expect(agentName(null), 'Agent');
    expect(agentName(''), 'Agent');
    expect(agentName('  '), 'Agent');
  });

  test('all source marks are bundled and decode as images', () async {
    for (final agent in _agents.keys) {
      final data = await rootBundle.load('assets/agents/$agent.png');
      final codec = await ui.instantiateImageCodec(
        data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
      );
      final frame = await codec.getNextFrame();
      expect(frame.image.width, greaterThan(0), reason: agent);
      expect(frame.image.height, greaterThan(0), reason: agent);
      frame.image.dispose();
      codec.dispose();
    }
  });

  testWidgets('marks remain available across light and dark theme changes', (
    tester,
  ) async {
    for (final brightness in Brightness.values) {
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          theme: ThemeData(brightness: brightness),
          home: Scaffold(
            body: Row(
              children: [
                for (final agent in _agents.keys) AgentMark(agent: agent),
                const AgentMark(agent: 'future-agent'),
              ],
            ),
          ),
        ),
      );
      await tester.runAsync(() async {
        final context = tester.element(find.byType(Row));
        for (final agent in _agents.keys) {
          await precacheImage(AssetImage('assets/agents/$agent.png'), context);
        }
      });
      await tester.pumpAndSettle();
      expect(find.byType(Image), findsNWidgets(_agents.length));
      expect(find.byIcon(Icons.smart_toy_outlined), findsOneWidget);
      for (final agent in ['opencode', 'hermes', 'grok-build']) {
        final mark = find.byWidgetPredicate(
          (widget) => widget is AgentMark && widget.agent == agent,
        );
        expect(
          find.descendant(of: mark, matching: find.byType(ColorFiltered)),
          brightness == Brightness.dark ? findsOneWidget : findsNothing,
          reason: '$agent must remain legible on $brightness surfaces',
        );
      }
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets(
    'adjacent labels are announced once and standalone marks can speak',
    (tester) async {
      final semantics = tester.ensureSemantics();
      try {
        await tester.pumpWidget(
          const MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            home: Scaffold(
              body: Column(
                children: [
                  Row(
                    children: [
                      AgentMark(agent: 'codex'),
                      Text('Codex'),
                    ],
                  ),
                  AgentMark(agent: 'claude-code', excludeFromSemantics: false),
                  AgentMark(agent: 'future-agent', excludeFromSemantics: false),
                ],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.bySemanticsLabel('Codex'), findsOneWidget);
        expect(find.bySemanticsLabel('Claude Code'), findsOneWidget);
        expect(find.bySemanticsLabel('future-agent'), findsOneWidget);
        expect(tester.takeException(), isNull);
      } finally {
        semantics.dispose();
      }
    },
  );
}
