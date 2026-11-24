import 'package:flutter/material.dart';

import '../core/strings.dart';
import '../ui/popover_menu.dart';
import 'advanced_screen.dart';
import 'conversation_controls.dart';
import 'conversation_status.dart';
import 'project_agent_screen.dart';
import 'queue_sheet.dart';

enum _MenuAction {
  settings,
  goal,
  queue,
  rename,
  archive,
  fork,
  manage,
  terminalHandover,
  context,
  controls,
  projectAgent,
}

/// The conversation's "More" menu next to [anchorContext]: settings, goal
/// and queue open sheets; rename asks for the name; archive, fork and taking
/// over or releasing execution confirm first. Rows the computer has not
/// granted are disabled with the reason. With [usage], a row shows the
/// context usage and opens its report. The last row opens the remaining
/// controls: verification, execution ownership and the host's capabilities.
Future<void> showConversationMenu(
  BuildContext context, {
  required BuildContext anchorContext,
  required ConversationControls controls,
  ContextUsageWatch? usage,
}) async {
  final s = context.strings, c = controls.c;
  final readOnly = !controls.supported || !c.client.supportsControl;
  String? reason(String action) => readOnly
      ? s.readOnly
      : controls.has(action) ||
            {'adopt', 'release'}.contains(action) &&
                c.host.access?.experimentalEnabled == true
      ? controls.unavailableReason(s, action)
      : s.unsupported;
  bool ready(String action) => !readOnly && controls.allowed(action);
  final archived = controls.session.archived;
  final archive = archived ? 'unarchive' : 'archive';
  final manage = controls.managed ? 'release' : 'adopt';
  final pending = controls.queue == null ? null : controls.pendingQueue.length;
  final open = c.valid && !c.loading && !readOnly;
  usage?.observe(c);
  final percent = usage?.status(c) == 'ready' ? usage!.percent : null;
  final choice = await showPopoverMenu<_MenuAction>(
    context,
    anchorContext: anchorContext,
    semanticLabel: s.controls,
    sections: [
      [
        PopoverMenuItem(
          id: 'menu-settings',
          value: _MenuAction.settings,
          label: s.sessionSettings,
          icon: Icons.tune,
          enabled: open && controls.settingsReadable,
          reason: readOnly
              ? s.readOnly
              : controls.settingsReadable
              ? null
              : s.unsupported,
        ),
        PopoverMenuItem(
          id: 'menu-goal',
          value: _MenuAction.goal,
          label: s.goals,
          icon: Icons.track_changes,
          enabled: open && controls.goalReadable,
          reason: readOnly
              ? s.readOnly
              : controls.goalReadable
              ? null
              : s.unsupported,
        ),
        PopoverMenuItem(
          id: 'menu-queue',
          value: _MenuAction.queue,
          label: s.queue,
          icon: Icons.format_list_numbered,
          trailing: pending == null || pending == 0 ? null : '$pending',
          enabled: open && controls.queueReadable,
          reason: readOnly
              ? s.readOnly
              : controls.queueReadable
              ? null
              : s.unsupported,
        ),
      ],
      [
        PopoverMenuItem(
          id: 'menu-rename',
          value: _MenuAction.rename,
          label: s.rename,
          icon: Icons.edit_outlined,
          enabled: ready('rename'),
          reason: reason('rename'),
        ),
        PopoverMenuItem(
          id: 'menu-archive',
          value: _MenuAction.archive,
          label: archived ? s.unarchive : s.archive,
          icon: archived ? Icons.unarchive_outlined : Icons.archive_outlined,
          enabled: ready(archive),
          reason: reason(archive),
        ),
      ],
      [
        PopoverMenuItem(
          id: 'menu-fork',
          value: _MenuAction.fork,
          label: s.fork,
          icon: Icons.call_split,
          enabled: ready('fork'),
          reason: reason('fork'),
        ),
        if (controls.legacyOwnershipVisible)
          PopoverMenuItem(
            id: 'menu-manage',
            value: _MenuAction.manage,
            label: controls.managed ? s.release : s.adopt,
            icon: Icons.back_hand_outlined,
            enabled: !readOnly && controls.manageReady,
            reason: reason(manage),
          ),
        if (controls.terminalHandoverReady)
          PopoverMenuItem(
            id: 'menu-terminal-handover',
            value: _MenuAction.terminalHandover,
            label: s.terminalHandover,
            icon: Icons.swap_horiz,
          ),
      ],
      // On older hosts the project page still checks the session's eligibility.
      if (controls.session.projectAgent?.lead ?? controls.supported)
        [
          PopoverMenuItem(
            id: 'menu-project-agent',
            value: _MenuAction.projectAgent,
            label: s.projectAgentMenu,
            icon: Icons.hub_outlined,
            enabled: c.valid && !readOnly,
            reason: readOnly ? s.readOnly : null,
          ),
        ],
      [
        if (usage != null)
          PopoverMenuItem(
            id: 'menu-context',
            value: _MenuAction.context,
            label: s.contextUsage,
            icon: Icons.data_usage,
            trailing: percent == null ? null : '${percent.round()}%',
            enabled: c.valid,
          ),
        PopoverMenuItem(
          id: 'menu-controls',
          value: _MenuAction.controls,
          label: s.controls,
          icon: Icons.info_outline,
          enabled: c.valid,
        ),
      ],
    ],
  );
  if (choice == null || !context.mounted || !c.valid) return;
  switch (choice) {
    case _MenuAction.settings:
      await controls.openSettings(context);
    case _MenuAction.goal:
      await controls.openGoal(context);
    case _MenuAction.queue:
      await showQueueSheet(context, controls);
    case _MenuAction.rename:
      await controls.rename(context);
    case _MenuAction.archive:
      await controls.toggleArchive(context);
    case _MenuAction.fork:
      await controls.run(context, 'fork');
    case _MenuAction.manage:
      await controls.manage(context);
    case _MenuAction.terminalHandover:
      await controls.handoverTerminal(context);
    case _MenuAction.context:
      await showContextUsage(context, c, usage!);
    case _MenuAction.projectAgent:
      await Navigator.push<void>(
        context,
        MaterialPageRoute(builder: (_) => ProjectAgentScreen(controller: c)),
      );
    case _MenuAction.controls:
      await Navigator.push<void>(
        context,
        MaterialPageRoute(
          builder: (_) => AdvancedScreen(controller: c, controls: controls),
        ),
      );
  }
}
