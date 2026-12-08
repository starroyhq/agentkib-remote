import 'dart:async';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';

import '../account/computer_names.dart';
import '../core/strings.dart';
import '../files/files_screen.dart';
import '../ui/agent_identity.dart';
import '../ui/app_theme.dart';
import '../ui/common.dart';
import '../ui/duo_layout.dart';
import '../ui/toast.dart';
import 'advanced_screen.dart';
import 'conversation_controls.dart';
import 'conversation_header.dart';
import 'conversation_inspector.dart';
import 'conversation_status.dart';
import 'delegation.dart';
import 'project_agent_screen.dart';
import 'session_row_menu.dart';

Future<void> showConversationMenu(
  BuildContext context, {
  required BuildContext anchorContext,
  required ConversationControls controls,
  ContextUsageWatch? usage,
}) async {
  final s = context.strings, c = controls.c, host = c.host;
  final session = controls.session;
  final capability = c.capabilities;
  final device = host.access?.device;
  final pinned = session.pinned == true;
  final bootId = host.access?.bootId;
  final archive = session.archived ? 'unarchive' : 'archive';

  bool current() =>
      context.mounted &&
      c.valid &&
      host.access?.bootId == bootId &&
      host.access?.device?.id == device?.id;
  bool offered(String action) =>
      capability?.sessionId == session.id &&
      capability!.features.containsKey(action);
  bool canAccessFiles() => current() && host.access?.device?.files == true;
  final lead = host.catalog?.sessions
      .where(
        (candidate) =>
            candidate.id == session.orchestration?.leadId &&
            isSessionVisible(candidate) &&
            !host.isSessionExcluded(candidate.id),
      )
      .firstOrNull;
  final workspace = conversationWorkspaceName(
    host.catalog,
    session.workspaceId,
  );
  final computer = host.current == null
      ? ''
      : context.computerName(host.current!);
  final role = delegationMark(
    session.orchestration,
    s,
    catalog: host.catalog,
    host: host,
  );
  final identity = [
    ?role?.label,
    agentName(session.agent),
    workspace,
    computer,
  ].where((part) => part.isNotEmpty).join(' · ');

  final choice = await showPaneAwarePopover<String>(
    context: context,
    anchorContext: anchorContext,
    width: 294,
    maxHeight: 560,
    fitContent: true,
    semanticLabel: s.sessionMenu,
    builder: (menuContext) {
      Widget item(
        String id,
        String label,
        IconData icon, {
        bool enabled = true,
        bool destructive = false,
      }) {
        final color = destructive && enabled
            ? AppColors.of(menuContext).failed.text
            : null;
        return ListTile(
          key: ValueKey(id),
          dense: true,
          minTileHeight: 44,
          minLeadingWidth: 20,
          horizontalTitleGap: 10,
          enabled: enabled,
          leading: Icon(icon, size: 19, color: color),
          title: Text(label, style: TextStyle(color: color)),
          onTap: enabled ? () => Navigator.pop(menuContext, id) : null,
        );
      }

      return SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 12, 14, 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    displaySessionTitle(session.title, s.untitledSession),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(menuContext).textTheme.titleSmall,
                  ),
                  if (identity.isNotEmpty)
                    Text(
                      identity,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(menuContext).textTheme.labelSmall,
                    ),
                ],
              ),
            ),
            const Divider(height: 1),
            if (session.pinningAvailable != null)
              item(
                'menu-pin',
                pinned ? s.unpinSession : s.pinSession,
                pinned ? Icons.push_pin : Icons.push_pin_outlined,
                enabled: canChangeConversationPin(host, session),
              ),
            if (offered('rename'))
              item(
                'menu-rename',
                s.rename,
                Icons.edit_outlined,
                enabled: controls.allowed('rename'),
              ),
            item(
              'menu-copy-session-id',
              s.menuCopySessionId,
              Icons.copy_outlined,
            ),
            if (offered('fork'))
              item(
                'menu-fork',
                s.fork,
                Icons.call_split,
                enabled: controls.allowed('fork'),
              ),
            if (c.live?.remoteTerminalHandoverAvailable == true)
              item(
                'menu-terminal-handover',
                s.terminalHandover,
                Icons.swap_horiz,
                enabled: controls.terminalHandoverReady,
              ),
            if (offered('archive') || offered('unarchive'))
              item(
                'menu-archive',
                session.archived ? s.unarchive : s.archive,
                Icons.archive_outlined,
                enabled: controls.allowed(archive),
                destructive: !session.archived,
              ),
            if (offered('delete'))
              item(
                'menu-delete',
                s.deleteSession,
                Icons.delete_outline,
                enabled:
                    controls.allowed('delete') &&
                    canDeleteConversation(host, session),
                destructive: true,
              ),
            const Divider(height: 1),
            item(
              'menu-changes',
              s.menuChanges,
              Icons.difference_outlined,
              enabled: canAccessFiles(),
            ),
            item(
              'menu-files',
              s.filesShort,
              Icons.folder_open_outlined,
              enabled: canAccessFiles(),
            ),
            if (lead != null)
              item(
                'menu-open-lead',
                s.menuOpenLead,
                Icons.account_tree_outlined,
              ),
            const Divider(height: 1),
            if (session.projectAgent?.lead == true)
              item(
                'menu-project-agent',
                s.projectAgentMenu,
                Icons.hub_outlined,
                enabled: controls.supported && c.client.supportsControl,
              ),
            if (controls.settingsReadable)
              item(
                'menu-settings',
                s.sessionSettings,
                Icons.tune,
                enabled:
                    !c.loading &&
                    controls.supported &&
                    c.client.supportsControl,
              ),
            item('menu-controls', s.details, Icons.info_outline),
          ],
        ),
      );
    },
  );
  if (choice == null || !context.mounted || !current()) return;
  // The menu is a snapshot. Recheck the actual grant and session state when
  // selecting a row, after a confirmation, and before applying a result.
  switch (choice) {
    case 'menu-pin':
      if (!canChangeConversationPin(host, controls.session) ||
          pinned != (controls.session.pinned == true)) {
        return;
      }
      try {
        await perform(
          context,
          () => c.client.setSessionPinned(session.id, !pinned),
          errorMessage: (error) => error is ApiException && error.outcomeUnknown
              ? s.uncertain
              : s.errorText(error),
        );
      } finally {
        if (current()) unawaited(host.refresh().catchError((Object _) {}));
      }
    case 'menu-copy-session-id':
      await Clipboard.setData(ClipboardData(text: session.id));
      if (context.mounted && current()) {
        showAppToast(context, s.copied, success: true);
      }
    case 'menu-rename':
      if (controls.allowed('rename')) await controls.rename(context);
    case 'menu-archive':
      if (controls.allowed(archive)) await controls.toggleArchive(context);
    case 'menu-fork':
      if (controls.allowed('fork')) await controls.run(context, 'fork');
    case 'menu-terminal-handover':
      if (controls.terminalHandoverReady) {
        await controls.handoverTerminal(context);
      }
    case 'menu-delete':
      bool canDelete() =>
          current() &&
          controls.allowed('delete') &&
          canDeleteConversation(host, controls.session);
      if (!canDelete() ||
          !await confirmConversationDeletion(context, controls.session) ||
          !context.mounted ||
          !canDelete()) {
        return;
      }
      final deleted = await perform(
        context,
        () async {
          await c.client.runSessionManagement(
            session.id,
            agent: session.agent,
            action: 'delete',
          );
          return true;
        },
        errorMessage: (error) => error is ApiException && error.outcomeUnknown
            ? s.uncertain
            : s.errorText(error),
      );
      if (deleted == true && context.mounted && current()) {
        host.dropDeletedSession(session.id);
        Navigator.maybePop(context);
        unawaited(host.refresh().catchError((Object _) {}));
      }
    case 'menu-open-lead':
      if (lead != null && controls.session.orchestration?.leadId == lead.id) {
        final currentLead = host.catalog?.sessions
            .where(
              (candidate) =>
                  candidate.id == lead.id &&
                  isSessionVisible(candidate) &&
                  !host.isSessionExcluded(candidate.id),
            )
            .firstOrNull;
        if (currentLead != null) {
          GoRouter.maybeOf(context)?.push(
            '/conversation/${Uri.encodeComponent(currentLead.id)}',
            extra: currentLead,
          );
        }
      }
    case 'menu-changes':
      if (canAccessFiles()) {
        await showConversationChanges(
          context,
          host: host,
          workspaceId: session.workspaceId,
          sessionId: session.id,
        );
      }
    case 'menu-files':
      if (canAccessFiles()) {
        if (ConversationInspectorNavigation.maybeOf(context)?.openFiles() ==
            true) {
          return;
        }
        await Navigator.of(context).push<void>(
          MaterialPageRoute(
            builder: (_) => FilesScreen(
              host: host,
              workspaceId: session.workspaceId,
              sessionId: session.id,
              openDirectory: true,
            ),
          ),
        );
      }
    case 'menu-settings':
      if (controls.settingsReadable) await controls.openSettings(context);
    case 'menu-project-agent':
      if (controls.session.projectAgent?.lead != true ||
          !controls.supported ||
          !c.client.supportsControl) {
        return;
      }
      await Navigator.push<void>(
        context,
        MaterialPageRoute(builder: (_) => ProjectAgentScreen(controller: c)),
      );
    case 'menu-controls':
      if (ConversationInspectorNavigation.maybeOf(context)?.openDetails() ==
          true) {
        return;
      }
      await Navigator.push<void>(
        context,
        MaterialPageRoute(
          builder: (_) =>
              AdvancedScreen(controller: c, controls: controls, usage: usage),
        ),
      );
  }
}
