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
import '../ui/form_fields.dart';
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
    if (account.profile != null) {
      setState(() {
        _devices = account.devices();
      });
    }
    if (ref.read(hostProvider).client != null) {
      await perform(context, ref.read(hostProvider).refresh);
    }
  }

  @override
  Widget build(BuildContext context) {
    final host = ref.watch(hostProvider),
        account = ref.watch(accountProvider),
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
      body: RefreshIndicator(
        onRefresh: _refresh,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(
            AppSpace.gutter,
            8,
            AppSpace.gutter,
            40,
          ),
          children: [
            if (host.busy)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 16),
                child: LinearProgressIndicator(),
              ),
            if (host.error != null)
              ErrorNotice(
                host.error!,
                retry: () => perform(context, host.refresh),
              ),
            if (host.current == null && host.saved.isEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 28, bottom: 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      o.onboardingStart,
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                    const SizedBox(height: 16),
                    if (account.profile == null)
                      ListTile(
                        key: const ValueKey('onboarding-login'),
                        contentPadding: EdgeInsets.zero,
                        leading: const Icon(Icons.account_circle_outlined),
                        title: Text(o.findComputers),
                        trailing: const Icon(
                          Icons.chevron_right,
                          size: AppIconSize.small,
                        ),
                        onTap: () async {
                          if (await openAccountAuthentication(context) &&
                              mounted) {
                            await connectByScan();
                          }
                        },
                      ),
                    ListTile(
                      key: const ValueKey('onboarding-scan'),
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(Icons.qr_code_scanner),
                      title: Text(s.scan),
                      trailing: const Icon(
                        Icons.chevron_right,
                        size: AppIconSize.small,
                      ),
                      onTap: host.busy ? null : connectByScan,
                    ),
                    ListTile(
                      key: const ValueKey('onboarding-manual'),
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(Icons.link),
                      title: Text(o.manual),
                      trailing: const Icon(
                        Icons.chevron_right,
                        size: AppIconSize.small,
                      ),
                      onTap: host.busy ? null : connectByAddress,
                    ),
                    Text(
                      o.independent,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
            if (host.current != null) currentComputerSection(host),
            const SizedBox(height: 24),
            if (account.profile == null &&
                (host.current != null || host.saved.isNotEmpty))
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.account_circle_outlined),
                title: Text(s.login),
                subtitle: Text(s.loginHint),
                trailing: const Icon(
                  Icons.chevron_right,
                  size: AppIconSize.small,
                ),
                onTap: () async {
                  if (await openAccountAuthentication(context) && mounted) {
                    await connectByScan();
                  }
                },
              ),
            if (_devices != null && identity.valid)
              FutureBuilder<List<AccountDevice>>(
                key: ValueKey(_accountGeneration),
                future: _devices,
                builder: (context, snapshot) {
                  if (snapshot.hasError) {
                    return ErrorNotice(snapshot.error!, retry: _refresh);
                  }
                  if (snapshot.connectionState != ConnectionState.done ||
                      !snapshot.hasData) {
                    return const Center(child: CircularProgressIndicator());
                  }
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '${s.computers} · ${account.profile?.deviceCount ?? 0}',
                        style: Theme.of(context).textTheme.labelLarge?.copyWith(
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 8),
                      if (snapshot.data!.isEmpty) ...[
                        Text(
                          o.noAccountDevices,
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                        TextButton.icon(
                          onPressed: _refresh,
                          icon: const Icon(Icons.refresh),
                          label: Text(s.refresh),
                        ),
                      ],
                      for (final device
                          in account.hasDeviceDirectory
                              ? account.cachedDevices
                              : snapshot.data!)
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(
                            Icons.computer,
                            color: device.online
                                ? Theme.of(context).colorScheme.onSurface
                                : Theme.of(
                                    context,
                                  ).colorScheme.onSurfaceVariant,
                          ),
                          title: Text(
                            s.accountDeviceName(device),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(
                            '${device.revoked
                                ? s.revoked
                                : device.online
                                ? s.online
                                : s.offline} · ${displayTime(context, device.lastSeenAt)}',
                          ),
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
                              : Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    if (device.renamable)
                                      IconButton(
                                        tooltip: s.rename,
                                        icon: const Icon(Icons.edit_outlined),
                                        onPressed:
                                            account.busy || account.uncertain
                                            ? null
                                            : () async {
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
                                              },
                                      ),
                                    IconButton(
                                      tooltip: s.revoke,
                                      icon: const Icon(Icons.link_off),
                                      onPressed:
                                          account.busy || account.uncertain
                                          ? null
                                          : () async {
                                              if (!await confirmAction(
                                                    context,
                                                    s.revoke,
                                                    device.id,
                                                    destructive: true,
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
                                  ],
                                ),
                        ),
                    ],
                  );
                },
              ),
            if (others.isNotEmpty) ...[
              const SizedBox(height: 20),
              Text(
                s.paired,
                style: Theme.of(context).textTheme.labelLarge?.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 8),
              for (final saved in others)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.computer_outlined),
                  title: Text(context.computerName(saved)),
                  subtitle: Text(
                    saved.authorized
                        ? saved.address
                        : '${s.notPaired} · ${saved.address}',
                  ),
                  trailing: const Icon(
                    Icons.chevron_right,
                    size: AppIconSize.small,
                  ),
                  onTap: host.busy
                      ? null
                      : () => connectTo(saved.address, name: saved.name),
                ),
            ],
          ],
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
                      height: 1.4,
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
                              Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 24,
                                ),
                                child: Column(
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
                                        color: light.withValues(alpha: .7),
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
