import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import '../account/computer_names.dart';
import '../account/account_repository.dart';
import '../account/account_screen.dart';
import '../account/account_scope.dart';
import '../account/account_strings.dart';
import '../account/auth_screen.dart';
import '../core/providers.dart';
import '../core/strings.dart';
import '../ui/app_theme.dart';
import '../ui/chrome.dart';
import '../ui/common.dart';
import '../ui/page_refresh.dart';
import '../ui/computer_row.dart';
import '../ui/form_fields.dart';
import '../ui/group.dart';
import '../ui/settings_row.dart';
import '../ui/sheets.dart';
import '../ui/tokens.dart';
import 'host_repository.dart';
import 'connection_flow.dart';

class ComputersScreen extends ConsumerStatefulWidget {
  const ComputersScreen({super.key});

  /// Where the page lives: pushed from Account, above the tabs.
  static const path = '/account/computers';

  @override
  ConsumerState<ComputersScreen> createState() => _ComputersScreenState();
}

class _ComputersScreenState extends ConsumerState<ComputersScreen>
    with WidgetsBindingObserver, ComputerConnectionFlow<ComputersScreen> {
  int? _accountGeneration;
  String? _accountId;
  Future<List<AccountDevice>>? _devices;

  @override
  String get flowPath => ComputersScreen.path;

  Future<void> _refresh() async {
    final account = ref.read(accountProvider);
    final devices = account.profile == null ? null : account.devices();
    if (devices != null) {
      setState(() {
        _devices = devices;
      });
    }
    final host = ref.read(hostProvider);
    await Future.wait<void>([
      if (devices != null) devices.then<void>((_) {}, onError: (Object _) {}),
      if (host.client != null)
        perform(context, host.refresh, errorMessage: (_) => null),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final host = ref.watch(hostProvider),
        account = ref.watch(accountProvider),
        colors = AppColors.of(context),
        s = context.strings;
    final o = context.strings;
    navigateWhenApproved(host);
    final identity = AccountIdentity(account);
    // The connected computer has its own card above; list only the others.
    final others = host.saved
        .where((saved) => saved.address != host.current?.address)
        .toList();
    if (_accountGeneration != account.identityGeneration ||
        _accountId != account.profile?.id) {
      _accountGeneration = account.identityGeneration;
      _accountId = account.profile?.id;
      _devices = account.profile == null ? null : account.devices();
    }
    return Scaffold(
      appBar: appNavigationBar(
        context,
        title: s.computers,
        actions: [
          LiquidGlassAction(
            id: 'computers-scan',
            label: s.scan,
            sfSymbol: 'qrcode.viewfinder',
            onPressed: host.busy ? null : connectByScan,
            icon: Icons.qr_code_scanner,
          ),
          LiquidGlassAction(
            id: 'computers-connect',
            onPressed: host.busy ? null : connectByAddress,
            icon: Icons.add,
            sfSymbol: 'plus',
            label: s.addComputer,
          ),
        ],
      ),
      body: FutureBuilder<List<AccountDevice>>(
        key: ValueKey(_accountGeneration),
        future: identity.valid ? _devices : null,
        builder: (context, snapshot) => PageRefresh(
          onRefresh: _refresh,
          initialLoading:
              host.current == null &&
              host.saved.isEmpty &&
              !account.hasDeviceDirectory &&
              (host.busy ||
                  host.restoringSelection ||
                  snapshot.connectionState == ConnectionState.waiting),
          loadingPadding: const EdgeInsets.symmetric(vertical: 12),
          builder: (context, loading) => ListView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.fromLTRB(
              AppSpace.gutter,
              8,
              AppSpace.gutter,
              40,
            ),
            children: [
              loading,
              if (host.error != null)
                ErrorNotice(
                  host.error!,
                  retry: () => perform(context, host.refresh),
                ),
              if (host.current == null && host.saved.isEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: AppGroup(
                    header: o.onboardingStart,
                    separatorIndent: SettingsRow.textInset,
                    children: [
                      if (account.profile == null)
                        SettingsRow(
                          key: const ValueKey('onboarding-login'),
                          icon: Icons.account_circle_outlined,
                          label: o.findComputers,
                          onTap: () async {
                            if (await openAccountAuthentication(context) &&
                                mounted) {
                              await connectByScan();
                            }
                          },
                        ),
                      SettingsRow(
                        key: const ValueKey('onboarding-scan'),
                        icon: Icons.qr_code_scanner,
                        label: s.scan,
                        onTap: host.busy ? null : connectByScan,
                      ),
                      SettingsRow(
                        key: const ValueKey('onboarding-manual'),
                        icon: Icons.link,
                        label: o.manual,
                        onTap: host.busy ? null : connectByAddress,
                      ),
                    ],
                  ),
                ),
              if (host.current != null) currentComputerSection(host),
              if (account.profile == null &&
                  (host.current != null || host.saved.isNotEmpty)) ...[
                const SizedBox(height: AppSpace.section),
                AppGroup(
                  children: [
                    SettingsRow(
                      icon: Icons.account_circle_outlined,
                      label: s.login,
                      onTap: () async {
                        if (await openAccountAuthentication(context) &&
                            mounted) {
                          await connectByScan();
                        }
                      },
                    ),
                  ],
                ),
              ],
              if (_devices != null && identity.valid) ...[
                const SizedBox(height: AppSpace.section),
                Builder(
                  builder: (context) {
                    if (snapshot.hasError) {
                      return ErrorNotice(snapshot.error!, retry: _refresh);
                    }
                    if (!account.hasDeviceDirectory && !snapshot.hasData) {
                      return const SizedBox.shrink();
                    }
                    final items = account.hasDeviceDirectory
                        ? account.cachedDevices
                        : snapshot.data!;
                    final header =
                        '${s.computers} · ${account.profile?.deviceCount ?? 0}';
                    if (items.isEmpty) {
                      return AppGroup(
                        header: header,
                        children: [
                          Padding(
                            padding: const EdgeInsets.all(14),
                            child: Text(
                              o.noAccountDevices,
                              style: AppText.rowSubtitle.copyWith(
                                color: colors.textSecondary,
                              ),
                            ),
                          ),
                        ],
                      );
                    }
                    return AppGroup(
                      header: header,
                      separatorIndent: ComputerRow.textInset,
                      children: [
                        for (final device in items)
                          ComputerRow(
                            name: s.accountDeviceName(device),
                            icon: device.revoked
                                ? Icons.desktop_access_disabled_outlined
                                : Icons.laptop_mac_outlined,
                            tone: !device.revoked && device.online
                                ? StatusTone.completed
                                : StatusTone.neutral,
                            state: device.revoked
                                ? s.revoked
                                : device.online
                                ? s.online
                                : s.offline,
                            detail: displayTime(context, device.lastSeenAt),
                            onTap:
                                device.revoked ||
                                    device.connectionUri == null ||
                                    host.busy
                                ? null
                                : () => connectTo(
                                    device.connectionUri.toString(),
                                    identity: identity,
                                  ),
                            trailing: device.revoked
                                ? null
                                : Builder(
                                    builder: (anchor) => IconButton(
                                      key: ValueKey(
                                        'computer-menu-${device.id}',
                                      ),
                                      tooltip: s.moreOptions,
                                      icon: Icon(
                                        Icons.more_horiz,
                                        size: AppIconSize.small,
                                        color: colors.textSecondary,
                                      ),
                                      onPressed:
                                          account.busy || account.uncertain
                                          ? null
                                          : () async {
                                              final choice =
                                                  await showLiquidGlassMenu<
                                                    String
                                                  >(
                                                    context: context,
                                                    anchorContext: anchor,
                                                    semanticLabel: s
                                                        .accountDeviceName(
                                                          device,
                                                        ),
                                                    fitContent: true,
                                                    items: [
                                                      if (device.renamable)
                                                        LiquidGlassMenuItem(
                                                          value:
                                                              'computer-rename-${device.id}',
                                                          label: s.rename,
                                                          icon: Icons
                                                              .edit_outlined,
                                                          sfSymbol: 'pencil',
                                                        ),
                                                      LiquidGlassMenuItem(
                                                        value:
                                                            'computer-revoke-${device.id}',
                                                        label: s.revoke,
                                                        icon: Icons.link_off,
                                                        sfSymbol:
                                                            'minus.circle',
                                                        destructive: true,
                                                      ),
                                                    ],
                                                  );
                                              if (!context.mounted ||
                                                  !identity.valid ||
                                                  choice == null) {
                                                return;
                                              }
                                              if (choice ==
                                                  'computer-rename-${device.id}') {
                                                if (await renameAccountDevice(
                                                      context,
                                                      account,
                                                      device,
                                                      identity: identity,
                                                    ) &&
                                                    mounted &&
                                                    identity.valid) {
                                                  await _refresh();
                                                }
                                                return;
                                              }
                                              if (!await confirmAction(
                                                    context,
                                                    s.revoke,
                                                    s.revokeComputerConfirm(
                                                      s.accountDeviceName(
                                                        device,
                                                      ),
                                                    ),
                                                    destructive: true,
                                                    confirmLabel: s.revoke,
                                                  ) ||
                                                  !context.mounted ||
                                                  !identity.valid) {
                                                return;
                                              }
                                              if (!await verifyAccount(
                                                    context,
                                                    account,
                                                    identity: identity,
                                                  ) ||
                                                  !context.mounted ||
                                                  !identity.valid) {
                                                return;
                                              }
                                              final result = await perform(
                                                context,
                                                () => account.mutate(
                                                  '/v1/account/devices/${Uri.encodeComponent(device.id)}',
                                                  {},
                                                  'DELETE',
                                                ),
                                              );
                                              if (result != null &&
                                                  identity.valid &&
                                                  device.connectionUri !=
                                                      null) {
                                                await host
                                                    .clearComputerSnapshot(
                                                      device
                                                          .connectionUri!
                                                          .origin,
                                                    );
                                              }
                                              if (mounted && identity.valid) {
                                                await _refresh();
                                              }
                                            },
                                    ),
                                  ),
                          ),
                      ],
                    );
                  },
                ),
              ],
              if (others.isNotEmpty) ...[
                const SizedBox(height: AppSpace.section),
                AppGroup(
                  header: s.paired,
                  separatorIndent: ComputerRow.textInset,
                  children: [
                    for (final saved in others)
                      ComputerRow(
                        name: context.computerName(saved),
                        tone: StatusTone.neutral,
                        state: saved.authorized ? s.paired : s.notPaired,
                        trailing: Icon(
                          Icons.chevron_right,
                          size: AppIconSize.small,
                          color: colors.textTertiary,
                        ),
                        onTap: host.busy
                            ? null
                            : () => connectTo(saved.address, name: saved.name),
                      ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// The computer [value] names, or null when it is not a valid address.
HostConnection? _addressConnection(String value) {
  if (value.trim().isEmpty || value.length > 500) return null;
  try {
    return HostRepository.connection(value);
  } catch (_) {
    return null;
  }
}

/// Asks for a computer address typed by hand. Returns the trimmed address.
Future<String?> showAddressSheet(BuildContext context) => showAppSheet<String>(
  context,
  title: context.strings.enterAddress,
  builder: (_) => const _AddressSheet(),
);

class _AddressSheet extends StatefulWidget {
  const _AddressSheet();
  @override
  State<_AddressSheet> createState() => _AddressSheetState();
}

class _AddressSheetState extends State<_AddressSheet> {
  final address = TextEditingController();
  @override
  void dispose() {
    address.dispose();
    super.dispose();
  }

  void _submit() {
    final value = address.text;
    if (_addressConnection(value) != null) {
      Navigator.pop(context, value.trim());
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = context.strings, colors = AppColors.of(context);
    final connection = _addressConnection(address.text);
    final error = address.text.isNotEmpty && connection == null
        ? s.invalidAddress
        : null;
    return AppSheetPage(
      actions: [
        LiquidGlassAction(
          id: 'computer-address-cancel',
          label: s.cancel,
          onPressed: () => Navigator.pop(context),
        ),
        LiquidGlassAction(
          id: 'computer-address-submit',
          label: s.continueAction,
          onPressed: connection == null ? null : _submit,
        ),
      ],
      children: [
        AppSheetHeader(icon: Icons.link, title: s.enterAddress),
        const SizedBox(height: 20),
        AppTextField(
          controller: address,
          fieldKey: const ValueKey('computer-address'),
          label: s.address,
          // The error says what a valid address looks like, so it replaces
          // the explanation.
          helper: error == null ? s.addressHint : null,
          errorText: error,
          mono: true,
          autofocus: true,
          keyboardType: TextInputType.url,
          textInputAction: TextInputAction.go,
          maxLength: 500,
          onChanged: (_) => setState(() {}),
          onSubmitted: (_) => _submit(),
        ),
        // Plain HTTP on the local network is allowed but unencrypted.
        if (connection?.isLan == true)
          Container(
            key: const ValueKey('computer-address-lan'),
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: colors.surface,
              borderRadius: BorderRadius.circular(AppRadius.md),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ExcludeSemantics(
                  child: Icon(
                    Icons.lock_open,
                    color: colors.waiting.main,
                    size: AppIconSize.small,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    s.lanWarning,
                    style: AppText.rowSubtitle.copyWith(
                      color: colors.textSecondary,
                    ),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

/// Scans a computer's QR code with the camera full screen: a frame to aim
/// at, what to scan, and at the bottom the flashlight and typing the address
/// instead. Returns the scanned or typed address.
class ScannerScreen extends StatefulWidget {
  const ScannerScreen({super.key});
  @override
  State<ScannerScreen> createState() => _ScannerScreenState();
}

class _ScannerScreenState extends State<ScannerScreen> {
  final _camera = MobileScannerController();
  bool _returned = false;
  bool _invalidQr = false;
  bool _enteringAddress = false;

  @override
  void dispose() {
    _camera.dispose();
    super.dispose();
  }

  Future<void> _manual() async {
    setState(() => _enteringAddress = true);
    final address = await showAddressSheet(context);
    if (!mounted) return;
    setState(() => _enteringAddress = false);
    if (address != null && !_returned) {
      _returned = true;
      Navigator.pop(context, address);
    }
  }

  @override
  Widget build(BuildContext context) => Theme(
    // The camera fills the page, so its controls are always the dark ones.
    data: buildAppTheme(Brightness.dark),
    child: Builder(builder: _page),
  );

  Widget _page(BuildContext context) {
    final s = context.strings;
    const light = Colors.white;
    final opaque = LiquidGlassTheme.modeOf(context) == LiquidGlassMode.opaque;
    final highContrast = MediaQuery.highContrastOf(context);
    final pixel = 1 / MediaQuery.devicePixelRatioOf(context);
    return Scaffold(
      backgroundColor: Colors.black,
      resizeToAvoidBottomInset: false,
      body: Stack(
        fit: StackFit.expand,
        children: [
          MobileScanner(
            controller: _camera,
            errorBuilder: (context, _) => EmptyState(
              key: const ValueKey('scanner-camera-unavailable'),
              icon: Icons.no_photography_outlined,
              title: s.cameraUnavailableTitle,
              message: s.cameraUnavailableHint,
              action: LiquidGlassButton(
                key: const ValueKey('scanner-enter-address'),
                id: 'scanner-enter-address',
                icon: Icons.keyboard_outlined,
                sfSymbol: 'keyboard',
                label: s.enterAddress,
                onPressed: _enteringAddress ? null : _manual,
              ),
            ),
            onDetect: (capture) {
              if (_returned || _enteringAddress) return;
              for (final barcode in capture.barcodes) {
                final value = barcode.rawValue;
                if (value == null) continue;
                try {
                  HostRepository.connection(value);
                } catch (_) {
                  if (!_invalidQr) setState(() => _invalidQr = true);
                  continue;
                }
                _returned = true;
                Navigator.pop(context, value);
                break;
              }
            },
          ),
          // Without a camera the message takes the frame's place.
          ValueListenableBuilder<MobileScannerState>(
            valueListenable: _camera,
            builder: (context, state, _) => state.error != null
                ? const SizedBox.shrink()
                : LayoutBuilder(
                    builder: (context, constraints) {
                      final side = (constraints.biggest.shortestSide * .66)
                          .clamp(160.0, 320.0);
                      return IgnorePointer(
                        child: Align(
                          alignment: const Alignment(0, -.2),
                          child: SizedBox.square(
                            dimension: side,
                            child: const CustomPaint(
                              painter: _ScanFrame(light),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
          ),
          SafeArea(
            child: Column(
              children: [
                Align(
                  alignment: AlignmentDirectional.topStart,
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: LiquidGlassButton.icon(
                      id: 'scanner-close',
                      icon: Icons.close,
                      sfSymbol: 'xmark',
                      semanticLabel: MaterialLocalizations.of(
                        context,
                      ).closeButtonLabel,
                      onPressed: () => Navigator.maybePop(context),
                    ),
                  ),
                ),
                // Without a camera the empty state says what to do instead.
                Expanded(
                  child: ValueListenableBuilder<MobileScannerState>(
                    valueListenable: _camera,
                    builder: (context, state, _) => state.error != null
                        ? const SizedBox.shrink()
                        : Column(
                            children: [
                              const Spacer(flex: 5),
                              Container(
                                key: const ValueKey('scanner-hint-capsule'),
                                margin: const EdgeInsets.symmetric(
                                  horizontal: 24,
                                ),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 16,
                                  vertical: 12,
                                ),
                                decoration: BoxDecoration(
                                  color: opaque
                                      ? Colors.black
                                      : Colors.black.withValues(alpha: .68),
                                  borderRadius: BorderRadius.circular(
                                    AppRadius.lg,
                                  ),
                                  border: highContrast
                                      ? Border.all(color: light, width: pixel)
                                      : null,
                                ),
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Text(
                                      _invalidQr ? s.invalidQr : s.scanTitle,
                                      textAlign: TextAlign.center,
                                      style: AppText.rowTitle.copyWith(
                                        fontSize: 17,
                                        color: light,
                                      ),
                                    ),
                                    const SizedBox(height: 6),
                                    Text(
                                      s.scanAuto,
                                      textAlign: TextAlign.center,
                                      style: AppText.rowSubtitle.copyWith(
                                        color: light,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              const Spacer(flex: 2),
                              Padding(
                                padding: const EdgeInsets.only(bottom: 16),
                                child: LiquidGlassButtonGroup(
                                  key: const ValueKey('scanner-actions'),
                                  actions: [
                                    if (state.torchState !=
                                        TorchState.unavailable)
                                      LiquidGlassAction(
                                        id: 'scanner-torch',
                                        label: s.flashlight,
                                        icon: state.torchState == TorchState.on
                                            ? Icons.flashlight_off_outlined
                                            : Icons.flashlight_on_outlined,
                                        sfSymbol:
                                            state.torchState == TorchState.on
                                            ? 'flashlight.on.fill'
                                            : 'flashlight.off.fill',
                                        onPressed: _camera.toggleTorch,
                                      ),
                                    LiquidGlassAction(
                                      id: 'scanner-manual',
                                      label: s.enterAddress,
                                      onPressed: _enteringAddress
                                          ? null
                                          : _manual,
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// The four corners of the scanning frame.
class _ScanFrame extends CustomPainter {
  const _ScanFrame(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 4
      ..strokeCap = StrokeCap.round;
    final arm = size.shortestSide * .18;
    const r = AppRadius.lg;
    final w = size.width, h = size.height;
    for (final (dx, dy) in [(0.0, 0.0), (w, 0.0), (0.0, h), (w, h)]) {
      final sx = dx == 0 ? 1.0 : -1.0, sy = dy == 0 ? 1.0 : -1.0;
      final path = Path()
        ..moveTo(dx, dy + sy * arm)
        ..lineTo(dx, dy + sy * r)
        ..arcToPoint(
          Offset(dx + sx * r, dy),
          radius: const Radius.circular(r),
          clockwise: sx * sy > 0,
        )
        ..lineTo(dx + sx * arm, dy);
      canvas.drawPath(path, paint);
    }
  }

  @override
  bool shouldRepaint(_ScanFrame oldDelegate) => oldDelegate.color != color;
}
