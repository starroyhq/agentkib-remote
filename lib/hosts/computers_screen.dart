import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import '../account/account_repository.dart';
import '../account/account_screen.dart';
import '../account/account_scope.dart';
import '../account/auth_screen.dart';
import '../core/providers.dart';
import '../core/strings.dart';
import '../ui/chrome.dart';
import '../ui/common.dart';
import '../ui/sheets.dart';
import '../ui/tokens.dart';
import 'host_repository.dart';
import 'connection_flow.dart';
import 'onboarding_strings.dart';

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
    if (account.profile != null) setState(() => _devices = account.devices());
    if (ref.read(hostProvider).client != null) {
      await perform(context, ref.read(hostProvider).refresh);
    }
  }

  @override
  Widget build(BuildContext context) {
    final host = ref.watch(hostProvider),
        account = ref.watch(accountProvider),
        s = context.strings;
    final o = OnboardingStrings.of(context);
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
        title: s('computers'),
        actions: [
          LiquidGlassAction(
            id: 'computers-scan',
            label: s('scan'),
            sfSymbol: 'qrcode.viewfinder',
            onPressed: host.busy ? null : connectByScan,
            icon: Icons.qr_code_scanner,
          ),
          LiquidGlassAction(
            id: 'computers-connect',
            onPressed: host.busy ? null : connectByAddress,
            icon: Icons.add,
            sfSymbol: 'plus',
            label: s('addComputer'),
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
                      o('start'),
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                    const SizedBox(height: 12),
                    Text(o('prepare')),
                    const SizedBox(height: 16),
                    if (account.profile == null)
                      ListTile(
                        key: const ValueKey('onboarding-login'),
                        contentPadding: EdgeInsets.zero,
                        leading: const Icon(Icons.account_circle_outlined),
                        title: Text(o('findComputers')),
                        trailing: const Icon(
                          Icons.chevron_right,
                          size: AppIconSize.small,
                        ),
                        onTap: () => openAccountAuthentication(context),
                      ),
                    ListTile(
                      key: const ValueKey('onboarding-scan'),
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(Icons.qr_code_scanner),
                      title: Text(s('scan')),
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
                      title: Text(o('manual')),
                      trailing: const Icon(
                        Icons.chevron_right,
                        size: AppIconSize.small,
                      ),
                      onTap: host.busy ? null : connectByAddress,
                    ),
                    Text(
                      o('independent'),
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
                title: Text(s('login')),
                subtitle: Text(s('loginHint')),
                trailing: const Icon(
                  Icons.chevron_right,
                  size: AppIconSize.small,
                ),
                onTap: () => openAccountAuthentication(context),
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
                        '${s('computers')} · ${account.profile?.deviceCount ?? 0}/${account.profile?.deviceLimit ?? 0}',
                        style: Theme.of(context).textTheme.labelLarge?.copyWith(
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 8),
                      if (snapshot.data!.isEmpty) ...[
                        Text(
                          o('noAccountDevices'),
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                        const SizedBox(height: 8),
                        Text(o('linkComputer')),
                        TextButton.icon(
                          onPressed: _refresh,
                          icon: const Icon(Icons.refresh),
                          label: Text(s('refresh')),
                        ),
                      ],
                      for (final device in snapshot.data!)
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
                            device.id,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(
                            '${s(device.revoked
                                ? 'revoked'
                                : device.online
                                ? 'online'
                                : 'offline')} · ${displayTime(context, device.lastSeenAt)}${device.revoked
                                ? '\n${o('revokedHint')}'
                                : !device.online
                                ? '\n${o('offlineHint')}'
                                : ''}',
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
                              : IconButton(
                                  tooltip: s('revoke'),
                                  icon: const Icon(Icons.link_off),
                                  onPressed: account.busy || account.uncertain
                                      ? null
                                      : () async {
                                          if (!await confirmAction(
                                                context,
                                                s('revoke'),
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
                                              host.current?.address ==
                                                  device
                                                      .connectionUri
                                                      ?.origin) {
                                            host.disconnect();
                                          }
                                          if (mounted && identity.valid) {
                                            await _refresh();
                                          }
                                        },
                                ),
                        ),
                    ],
                  );
                },
              ),
            if (others.isNotEmpty) ...[
              const SizedBox(height: 20),
              Text(
                s('paired'),
                style: Theme.of(context).textTheme.labelLarge?.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 8),
              for (final saved in others)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.computer_outlined),
                  title: Text(saved.name),
                  subtitle: Text(saved.address),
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

bool _validAddress(String value) {
  if (value.trim().isEmpty || value.length > 500) return false;
  try {
    HostRepository.connection(value);
    return true;
  } catch (_) {
    return false;
  }
}

/// Asks for a computer address typed by hand. Returns the trimmed address.
Future<String?> showAddressSheet(BuildContext context) => showAppSheet<String>(
  context,
  title: OnboardingStrings.of(context)('manual'),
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

  @override
  Widget build(BuildContext context) {
    final o = OnboardingStrings.of(context), s = context.strings;
    final valid = _validAddress(address.text);
    return AppSheetPage(
      title: o('manual'),
      actions: [
        LiquidGlassAction(
          id: 'computer-address-cancel',
          label: s('cancel'),
          onPressed: () => Navigator.pop(context),
        ),
        LiquidGlassAction(
          id: 'computer-address-submit',
          label: s('continue'),
          onPressed: valid
              ? () => Navigator.pop(context, address.text.trim())
              : null,
        ),
      ],
      children: [
        Text(o('addressHint')),
        const SizedBox(height: 16),
        TextField(
          key: const ValueKey('computer-address'),
          controller: address,
          autofocus: true,
          keyboardType: TextInputType.url,
          autocorrect: false,
          enableSuggestions: false,
          maxLength: 500,
          onChanged: (_) => setState(() {}),
          onSubmitted: (_) {
            if (valid) Navigator.pop(context, address.text.trim());
          },
          decoration: InputDecoration(
            labelText: s('address'),
            errorText: address.text.isNotEmpty && !valid
                ? o('invalidAddress')
                : null,
            errorMaxLines: 4,
          ),
        ),
      ],
    );
  }
}

class ScannerScreen extends StatefulWidget {
  const ScannerScreen({super.key});
  @override
  State<ScannerScreen> createState() => _ScannerScreenState();
}

class _ScannerScreenState extends State<ScannerScreen> {
  bool _returned = false;
  bool _invalidQr = false;
  bool _enteringAddress = false;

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
  Widget build(BuildContext context) => Scaffold(
    resizeToAvoidBottomInset: false,
    appBar: appNavigationBar(context, title: context.strings('scan')),
    body: Column(
      children: [
        Expanded(
          child: MobileScanner(
            errorBuilder: (context, _) => SingleChildScrollView(
              child: EmptyState(
                icon: Icons.no_photography_outlined,
                message: OnboardingStrings.of(context)('cameraUnavailable'),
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
        ),
        SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  OnboardingStrings.of(context)(
                    _invalidQr ? 'invalidQr' : 'scanHint',
                  ),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 12),
                TextButton.icon(
                  key: const ValueKey('scanner-manual'),
                  onPressed: _enteringAddress ? null : _manual,
                  icon: const Icon(Icons.link),
                  label: Text(OnboardingStrings.of(context)('manual')),
                ),
              ],
            ),
          ),
        ),
      ],
    ),
  );
}
