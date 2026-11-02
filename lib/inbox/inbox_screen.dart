import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../account/auth_screen.dart';
import '../core/providers.dart';
import '../core/strings.dart';
import '../hosts/computer_switcher_sheet.dart';
import '../hosts/connection_flow.dart';
import '../hosts/host_repository.dart';
import '../ui/app_theme.dart';
import '../ui/chrome.dart';
import '../ui/common.dart';
import '../ui/group.dart';
import '../ui/tokens.dart';
import 'inbox_controller.dart';
import 'inbox_items.dart';
import 'inbox_running.dart';

/// The first tab: what needs the person on the current computer. Without a
/// computer it explains how to connect one; while connecting it shows the
/// pairing steps. A connected computer lists the approvals, questions and
/// operations to verify, or shows that all is clear.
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

  Future<void> _refresh() async {
    final host = ref.read(hostProvider);
    if (host.current == null) return;
    if (host.access?.approved != true ||
        host.catalogIsStale ||
        host.routeState == ConnectionRouteState.recovering) {
      await retryCurrentComputer(host);
    } else {
      await perform(context, ref.read(inboxProvider).refresh);
    }
  }

  @override
  Widget build(BuildContext context) {
    final host = ref.watch(hostProvider),
        account = ref.watch(accountProvider),
        inbox = ref.watch(inboxProvider),
        s = context.strings;
    navigateWhenApproved(host);
    final connected =
        host.canDisplayConnectedContent ||
        host.client != null &&
            host.access?.approved == true &&
            host.hasCatalogSnapshot &&
            !host.catalogIsStale &&
            host.routeState != ConnectionRouteState.recovering;
    return RefreshIndicator(
      onRefresh: _refresh,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(
          AppSpace.gutter,
          0,
          AppSpace.gutter,
          120,
        ),
        children: [
          AppLargeTitle(
            s.inbox,
            padding: const EdgeInsets.only(top: 12, bottom: 8),
          ),
          CurrentComputerSwitcher(
            host: host,
            account: account,
            onChoice: handleComputerChoice,
          ),
          if (host.busy || host.restoringSelection)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 16),
              child: LinearProgressIndicator(),
            ),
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
          else if (connected) ...[
            InboxItems(inbox: inbox),
            if (inbox.hasItems && inbox.unreported)
              Text(
                s.inboxUnreported(InboxController.limit),
                key: const ValueKey('inbox-unreported'),
                style: AppText.rowSubtitle.copyWith(
                  color: AppColors.of(context).textSecondary,
                ),
              ),
            // What runs now, after what needs the person.
            InboxRunning(inbox: inbox),
            if (!inbox.hasItems)
              inbox.loading
                  ? const Padding(
                      padding: EdgeInsets.only(top: 64),
                      child: Center(child: CircularProgressIndicator()),
                    )
                  : Padding(
                      // Closer under the conversations in progress.
                      padding: EdgeInsets.only(
                        top: InboxRunning.sessions(inbox).isEmpty ? 48 : 24,
                      ),
                      child: EmptyState(
                        key: const ValueKey('inbox-all-clear'),
                        icon: Icons.check_circle_outline,
                        title: s.allClear,
                        // Without the computer's report, "all clear" covers
                        // only the conversations that were checked.
                        message: inbox.unreported
                            ? s.inboxUnreported(InboxController.limit)
                            : s.allClearHint,
                        action: LiquidGlassButton(
                          key: const ValueKey('inbox-refresh'),
                          id: 'inbox-refresh',
                          icon: Icons.refresh,
                          sfSymbol: 'arrow.clockwise',
                          label: s.refresh,
                          onPressed: host.busy ? null : _refresh,
                        ),
                      ),
                    ),
          ],
        ],
      ),
    );
  }
}

/// How to connect a first computer: the three steps, scanning, typing an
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
    Widget step(int number, String title, String hint) => Padding(
      padding: const EdgeInsets.all(16),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox.square(
            dimension: 26,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: colors.prominent,
                shape: BoxShape.circle,
              ),
              child: Center(
                child: Text(
                  '$number',
                  style: AppText.tag.copyWith(color: colors.onProminent),
                ),
              ),
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: AppText.rowTitle.copyWith(color: colors.textPrimary),
                ),
                const SizedBox(height: 2),
                Text(
                  hint,
                  style: AppText.rowSubtitle.copyWith(
                    color: colors.textSecondary,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
    return Padding(
      padding: const EdgeInsets.only(top: 16),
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
          AppGroup(
            separatorIndent: 16,
            children: [
              step(1, s.welcomeStep1, s.welcomeStep1Hint),
              step(2, s.welcomeStep2, s.welcomeStep2Hint),
              step(3, s.welcomeStep3, s.welcomeStep3Hint),
            ],
          ),
          const SizedBox(height: 24),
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
              style: AppText.meta.copyWith(color: colors.textTertiary),
            ),
          ),
        ],
      ),
    );
  }
}
