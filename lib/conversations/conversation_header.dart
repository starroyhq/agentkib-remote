import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';

import '../core/strings.dart';
import '../hosts/host_repository.dart';
import '../ui/activity_indicator.dart';
import '../ui/agent_identity.dart';
import '../ui/app_theme.dart';
import '../ui/chrome.dart';
import 'delegation.dart';
import 'session_status_slot.dart';

/// Compact conversation heading shared by the connected page and its preview.
class ConversationHeader extends StatelessWidget {
  const ConversationHeader({
    super.key,
    required this.title,
    required this.session,
    required this.workspace,
    required this.computer,
    required this.actions,
    this.catalog,
    this.host,
    this.shortStatus,
    this.connectionStatus,
    this.reconnecting = false,
    this.terminalClaude = false,
  });

  final String title, workspace, computer;
  final SessionSummary session;
  final ConversationCatalog? catalog;
  final HostRepository? host;
  final String? shortStatus;
  final SessionConnectionStatus? connectionStatus;
  final bool reconnecting, terminalClaude;
  final List<LiquidGlassAction> Function(BuildContext) actions;

  @override
  Widget build(BuildContext context) {
    final s = context.strings;
    final role = session.orchestration;
    final connection = reconnecting
        ? s.statusSlotReconnecting
        : switch (connectionStatus) {
            SessionConnectionStatus.connecting =>
              computer.isEmpty
                  ? s.conversationConnecting
                  : s.connectingComputer(computer),
            SessionConnectionStatus.interrupted => s.connectionLost,
            _ => null,
          };
    final colors = AppColors.of(context);
    String first = workspace;
    String last = computer;
    if (role?.isWorker == true) {
      first = delegationMark(role, s, catalog: catalog, host: host)?.text ?? '';
      last = workspace;
    } else if (role?.isLead == true) {
      first = s.projectAgent;
      last = workspace;
    } else if (terminalClaude) {
      first = s.terminalBadge;
      last = [workspace, computer].where((part) => part.isNotEmpty).join(' · ');
    }
    if (shortStatus != null && connection == null) {
      last = first;
      first = shortStatus!;
    }
    if (first.isEmpty) {
      first = last;
      last = '';
    }
    final style = Theme.of(
      context,
    ).textTheme.labelSmall?.copyWith(color: colors.textSecondary);
    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.35,
      child: AppPageHeader(
        title: title,
        alignTitleStart: true,
        actionsKey: const ValueKey('conversation-actions'),
        actions: actions,
        detailContent: connection != null
            ? Semantics(
                key: const ValueKey('conversation-header-connection'),
                liveRegion: true,
                label: connection,
                excludeSemantics: true,
                child: Row(
                  children: [
                    if (connectionStatus !=
                            SessionConnectionStatus.interrupted ||
                        reconnecting) ...[
                      AppActivityIndicator(
                        size: 11,
                        color: colors.running.main,
                      ),
                      const SizedBox(width: 5),
                    ],
                    Flexible(
                      child: Text(
                        connection,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: style?.copyWith(color: colors.running.text),
                      ),
                    ),
                  ],
                ),
              )
            : Row(
                children: [
                  if (terminalClaude)
                    DecoratedBox(
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        border: Border.all(color: colors.completed.main),
                      ),
                      child: const SizedBox.square(dimension: 7),
                    )
                  else
                    AgentMark(agent: session.agent, size: 13),
                  if (first.isNotEmpty) ...[
                    const SizedBox(width: 5),
                    Expanded(
                      child: Text(
                        last.isEmpty ? first : '$first · $last',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: style,
                      ),
                    ),
                  ],
                ],
              ),
      ),
    );
  }
}

String conversationWorkspaceName(ConversationCatalog? catalog, String id) =>
    catalog?.workspaces
        ?.where((workspace) => workspace.id == id)
        .firstOrNull
        ?.name ??
    '';

/// Only states with an action (or that action in progress) occupy this row.
class ConversationActionCapsule extends StatelessWidget {
  const ConversationActionCapsule({super.key, required this.data});

  final SessionStatusSlotData data;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final amber = data.tone == SessionStatusTone.amber;
    final ink = amber ? colors.waiting.text : colors.textSecondary;
    final action = data.actions.single;
    final status = data.busy ? data.busyTitle ?? data.title : data.title;
    return Center(
      child: MediaQuery.withClampedTextScaling(
        maxScaleFactor: 1.35,
        child: LiquidGlassSurface(
          style: LiquidGlassSurfaceStyle.control,
          radius: 24,
          padding: const EdgeInsetsDirectional.only(start: 12, end: 4),
          child: Row(
            key: data.slotKey,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (data.busy)
                AppActivityIndicator(size: 14, color: ink)
              else
                Icon(data.icon, size: 15, color: ink),
              const SizedBox(width: 6),
              Flexible(
                child: Semantics(
                  liveRegion: true,
                  child: Text(
                    [status, if (data.pill != null) data.pill!].join(' · '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: ink, fontSize: 13),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              TextButton(
                key: action.key,
                style: TextButton.styleFrom(
                  backgroundColor: amber
                      ? colors.waiting.text
                      : colors.prominent,
                  foregroundColor: amber ? colors.surface : colors.onProminent,
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  minimumSize: const Size(44, 32),
                  tapTargetSize: MaterialTapTargetSize.padded,
                ),
                onPressed: action.onPressed,
                child: Text(action.label, maxLines: 1),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Keep the heading legible as messages pass beneath it, then soften its edge.
class ConversationHeaderBackdrop extends StatelessWidget {
  const ConversationHeaderBackdrop({
    super.key,
    required this.scroll,
    required this.headerBottom,
  });

  final ScrollController scroll;
  final double headerBottom;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final background = theme.scaffoldBackgroundColor;
    final opaque =
        LiquidGlassTheme.modeOf(context) == LiquidGlassMode.opaque ||
        MediaQuery.highContrastOf(context);
    return Positioned(
      top: 0,
      left: 0,
      right: 0,
      child: IgnorePointer(
        child: ListenableBuilder(
          listenable: scroll,
          builder: (context, child) =>
              scroll.hasClients &&
                  scroll.position.haveDimensions &&
                  scroll.position.pixels > scroll.position.minScrollExtent + .5
              ? child!
              : const SizedBox.shrink(),
          child: opaque
              ? Column(
                  key: const ValueKey('conversation-header-backdrop'),
                  children: [
                    ColoredBox(
                      key: const ValueKey('conversation-header-opaque-band'),
                      color: background,
                      child: SizedBox(
                        height: headerBottom,
                        width: double.infinity,
                      ),
                    ),
                    ColoredBox(
                      color: theme.dividerColor,
                      child: SizedBox(
                        height: 1 / MediaQuery.devicePixelRatioOf(context),
                        width: double.infinity,
                      ),
                    ),
                  ],
                )
              : DecoratedBox(
                  key: const ValueKey('conversation-header-backdrop'),
                  decoration: BoxDecoration(
                    gradient: progressiveTopEdgeGradient(
                      background,
                      headerBottom: headerBottom,
                    ),
                  ),
                  child: SizedBox(
                    height: headerBottom + kTopScrollEdgeFadeTail,
                    width: double.infinity,
                  ),
                ),
        ),
      ),
    );
  }
}
