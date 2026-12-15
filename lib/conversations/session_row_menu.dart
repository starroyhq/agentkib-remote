import 'dart:async';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/strings.dart';
import '../hosts/host_repository.dart';
import '../ui/app_theme.dart';
import '../ui/common.dart';
import '../ui/toast.dart';
import '../ui/tokens.dart';
import 'read_state_repository.dart';

/// Agents whose older management route offers rename, archive and delete.
const _managedAgents = ['codex', 'claude-code'];

/// 工作树指示的无障碍/悬浮文案：状态一律用文字写明，不靠颜色传达。移植自 TS
/// worktree-copy.ts 的 worktreeLabel。
String worktreeLabel(CatalogWorktree worktree, AppLocalizations s) {
  if (worktree.status == 'deleted') {
    return '${s.worktreeDeleted(worktree.name)} · ${worktree.path}';
  }
  if (worktree.status == 'unknown') {
    return '${s.worktreeUnknown(worktree.name)} · ${worktree.path}';
  }
  return [
    s.worktreeRunningIn(worktree.name),
    if (worktree.branch?.isNotEmpty == true)
      '${s.worktreeBranch} ${worktree.branch}',
    worktree.path,
  ].where((value) => value.isNotEmpty).join(' · ');
}

/// 会话页的工作树标签「工作树 <名称> · <分支>」。移植自 TS worktree-copy.ts 的
/// worktreeChip；文件夹不在/状态未知时只保留名称。
String worktreeChip(CatalogWorktree worktree, AppLocalizations s) {
  final chip = s.worktreeChip(worktree.name);
  final present = worktree.status != 'deleted' && worktree.status != 'unknown';
  final branch = worktree.branch;
  return present && branch != null && branch.isNotEmpty
      ? '$chip · $branch'
      : chip;
}

/// 会话行的行尾菜单：不进入会话即可重命名、归档/取消归档（仅原生支持归档的
/// agent，如 Codex）与永久删除。host 决定每个会话提供哪些操作。镜像 TS web
/// 的 SessionRowMenu。
class SessionRowMenu extends ConsumerStatefulWidget {
  const SessionRowMenu({
    super.key,
    required this.session,
    required this.host,
    this.onStatusError,
  });
  final SessionSummary session;
  final HostRepository host;

  /// Reports a short in-place error (and optional retry callback) on this row;
  /// called with `null` when cleared or on success.
  final void Function(String? message, {VoidCallback? onRetry})? onStatusError;

  @override
  ConsumerState<SessionRowMenu> createState() => SessionRowMenuState();
}

class SessionRowMenuState extends ConsumerState<SessionRowMenu> {
  bool _busy = false;

  /// Opens the session row action menu (shared by the trailing `⋯` button and
  /// long-pressing the session row).
  Future<void> open() => _busy ? Future<void>.value() : _open();

  SessionSummary get session => widget.session;
  HostRepository get host => widget.host;
  bool get _canManage => _managedAgents.contains(session.agent);

  bool get _hasDeletePermissions => canDeleteConversation(host, session);

  bool _canPin(AgentKibClient client) =>
      identical(client, host.client) && canChangeConversationPin(host, session);

  @override
  Widget build(BuildContext context) {
    final s = context.strings, colors = AppColors.of(context);
    return Semantics(
      button: true,
      label: s.sessionMenu,
      excludeSemantics: true,
      child: IconButton(
        key: ValueKey('session-menu:${session.id}'),
        // 命名为所做的事；无障碍描述里用行上显示的标题指明是哪个会话。
        tooltip: displaySessionTitle(session.title, s.untitledSession),
        icon: const Icon(Icons.more_horiz),
        color: colors.textSecondary,
        onPressed: _busy ? null : _open,
      ),
    );
  }

  /// 每次打开都重新向 host 读能力：会话可用的操作随其状态变化。
  Future<void> _open() async {
    final s = context.strings;
    final client = host.client;
    if (client == null) return;
    final generation = host.generation;
    final bootId = host.access?.bootId;
    final deviceId = host.access?.device?.id;
    final original = session;
    bool current() =>
        mounted &&
        host.generation == generation &&
        host.access?.bootId == bootId &&
        host.access?.device?.id == deviceId &&
        identical(host.client, client) &&
        session.id == original.id &&
        session.workspaceId == original.workspaceId &&
        session.agent == original.agent;
    final supportsControl = client.supportsControl;
    final experimental = host.access?.experimentalEnabled == true;
    // access 级门控：没有远程控制或未开启实验功能时所有项禁用。
    final readOnly = !supportsControl || !experimental;
    var features = const <String, FeatureAvailability>{};
    if (!readOnly && _canManage) {
      try {
        features = await client.sessionManagementFeatures(
          session.id,
          agent: session.agent,
        );
      } catch (_) {
        // 读失败视作空 features：全部禁用。
        features = const {};
      }
    }
    if (!mounted || !current()) return;

    final reading = ref.read(readStateProvider);
    final showReadMark = reading.supportsSessionMark(session);
    ConversationReadState? readState;
    if (showReadMark) {
      readState = reading.state(session.id) ?? session.readState;
      if (readState == null || !readState.current) {
        readState = await reading.refresh(session.id);
      }
      if (!mounted || !current()) return;
    }
    final readMarkTarget = readState?.unread == true ? 'read' : 'unread';
    final canReadMark =
        showReadMark && readState != null && readState.canManualMark;

    bool enabled(String action) =>
        !readOnly && features[action]?.available == true;

    final archiveAction = session.archived ? 'unarchive' : 'archive';
    final hasArchive =
        features['archive'] != null || features['unarchive'] != null;
    final wasPinned = session.pinned == true;
    final manage = <LiquidGlassMenuItem<String>>[
      if (showReadMark)
        LiquidGlassMenuItem(
          value: 'session-menu-read-state',
          label: readMarkTarget == 'read' ? s.markAsRead : s.markAsUnread,
          icon: readMarkTarget == 'read'
              ? Icons.mark_chat_read_outlined
              : Icons.mark_chat_unread_outlined,
          sfSymbol: readMarkTarget == 'read'
              ? 'envelope.open'
              : 'envelope.badge',
          enabled: canReadMark,
        ),
      if (session.pinningAvailable != null)
        LiquidGlassMenuItem(
          value: 'session-menu-pin',
          label: wasPinned ? s.unpinSession : s.pinSession,
          icon: wasPinned ? Icons.push_pin : Icons.push_pin_outlined,
          sfSymbol: wasPinned ? 'pin.slash' : 'pin',
          enabled: _canPin(client),
        ),
      if (_canManage)
        LiquidGlassMenuItem(
          value: 'session-menu-rename',
          label: s.rename,
          icon: Icons.edit_outlined,
          sfSymbol: 'pencil',
          enabled: enabled('rename'),
        ),
      if (hasArchive)
        LiquidGlassMenuItem(
          value: 'session-menu-archive',
          label: session.archived ? s.unarchive : s.archive,
          icon: session.archived
              ? Icons.unarchive_outlined
              : Icons.archive_outlined,
          sfSymbol: session.archived ? 'tray.and.arrow.up' : 'archivebox',
          enabled: enabled(archiveAction),
        ),
    ];
    final deleteEnabled = enabled('delete') && _hasDeletePermissions;
    final destructive = <LiquidGlassMenuItem<String>>[
      if (features['delete'] != null)
        LiquidGlassMenuItem(
          value: 'session-menu-delete',
          label: s.deleteSession,
          icon: Icons.delete_outline,
          sfSymbol: 'trash',
          // Keep disabled delete neutral grey in both planar fallback and
          // UIKit; only actionable delete uses destructive red (U16).
          destructive: deleteEnabled,
          enabled: deleteEnabled,
        ),
    ];
    final choice = await showLiquidGlassMenu<String>(
      context: context,
      anchorContext: context,
      semanticLabel: s.sessionMenu,
      fitContent: true,
      items: [
        ...manage,
        if (destructive.isNotEmpty)
          if (manage.isNotEmpty)
            LiquidGlassMenuItem(
              value: 'section:destructive',
              label: '',
              displayInline: true,
              children: destructive,
            )
          else
            ...destructive,
      ],
    );
    if (choice == null || !current()) return;
    switch (choice) {
      case 'session-menu-read-state':
        if (canReadMark) {
          await _markReadState(reading, readMarkTarget, readState, current);
        }
      case 'session-menu-pin':
        if (_canPin(client) && wasPinned == (session.pinned == true)) {
          await _togglePin(client, session.id, !wasPinned, current);
        }
      case 'session-menu-rename':
        await _rename();
      case 'session-menu-delete':
        if (deleteEnabled && _hasDeletePermissions) await _delete(current);
      case 'session-menu-archive':
        await _toggleArchive(archiveAction);
    }
  }

  Future<void> _markReadState(
    ReadStateRepository reading,
    String mark,
    ConversationReadState shown,
    bool Function() current,
  ) async {
    if (!mounted || _busy) return;
    setState(() => _busy = true);
    widget.onStatusError?.call(null);
    final s = context.strings;
    try {
      final outcome = await reading.mark(session.id, mark: mark, shown: shown);
      if (!current()) return;
      switch (outcome) {
        case ReadMarkOutcome.updated:
        case ReadMarkOutcome.ignored:
          widget.onStatusError?.call(null);
        case ReadMarkOutcome.conflict:
          widget.onStatusError?.call(s.readStateConflict);
        case ReadMarkOutcome.rateLimited:
          widget.onStatusError?.call(s.diagnosticRateLimited);
        case ReadMarkOutcome.uncertain:
          widget.onStatusError?.call(s.uncertain);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _togglePin(
    AgentKibClient client,
    String sessionId,
    bool pinned,
    bool Function() current,
  ) async {
    if (!mounted || _busy) return;
    setState(() => _busy = true);
    widget.onStatusError?.call(null);
    final s = context.strings;
    try {
      var failed = false;
      try {
        await client.setSessionPinned(sessionId, pinned);
      } on ApiException catch (error) {
        if (!current()) return;
        failed = true;
        final message = switch (error.code) {
          'session_pin_busy' ||
          'session_pin_unavailable' => s.operationUnavailable,
          _ when error.outcomeUnknown => s.uncertain,
          _ => s.errorText(error),
        };
        widget.onStatusError?.call(
          message,
          onRetry: error.outcomeUnknown
              ? null
              : () => _togglePin(client, sessionId, pinned, current),
        );
      }
      // Re-read the host after a confirmed change or an uncertain outcome.
      // A read never resends the pin request.
      if (current()) await host.refresh();
      if (!failed && current()) widget.onStatusError?.call(null);
    } catch (error) {
      if (current()) {
        widget.onStatusError?.call(
          s.errorText(error),
          onRetry: () => _togglePin(client, sessionId, pinned, current),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _rename() async {
    final s = context.strings;
    final values = await inputDialog(context, s.rename, [
      InputField(
        'name',
        s.rename,
        initial: session.title,
        required: true,
        maxLength: 200,
      ),
    ]);
    if (values == null || !mounted) return;
    final name = values['name']!.trim();
    if (name.isEmpty) return;
    await _run('rename', name: name);
  }

  Future<void> _toggleArchive(String action) async {
    final s = context.strings;
    final hostGeneration = host.generation;
    final sessionId = session.id;
    final agent = session.agent;
    final ok = await _run(action);
    if (ok && action == 'archive' && mounted) {
      showAppToast(
        context,
        s.sessionArchived,
        actionLabel: s.undo,
        onAction: () => unawaited(
          _undoArchive(host, hostGeneration, sessionId, agent),
        ),
      );
    }
  }

  static Future<void> _undoArchive(
    HostRepository host,
    int hostGeneration,
    String sessionId,
    String agent,
  ) async {
    final client = host.client;
    if (host.generation != hostGeneration || client == null) return;
    try {
      await client.runSessionManagement(
        sessionId,
        agent: agent,
        action: 'unarchive',
      );
    } catch (_) {
      // Never automatically replay; refresh reflects actual host state.
    }
    if (host.generation == hostGeneration) {
      await host.refresh().catchError((Object _) {});
    }
  }

  Future<void> _delete(bool Function() current) async {
    if (!await confirmConversationDeletion(context, session) || !current()) {
      return;
    }
    await _run('delete');
  }

  /// 跑一个管理动作。接收成功后：删除先把行移出围栏再刷新，其余直接刷新。
  /// 结果不确定时绝不自动重发，删除此情形不移除行。
  Future<bool> _run(String action, {String? name}) async {
    final client = host.client;
    if (!mounted || _busy || client == null) return false;
    widget.onStatusError?.call(null);
    if (action == 'delete' && !_hasDeletePermissions) return false;
    setState(() => _busy = true);
    final s = context.strings;
    try {
      await client.runSessionManagement(
        session.id,
        agent: session.agent,
        action: action,
        name: name,
      );
      if (action == 'delete') host.dropDeletedSession(session.id);
      await host.refresh();
      if (mounted) widget.onStatusError?.call(null);
      return true;
    } on ApiException catch (e) {
      if (!mounted) return false;
      final message = e.controlOutcome == 'not-dispatched'
          ? _notDispatchedReason(s, action, e)
          : e.outcomeUnknown
          ? s.uncertain
          : s.errorText(e);
      widget.onStatusError?.call(
        message,
        onRetry: e.outcomeUnknown ? null : () => _run(action, name: name),
      );
      return false;
    } catch (e) {
      if (!mounted) return false;
      widget.onStatusError?.call(
        s.errorText(e),
        onRetry: () => _run(action, name: name),
      );
      return false;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// 未下发（结果已知为未送达）时按 host 原因映射文案，可由用户手动重试。
  String _notDispatchedReason(
    AppLocalizations s,
    String action,
    ApiException e,
  ) {
    if (action == 'delete' && e.code == 'codex-owner-busy') {
      return s.deleteOwnerBusy;
    }
    if (action == 'delete' &&
        (e.code == 'claude-owner-busy' ||
            e.code == 'claude-background-session-running')) {
      return s.deleteClaudeOwnerBusy;
    }
    return s.errorText(e);
  }
}

bool canDeleteConversation(HostRepository host, SessionSummary session) {
  final access = host.access;
  final device = access?.device;
  if (access?.approved != true || device == null || !device.organize) {
    return false;
  }
  final role = session.orchestration;
  return device.manage || (role?.isLead != true && role?.isWorker != true);
}

bool canChangeConversationPin(HostRepository host, SessionSummary session) =>
    host.client?.supportsControl == true &&
    host.access?.approved == true &&
    host.access?.device?.organize == true &&
    !host.catalogIsStale &&
    !host.catalogIsCached &&
    host.routeState != ConnectionRouteState.recovering &&
    session.pinningAvailable == true;

Future<bool> confirmConversationDeletion(
  BuildContext context,
  SessionSummary session,
) {
  final s = context.strings;
  final role = session.orchestration;
  final impact = _deleteImpactText(s, role);
  return confirmAction(
    context,
    s.deleteSessionTitle,
    session.agent == 'claude-code' ? s.deleteClaudeDetail : s.deleteCodexDetail,
    destructive: true,
    confirmLabel: s.deleteConfirm,
    detail: impact == null
        ? null
        : _deleteImpactBlock(context, impact, isLead: role?.isLead == true),
  );
}

String? _deleteImpactText(AppLocalizations s, SessionOrchestration? role) {
  if (role == null) return null;
  if (role.isWorker) return s.deleteWorkerImpact;
  if (!role.isLead) return null;
  if (role.json case {
    'workers': final int workers,
    'reports': final int reports,
  } when !role.flag('reportsUnavailable') && workers >= 0 && reports >= 0) {
    if (workers > 0 && reports > 0) {
      return s.deleteLeadImpactWorkersAndReports(workers, reports);
    }
    if (workers > 0) return s.deleteLeadImpactWorkers(workers);
    if (reports > 0) return s.deleteLeadImpactReports(reports);
  }
  return s.deleteLeadImpactFallback;
}

Widget _deleteImpactBlock(
  BuildContext context,
  String text, {
  required bool isLead,
}) {
  final colors = AppColors.of(context);
  final dark = Theme.of(context).brightness == Brightness.dark;
  final warning = colors.failed;
  return Container(
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
    decoration: BoxDecoration(
      color: isLead
          ? warning.main.withValues(alpha: dark ? 0.12 : 0.06)
          : colors.surface2,
      border: Border.all(
        color: isLead ? warning.main.withValues(alpha: 0.22) : colors.separator,
      ),
      borderRadius: BorderRadius.circular(AppRadius.sm),
    ),
    child: Text(
      text,
      textAlign: TextAlign.start,
      style: AppText.rowSubtitle.copyWith(
        color: isLead ? warning.text : colors.textPrimary,
      ),
    ),
  );
}
