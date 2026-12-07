import 'dart:math' as math;

import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../account/auth_screen.dart';
import '../conversations/catalog_screen.dart';
import '../conversations/new_conversation_screen.dart'
    show allSessionProvidersDisabled;
import '../core/providers.dart';
import '../core/strings.dart';
import '../hosts/computer_switcher_sheet.dart';
import '../hosts/connection_flow.dart';
import '../hosts/host_repository.dart';
import '../ui/app_theme.dart';
import '../ui/chrome.dart';
import '../ui/common.dart';
import '../ui/page_refresh.dart';
import '../ui/tokens.dart';
import 'inbox_controller.dart';
import 'inbox_coverage.dart';
import 'inbox_quick_start.dart';
import 'inbox_recent.dart';
import 'inbox_task_groups.dart';
import 'inbox_delegation.dart';
import 'inbox_items.dart';
import 'inbox_running.dart';
import 'inbox_review.dart';
import '../conversations/read_state_repository.dart';

/// The first tab: what needs the person on the current computer. Without a
/// computer it explains how to connect one; while connecting it shows the
/// pairing steps. A connected computer lists approvals and questions, or shows
/// that all is clear.
class InboxScreen extends ConsumerStatefulWidget {
  const InboxScreen({super.key});

  static const path = '/inbox';

  @override
  ConsumerState<InboxScreen> createState() => _InboxScreenState();
}

class _InboxScreenState extends ConsumerState<InboxScreen>
    with WidgetsBindingObserver, ComputerConnectionFlow<InboxScreen> {
  @override
  String get flowPath => InboxScreen.path;

  bool creating = false;

  Future<void> _start(
    HostRepository host, {
    String? agent,
    String? workspace,
  }) => createConversation(
    context,
    host,
    agent: agent,
    workspaceId: workspace,
    onCreating: (value) {
      if (mounted) setState(() => creating = value);
    },
  );

  Future<void> _refresh() async {
    final host = ref.read(hostProvider);
    if (host.current == null) return;
    if (host.access?.approved != true ||
        host.catalogIsStale ||
        host.routeState == ConnectionRouteState.recovering) {
      await retryCurrentComputer(host);
    } else {
      await perform(
        context,
        ref.read(inboxProvider).refresh,
        errorMessage: (_) => null, // The page already presents the read error.
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final host = ref.watch(hostProvider),
        account = ref.watch(accountProvider),
        inbox = ref.watch(inboxProvider),
        reading = ref.watch(readStateProvider),
        s = context.strings;
    navigateWhenApproved(host);
    final summary = host.taskSummary;
    final directory = summary == null ? null : InboxTaskDirectory(host);
    final running = summary == null
        ? {for (final row in InboxRunning.sessions(inbox)) row.$1.id}
        : const <String>{};
    final shown = {
      ...inbox.waitingSessionIds,
      ...running,
      if (summary == null)
        for (final session in reading.unreadSessions) session.id,
    };
    final idle =
        !inbox.hasItems &&
        (summary == null
            ? running.isEmpty &&
                  reading.unreadSessions.isEmpty &&
                  !inbox.statusUnconfirmed &&
                  !inbox.loading
            : host.taskSummaryCurrent &&
                  summary.coverage.complete &&
                  summary.group(TaskKind.running).count == 0 &&
                  summary.group(TaskKind.needsReview).count == 0);
    final quickStart = idle && InboxQuickStart.pairs(inbox).isNotEmpty;
    final allAgentsDisabled = allSessionProvidersDisabled(host);
    final canCreate = !creating && canCreateConversation(host);
    final connected =
        host.canDisplayConnectedContent ||
        host.client != null &&
            host.access?.approved == true &&
            host.hasCatalogSnapshot &&
            !host.catalogIsStale &&
            host.routeState != ConnectionRouteState.recovering;
    final initialLoading =
        !inbox.hasItems &&
        summary == null &&
        running.isEmpty &&
        reading.unreadSessions.isEmpty &&
        (host.restoringSelection ||
            host.busy && !host.hasCatalogSnapshot ||
            connected && inbox.loading);
    return PageRefresh(
      onRefresh: _refresh,
      initialLoading: initialLoading,
      loadingPadding: const EdgeInsets.symmetric(vertical: 12),
      builder: (context, loading) => ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: EdgeInsets.fromLTRB(
          AppSpace.gutter,
          0,
          AppSpace.gutter,
          math.max(140.0, MediaQuery.paddingOf(context).bottom + 104.0),
        ),
        children: [
          AppLargeTitle(
            s.home,
            actions: [
              if (host.current != null && !allAgentsDisabled)
                LiquidGlassAction(
                  id: 'home-create',
                  icon: Icons.add,
                  sfSymbol: 'plus',
                  label: s.newSession,
                  onPressed: canCreate ? () => _start(host) : null,
                ),
            ],
            padding: const EdgeInsets.only(top: 12, bottom: 8),
          ),
          Row(
            children: [
              Flexible(
                child: CurrentComputerSwitcher(
                  host: host,
                  account: account,
                  onChoice: handleComputerChoice,
                ),
              ),
              if (!allAgentsDisabled)
                ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: MediaQuery.sizeOf(context).width * .42,
                  ),
                  child: InboxCoverage(inbox: inbox, onRefresh: _refresh),
                ),
            ],
          ),
          loading,
          if (host.error != null && connected)
            ErrorNotice(
              host.error!,
              retry: () => perform(context, host.refresh),
            ),
          if (host.current == null && !host.restoringSelection)
            _Welcome(
              busy: host.busy,
              signedIn: account.profile != null,
              onScan: connectByScan,
              onAddress: connectByAddress,
            )
          else if (host.current != null && !connected)
            currentComputerSection(host)
          else if (allAgentsDisabled)
            EmptyState(
              icon: Icons.power_settings_new,
              title: s.allAgentsDisabled,
            )
          else if (connected) ...[
            InboxItems(inbox: inbox, taskDirectory: directory),
            InboxDelegation(
              catalog: host.catalog,
              isSessionExcluded: host.isSessionExcluded,
            ),
            if (quickStart)
              InboxQuickStart(
                inbox: inbox,
                onStart: canCreate
                    ? (agent, workspace) =>
                          _start(host, agent: agent, workspace: workspace)
                    : null,
              ),
            if (summary != null)
              InboxTaskGroups(
                key: ValueKey(('home-tasks', host.generation)),
                summary: summary,
                directory: directory!,
                reading: reading,
              )
            else ...[
              InboxRunning(inbox: inbox, reading: reading),
              InboxReview(repository: reading, running: running),
              _InboxSummary(
                inbox: inbox,
                hasRunning:
                    running.isNotEmpty ||
                    reading.unreadSessions.isNotEmpty ||
                    reading.hasUnconfirmed ||
                    reading.hasUnsupported,
                busy: host.busy,
                onRefresh: _refresh,
              ),
              InboxRecent(inbox: inbox, shown: shown),
            ],
            if (summary != null &&
                idle &&
                !quickStart &&
                summary.group(TaskKind.completed).count == 0 &&
                summary.group(TaskKind.failed).count == 0)
              EmptyState(
                key: const ValueKey('inbox-all-clear'),
                icon: Icons.check_circle_outline,
                title: s.allClear,
              ),
          ],
        ],
      ),
    );
  }
}

class _InboxSummary extends StatelessWidget {
  const _InboxSummary({
    required this.inbox,
    required this.hasRunning,
    required this.busy,
    required this.onRefresh,
  });
  final InboxController inbox;
  final bool hasRunning, busy;
  final VoidCallback onRefresh;

  @override
  Widget build(BuildContext context) {
    final s = context.strings;
    final style = AppText.rowSubtitle.copyWith(
      color: AppColors.of(context).textSecondary,
    );
    Widget retryButton() => LiquidGlassButton(
      key: const ValueKey('inbox-refresh'),
      id: 'inbox-refresh',
      icon: Icons.refresh,
      sfSymbol: 'arrow.clockwise',
      label: s.retry,
      onPressed: busy ? null : onRefresh,
    );
    if (!inbox.hasItems && inbox.loading) {
      return const SizedBox.shrink();
    }
    final unconfirmed = inbox.statusUnconfirmed;
    if (inbox.hasItems && !unconfirmed) return const SizedBox.shrink();
    // Limited coverage or failed reads cannot establish a page-wide success.
    // Running conversations also keep this page from being an empty view.
    if (unconfirmed || hasRunning || inbox.unreported) {
      return Padding(
        padding: const EdgeInsets.only(top: 24),
        child: Semantics(
          key: ValueKey(
            unconfirmed ? 'inbox-check-unconfirmed' : 'inbox-status',
          ),
          liveRegion: unconfirmed,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                unconfirmed
                    ? s.inboxStatusUnknown
                    : inbox.unreported
                    ? s.inboxCheckedNoRequests
                    : s.inboxNoRequests,
                style: style,
              ),
              if (unconfirmed) ...[
                const SizedBox(height: 12),
                Align(alignment: Alignment.centerLeft, child: retryButton()),
              ],
            ],
          ),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.only(top: 48),
      child: EmptyState(
        key: const ValueKey('inbox-all-clear'),
        icon: Icons.check_circle_outline,
        title: s.allClear,
      ),
    );
  }
}

/// How to connect a first computer: scanning, typing an
/// address, and signing in to find computers already linked to the account.
class _Welcome extends StatelessWidget {
  const _Welcome({
    required this.busy,
    required this.signedIn,
    required this.onScan,
    required this.onAddress,
  });
  final bool busy, signedIn;
  final VoidCallback onScan, onAddress;

  @override
  Widget build(BuildContext context) {
    final s = context.strings, colors = AppColors.of(context);
    Widget mark(IconData icon) => SizedBox.square(
      dimension: 56,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: colors.surface,
          borderRadius: BorderRadius.circular(AppRadius.md),
        ),
        child: Icon(icon, color: colors.textPrimary),
      ),
    );
    return Padding(
      padding: const EdgeInsets.only(top: 16, bottom: 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ExcludeSemantics(
            child: Row(
              children: [
                mark(Icons.laptop_mac_outlined),
                const SizedBox(width: 10),
                Icon(Icons.more_horiz, color: colors.textTertiary),
                const SizedBox(width: 10),
                mark(Icons.smartphone_outlined),
              ],
            ),
          ),
          const SizedBox(height: 24),
          Semantics(
            header: true,
            child: Text(
              s.welcomeTitle,
              style: Theme.of(context).textTheme.headlineMedium
                  ?.merge(AppText.largeTitle)
                  .copyWith(fontSize: 28),
            ),
          ),
          const SizedBox(height: 8),
          Text(
            s.welcomeHint,
            style: Theme.of(
              context,
            ).textTheme.bodyLarge?.copyWith(color: colors.textSecondary),
          ),
          const SizedBox(height: 20),
          FilledButton.icon(
            key: const ValueKey('onboarding-scan'),
            onPressed: busy ? null : onScan,
            icon: const Icon(Icons.qr_code_scanner),
            label: Text(s.scanConnect),
          ),
          const SizedBox(height: 12),
          OutlinedButton.icon(
            key: const ValueKey('onboarding-manual'),
            onPressed: busy ? null : onAddress,
            icon: const Icon(Icons.keyboard_outlined),
            label: Text(s.enterAddress),
          ),
          const SizedBox(height: 16),
          if (!signedIn)
            Center(
              child: Wrap(
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    s.haveAccount,
                    style: AppText.rowSubtitle.copyWith(
                      fontSize: 15,
                      color: colors.textSecondary,
                    ),
                  ),
                  TextButton(
                    key: const ValueKey('onboarding-login'),
                    onPressed: () async {
                      if (await openAccountAuthentication(context)) onScan();
                    },
                    style: TextButton.styleFrom(
                      foregroundColor: colors.textPrimary,
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                    ),
                    child: Text(context.strings.findComputers),
                  ),
                ],
              ),
            ),
          Center(
            child: Text(
              s.noSignInNeeded,
              style: AppText.meta.copyWith(color: colors.textSecondary),
            ),
          ),
        ],
      ),
    );
  }
}
