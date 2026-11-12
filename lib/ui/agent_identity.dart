import 'package:flutter/material.dart';
import 'tokens.dart';

// Keep IDs and branding aligned with AgentKib Web's agent-identity package.
// The ID remains the protocol value; the name is only for presentation.
const _names = <String, String>{
  'codex': 'Codex',
  'claude-code': 'Claude Code',
  'antigravity': 'Antigravity',
  'cursor': 'Cursor',
  'opencode': 'OpenCode',
  'open-claw': 'OpenClaw',
  'hermes': 'Hermes',
  'grok-build': 'Grok Build',
  'deepseek-harness': 'DeepSeek Harness',
  // Read-only on the computer for now; named here so its conversations read well.
  'devin': 'Devin',
};

String agentName(String? agent) {
  final name = agent?.trim() ?? '';
  return _names[agent] ?? (name.isEmpty ? 'Agent' : name);
}

class AgentMark extends StatelessWidget {
  const AgentMark({
    super.key,
    required this.agent,
    this.size = 24,
    this.excludeFromSemantics = true,
  });

  final String? agent;
  final double size;
  // Rows already expose the readable agent name alongside their title.
  final bool excludeFromSemantics;

  @override
  Widget build(BuildContext context) {
    Widget mark;
    if (!_names.containsKey(agent)) {
      mark = Icon(Icons.smart_toy_outlined, size: size);
    } else {
      mark = Image.asset(
        'assets/agents/$agent.png',
        width: size,
        height: size,
        fit: BoxFit.contain,
        excludeFromSemantics: true,
      );
      if (Theme.of(context).brightness == Brightness.dark &&
          const {'opencode', 'hermes', 'grok-build'}.contains(agent)) {
        mark = ColorFiltered(
          colorFilter: const ColorFilter.matrix(<double>[
            -1,
            0,
            0,
            0,
            255,
            0,
            -1,
            0,
            0,
            255,
            0,
            0,
            -1,
            0,
            255,
            0,
            0,
            0,
            1,
            0,
          ]),
          child: mark,
        );
      }
      if (agent == 'hermes' || agent == 'grok-build') {
        mark = Opacity(opacity: .92, child: mark);
      }
      if (agent == 'cursor') {
        mark = DecoratedBox(
          decoration: BoxDecoration(
            color: const Color(0xff1d1d1f),
            borderRadius: BorderRadius.circular(AppRadius.sm),
          ),
          child: Padding(padding: const EdgeInsets.all(4), child: mark),
        );
      }
    }
    return Semantics(
      label: excludeFromSemantics ? null : agentName(agent),
      image: !excludeFromSemantics,
      child: ExcludeSemantics(
        child: SizedBox.square(dimension: size, child: mark),
      ),
    );
  }
}
