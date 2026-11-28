import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';

import '../core/strings.dart';
import 'advanced_screen.dart';
import 'conversation_controls.dart';
import 'conversation_status.dart';
import 'project_agent_screen.dart';

/// The conversation's More menu. Rows without permission stay disabled.
/// Details holds execution status, verification, and the host's capabilities.
Future<void> showConversationMenu(
  BuildContext context, {
  required BuildContext anchorContext,
  required ConversationControls controls,
  ContextUsageWatch? usage,
}) async {
  final s = context.strings, c = controls.c;
  final readOnly = !controls.supported || !c.client.supportsControl;
  bool ready(String action) => !readOnly && controls.allowed(action);
  final archived = controls.session.archived;
  final archive = archived ? 'unarchive' : 'archive';
  final open = c.valid && !c.loading && !readOnly;
  final choice = await showLiquidGlassMenu<String>(
    context: context,
    anchorContext: anchorContext,
    semanticLabel: s.controls,
    fitContent: true,
    items: [
      LiquidGlassMenuItem(
        value: 'menu-settings',
        label: s.sessionSettings,
        icon: Icons.tune,
        sfSymbol: 'slider.horizontal.3',
        enabled: open && controls.settingsReadable,
      ),
      LiquidGlassMenuItem(
        value: 'section:edit',
        label: '',
        displayInline: true,
        children: [
          LiquidGlassMenuItem(
            value: 'menu-rename',
            label: s.rename,
            icon: Icons.edit_outlined,
            sfSymbol: 'pencil',
            enabled: ready('rename'),
          ),
          LiquidGlassMenuItem(
            value: 'menu-archive',
            label: archived ? s.unarchive : s.archive,
            icon: archived ? Icons.unarchive_outlined : Icons.archive_outlined,
            sfSymbol: archived ? 'tray.and.arrow.up' : 'archivebox',
            enabled: ready(archive),
          ),
        ],
      ),
      LiquidGlassMenuItem(
        value: 'section:branch',
        label: '',
        displayInline: true,
        children: [
          LiquidGlassMenuItem(
            value: 'menu-fork',
            label: s.fork,
            icon: Icons.call_split,
            sfSymbol: 'arrow.triangle.branch',
            enabled: ready('fork'),
          ),
          if (controls.terminalHandoverReady)
            LiquidGlassMenuItem(
              value: 'menu-terminal-handover',
              label: s.terminalHandover,
              icon: Icons.swap_horiz,
              sfSymbol: 'arrow.left.arrow.right',
            ),
        ],
      ),
      // `projectAgent.lead` is the host's provider capability declaration
      // (sessions of this kind can become a Project Agent), distinct from
      // `orchestration.role` (whether this session is currently a Project Agent).
      if (controls.session.projectAgent?.lead == true)
        LiquidGlassMenuItem(
          value: 'section:project-agent',
          label: '',
          displayInline: true,
          children: [
            LiquidGlassMenuItem(
              value: 'menu-project-agent',
              label: s.projectAgentMenu,
              icon: Icons.hub_outlined,
              sfSymbol: 'person.2',
              enabled: c.valid && !readOnly,
            ),
          ],
        ),
      LiquidGlassMenuItem(
        value: 'section:details',
        label: '',
        displayInline: true,
        children: [
          LiquidGlassMenuItem(
            value: 'menu-controls',
            label: s.details,
            icon: Icons.info_outline,
            sfSymbol: 'info.circle',
            enabled: c.valid,
          ),
        ],
      ),
    ],
  );
  if (choice == null || !context.mounted || !c.valid) return;
  switch (choice) {
    case 'menu-settings':
      await controls.openSettings(context);
    case 'menu-rename':
      await controls.rename(context);
    case 'menu-archive':
      await controls.toggleArchive(context);
    case 'menu-fork':
      await controls.run(context, 'fork');
    case 'menu-terminal-handover':
      await controls.handoverTerminal(context);
    case 'menu-project-agent':
      await Navigator.push<void>(
        context,
        MaterialPageRoute(builder: (_) => ProjectAgentScreen(controller: c)),
      );
    case 'menu-controls':
      await Navigator.push<void>(
        context,
        MaterialPageRoute(
          builder: (_) =>
              AdvancedScreen(controller: c, controls: controls, usage: usage),
        ),
      );
  }
}
