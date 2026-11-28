import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../account/computer_names.dart';
import '../account/account_scope.dart';
import '../account/auth_screen.dart';
import '../core/providers.dart';
import '../core/reason_codes.dart';
import '../core/strings.dart';
import '../ui/app_theme.dart';
import '../ui/common.dart';
import '../ui/computer_row.dart';
import '../ui/group.dart';
import '../ui/toast.dart';
import '../ui/tokens.dart';
import 'computer_details_screen.dart';
import 'computer_switcher_sheet.dart';
import 'computers_screen.dart';
import 'connection_route_label.dart';
import 'host_repository.dart';
import 'pairing_sheet.dart';

/// Connecting and pairing a computer from a page: scan or type an address,
/// confirm it, pair, and leave for the inbox once the computer approves.
///
/// Navigation after approval belongs only to the foreground flow that started
/// it, on the page at [flowPath]; a restored, cancelled or backgrounded flow
/// never navigates.
mixin ComputerConnectionFlow<T extends ConsumerStatefulWidget>
    on ConsumerState<T>, WidgetsBindingObserver {
  /// Route path of the page that owns this flow.
  String get flowPath;

  GoRouter? _router;
  int? _flowGeneration;
  int? _flowAccountGeneration;
  String? _flowAddress;
  int _flowSerial = 0;
  bool _navigationScheduled = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final router = GoRouter.of(context);
    if (identical(_router, router)) return;
    _router?.routerDelegate.removeListener(_routeChanged);
    _router = router;
    router.routerDelegate.addListener(_routeChanged);
  }

  void _routeChanged() {
    if (_router?.routerDelegate.currentConfiguration.uri.path != flowPath) {
      cancelConnectionFlow();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) cancelConnectionFlow();
  }

  @override
  void dispose() {
    cancelConnectionFlow();
    _router?.routerDelegate.removeListener(_routeChanged);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  void cancelConnectionFlow() {
    ++_flowSerial;
    _flowGeneration = null;
    _flowAddress = null;
    _navigationScheduled = false;
  }

  void _startNavigation(HostRepository host, {String? address}) {
    cancelConnectionFlow();
    _flowGeneration = host.generation;
    _flowAddress = address ?? host.current?.address;
    _flowAccountGeneration = ref.read(accountProvider).identityGeneration;
  }

  bool _ownsFlow(HostRepository host) =>
      mounted &&
      _flowGeneration == host.generation &&
      _flowAddress == host.current?.address &&
      _flowAccountGeneration == ref.read(accountProvider).identityGeneration &&
      _router?.routerDelegate.currentConfiguration.uri.path == flowPath &&
      ModalRoute.of(context)?.isCurrent == true &&
      (WidgetsBinding.instance.lifecycleState == null ||
          WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed);

  /// Call from `build`: leaves for the inbox once the computer this page's
  /// flow is pairing with approves this device.
  /// 目录可用即离开，新目录还在读取时的缓存目录也算。
  void navigateWhenApproved(HostRepository host) {
    if (!_ownsFlow(host) ||
        host.connecting ||
        host.catalogIsStale ||
        host.access?.approved != true ||
        _navigationScheduled) {
      return;
    }
    _navigationScheduled = true;
    final serial = _flowSerial;
    // The repository polls pending pairing. Navigation belongs only to the
    // foreground flow that initiated it, never a restored or cancelled flow.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (serial != _flowSerial) return;
      _navigationScheduled = false;
      if (!_ownsFlow(host) ||
          host.connecting ||
          host.catalogIsStale ||
          host.access?.approved != true) {
        return;
      }
      cancelConnectionFlow();
      // The toast sits on the root overlay, above the inbox it leads to.
      final computer = host.current;
      final name = computer == null ? null : context.computerName(computer);
      if (name != null) {
        showAppToast(context, context.strings.connectedTo(name));
      }
      context.go('/inbox');
    });
  }

  /// Opens the pairing sheet for the current computer when it still needs
  /// this device paired or approved, then leaves for the inbox once it
  /// approves.
  Future<void> openPairing(HostRepository host) async {
    if (!mounted || host.current == null || !host.requiresAuthorization) {
      return;
    }
    if (host.access?.accountLogin case final login? when !login.bound) {
      await retryCurrentComputer(host);
      if (!mounted || host.access?.accountLogin?.bound != true) return;
    }
    final generation = host.generation;
    await showPairingSheet(
      context,
      host: host,
      onPair: (code, name) async {
        if (host.generation != generation) return;
        _startNavigation(host);
        try {
          await host.pair(code, name);
        } catch (_) {
          // The sheet shows the repository's error.
        }
      },
      onCancel: () {
        cancelConnectionFlow();
        if (host.generation == generation) host.disconnect();
      },
      onCancelPairing: () {
        cancelConnectionFlow();
        perform(context, host.cancelPairing);
      },
    );
    if (mounted) navigateWhenApproved(host);
  }

  Future<void> connectTo(
    String address, {
    String? name,
    AccountIdentity? identity,
  }) async {
    if (!mounted || identity != null && !identity.valid) return;
    cancelConnectionFlow();
    final repository = ref.read(hostProvider);
    final connection = await perform(
      context,
      () async => HostRepository.connection(address),
    );
    if (connection == null || !mounted) return;
    if (HostRepository.isOfficialRelay(connection.baseUri) &&
        ref.read(accountProvider).profile == null) {
      await openAccountAuthentication(context);
      if (!mounted || ref.read(accountProvider).profile == null) return;
    }
    final epoch = repository.generation;
    if (!await confirmAction(
          context,
          context.strings.connect,
          '${connection.baseUri.origin}\n\n${connection.isLan ? context.strings.lanWarning : context.strings.pairHint}',
        ) ||
        !mounted) {
      return;
    }
    if (repository.generation != epoch || identity != null && !identity.valid) {
      return;
    }
    final work = perform(
      context,
      () => repository.connect(address, name: name),
    );
    _startNavigation(repository, address: connection.baseUri.origin);
    await work;
    if (!mounted) return;
    if (repository.current?.address == connection.baseUri.origin &&
        repository.requiresAuthorization &&
        repository.access!.status != 'ended') {
      await openPairing(repository);
    } else {
      navigateWhenApproved(repository);
    }
  }

  /// Asks for an address typed by hand, then connects.
  Future<void> connectByAddress() async {
    cancelConnectionFlow();
    final value = await showAddressSheet(context);
    if (value != null && mounted) await connectTo(value);
  }

  /// Scans a computer's QR code, then connects.
  Future<void> connectByScan() async {
    cancelConnectionFlow();
    final value = await Navigator.of(
      context,
      rootNavigator: true,
    ).push<String>(MaterialPageRoute(builder: (_) => const ScannerScreen()));
    if (value != null && mounted) await connectTo(value);
  }

  /// Runs what the person chose in the computer switcher.
  Future<void> handleComputerChoice(ComputerChoice choice) => switch (choice) {
    ConnectComputer(:final address, :final name, :final fromAccount) =>
      connectTo(
        address,
        name: name,
        identity: fromAccount
            ? AccountIdentity(ref.read(accountProvider))
            : null,
      ),
    EnterComputerAddress() => connectByAddress(),
    ScanComputer() => connectByScan(),
  };

  /// Connection failures are represented by the page, so a retry does not
  /// also show an error dialog on top of the connection state.
  Future<void> retryCurrentComputer(HostRepository host) async {
    final selected = host.current;
    if (selected == null) return;
    try {
      if (HostRepository.isOfficialRelay(Uri.parse(selected.address)) &&
          ref.read(accountProvider).profile == null) {
        await openAccountAuthentication(context);
        if (!mounted || ref.read(accountProvider).profile == null) return;
      }
      if (host.client == null || host.current?.address != selected.address) {
        await host.connect(selected.address, name: selected.name);
      } else {
        await host.ensureConnected();
      }
    } catch (_) {
      // The repository keeps the selected computer and exposes its error.
    }
  }

  /// The current computer on a page: once approved, a row that opens its
  /// details; before that, where pairing stands, with the way back into the
  /// pairing sheet, cancelling a pending request or disconnecting.
  Widget currentComputerSection(HostRepository host) {
    final s = context.strings;
    final colors = AppColors.of(context);
    final computer = host.current!;
    final access = host.access;
    final hostGeneration = host.generation;
    final connection = computerConnection(host);
    final connected =
        host.client != null &&
        access?.approved == true &&
        !host.catalogIsStale &&
        host.routeState != ConnectionRouteState.recovering;
    final displayConnected = host.canDisplayConnectedContent || connected;
    final account = ref.read(accountProvider);
    final relayExhausted =
        host.routeState != ConnectionRouteState.lan &&
        account.relayUsageError == null &&
        account.relayUsage?.exhausted == true &&
        account.computerAt(computer.address) != null;
    final needsLogin =
        access?.accountLogin?.bound == false ||
        host.error is ApiException &&
            const {
              'account_login_required',
              'account_mismatch',
              'account_binding_required',
            }.contains((host.error as ApiException).code);
    if (needsLogin) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 24),
        child: EmptyState(
          key: const ValueKey('computer-account-login'),
          icon: Icons.account_circle_outlined,
          title: s.officialAccountRequired,
          message:
              host.error is ApiException &&
                  (host.error as ApiException).code == 'account_mismatch'
              ? s.accountMismatch
              : s.officialAccountHint,
          action: LiquidGlassButton(
            label: ref.read(accountProvider).profile == null
                ? s.login
                : s.retryConnection,
            onPressed: host.busy ? null : () => retryCurrentComputer(host),
          ),
        ),
      );
    }
    if (!host.requiresAuthorization) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            AppGroup(
              children: [
                ComputerRow(
                  key: const ValueKey('current-computer'),
                  name: context.computerName(computer),
                  tone: connection.tone,
                  state: connection.label(context),
                  detail: access?.device?.name,
                  selected: true,
                  trailing: connected
                      ? Icon(
                          Icons.chevron_right,
                          size: AppIconSize.small,
                          color: colors.textTertiary,
                        )
                      : null,
                  onTap: connected
                      ? () => context.push(ComputerDetailsScreen.path)
                      : null,
                ),
              ],
            ),
            if (displayConnected)
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 8, 14, 0),
                child: ConnectionRouteLabel(host: host),
              )
            else ...[
              () {
                final catalogReason = host.error == null
                    ? null
                    : resolveReasonCode(
                        host.error!,
                        Localizations.localeOf(context),
                        scope: ReasonScope.catalog,
                      );
                final recognizedCatalogReason =
                    catalogReason != null && catalogReason.recognized
                    ? catalogReason
                    : null;
                final detailText = host.connecting
                    ? s.connectingComputer(context.computerName(computer))
                    : relayExhausted
                    ? s.relayUsageExhausted
                    : recognizedCatalogReason?.phrase ??
                          s.computerConnectionUnavailable;
                final showRetry =
                    recognizedCatalogReason == null ||
                    recognizedCatalogReason.action != ReasonActionKind.none;
                final retryLabel = recognizedCatalogReason == null
                    ? s.retryConnection
                    : (reasonActionLabel(recognizedCatalogReason.action, s) ??
                          s.retryConnection);
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const SizedBox(height: 12),
                    Text(
                      detailText,
                      style: AppText.rowSubtitle.copyWith(
                        color: colors.textSecondary,
                      ),
                    ),
                    if (showRetry) ...[
                      const SizedBox(height: 12),
                      Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: LiquidGlassButton(
                          key: const ValueKey('computer-retry'),
                          id: 'computer-retry',
                          label: retryLabel,
                          icon: Icons.refresh,
                          sfSymbol: 'arrow.clockwise',
                          onPressed: host.busy || host.restoringSelection
                              ? null
                              : () => retryCurrentComputer(host),
                        ),
                      ),
                    ],
                  ],
                );
              }(),
            ],
          ],
        ),
      );
    }
    // The computer ended this device's pairing, or this phone did when its
    // account login ended: the computer stays listed and pairs again with a
    // new code. Scanning remains for a computer whose address changed.
    if (access?.status == 'ended') {
      return Padding(
        padding: const EdgeInsets.only(top: 48),
        child: EmptyState(
          key: const ValueKey('computer-revoked'),
          icon: Icons.remove_moderator_outlined,
          title: s.revokedComputerTitle,
          action: Wrap(
            spacing: 8,
            runSpacing: 8,
            alignment: WrapAlignment.center,
            children: [
              LiquidGlassButton(
                key: const ValueKey('computer-revoked-pair'),
                id: 'computer-revoked-pair',
                prominent: true,
                icon: Icons.link,
                sfSymbol: 'link',
                label: s.pairAgain,
                onPressed: host.busy
                    ? null
                    : () => connectTo(computer.address, name: computer.name),
              ),
              LiquidGlassButton(
                key: const ValueKey('computer-revoked-scan'),
                id: 'computer-revoked-scan',
                icon: Icons.qr_code_scanner,
                sfSymbol: 'qrcode.viewfinder',
                label: s.scanConnect,
                onPressed: host.busy ? null : connectByScan,
              ),
            ],
          ),
        ),
      );
    }
    final pending = access?.status == 'pending';
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AppGroup(
            children: [
              ComputerRow(
                key: const ValueKey('pairing-computer'),
                name: context.computerName(computer),
                tone: pending ? StatusTone.waiting : StatusTone.neutral,
                state: host.busy
                    ? s.connecting
                    : pending
                    ? s.awaitingPairing
                    : s.needsPairing,
                detail: computer.address,
                hint: pending
                    ? '${s.verificationDigits} ${access?.pending?.verification ?? ''}'
                    : null,
              ),
            ],
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (access != null)
                LiquidGlassButton(
                  key: const ValueKey('pair-open'),
                  id: 'pair-open',
                  prominent: true,
                  icon: Icons.link,
                  sfSymbol: 'link',
                  label: s.continuePairing,
                  onPressed: host.busy ? null : () => openPairing(host),
                ),
              if (pending)
                TextButton(
                  key: const ValueKey('pair-cancel-inline'),
                  onPressed: host.busy
                      ? null
                      : () {
                          cancelConnectionFlow();
                          perform(context, host.cancelPairing);
                        },
                  child: Text(s.cancelPairing),
                )
              else
                TextButton(
                  key: const ValueKey('pair-disconnect'),
                  onPressed: () async {
                    if (await confirmAction(
                          context,
                          s.disconnect,
                          s.disconnectHint,
                        ) &&
                        mounted &&
                        host.generation == hostGeneration) {
                      cancelConnectionFlow();
                      host.disconnect();
                    }
                  },
                  child: Text(s.disconnect),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
