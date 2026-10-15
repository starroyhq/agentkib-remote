import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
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
import 'onboarding_strings.dart';
import 'connection_route_label.dart';

class ComputersScreen extends ConsumerStatefulWidget {
  const ComputersScreen({super.key});
  @override
  ConsumerState<ComputersScreen> createState() => _ComputersScreenState();
}

class _ComputersScreenState extends ConsumerState<ComputersScreen>
    with WidgetsBindingObserver {
  int? _accountGeneration;
  String? _accountId;
  Future<List<AccountDevice>>? _devices;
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
    if (_router?.routerDelegate.currentConfiguration.uri.path != '/computers') {
      _cancelNavigation();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) _cancelNavigation();
  }

  @override
  void dispose() {
    _cancelNavigation();
    _router?.routerDelegate.removeListener(_routeChanged);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  void _cancelNavigation() {
    ++_flowSerial;
    _flowGeneration = null;
    _flowAddress = null;
    _navigationScheduled = false;
  }

  void _startNavigation(HostRepository host, {String? address}) {
    _cancelNavigation();
    _flowGeneration = host.generation;
    _flowAddress = address ?? host.current?.address;
    _flowAccountGeneration = ref.read(accountProvider).identityGeneration;
  }

  bool _ownsFlow(HostRepository host) =>
      mounted &&
      _flowGeneration == host.generation &&
      _flowAddress == host.current?.address &&
      _flowAccountGeneration == ref.read(accountProvider).identityGeneration &&
      _router?.routerDelegate.currentConfiguration.uri.path == '/computers' &&
      ModalRoute.of(context)?.isCurrent == true &&
      (WidgetsBinding.instance.lifecycleState == null ||
          WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed);

  void _navigateWhenApproved(HostRepository host) {
    if (!_ownsFlow(host) ||
        host.busy ||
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
      if (!_ownsFlow(host) || host.busy || host.access?.approved != true) {
        return;
      }
      _cancelNavigation();
      context.go('/sessions');
    });
  }

  Future<void> _connect(
    String address, {
    String? name,
    AccountIdentity? identity,
  }) async {
    if (!mounted || identity != null && !identity.valid) return;
    _cancelNavigation();
    final repository = ref.read(hostProvider);
    final epoch = repository.generation;
    final connection = await perform(
      context,
      () async => HostRepository.connection(address),
    );
    if (connection == null || !mounted) return;
    if (!await confirmAction(
          context,
          context.strings('connect'),
          '${connection.baseUri.origin}\n\n${connection.isLan ? context.strings('lanWarning') : context.strings('pairHint')}',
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
    if (mounted) _navigateWhenApproved(repository);
  }

  Future<void> _add() async {
    _cancelNavigation();
    final value = await showAddressSheet(context);
    if (value != null && mounted) await _connect(value);
  }

  Future<void> _scan() async {
    _cancelNavigation();
    final value = await Navigator.of(
      context,
      rootNavigator: true,
    ).push<String>(MaterialPageRoute(builder: (_) => const ScannerScreen()));
    if (value != null && mounted) await _connect(value);
  }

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
    _navigateWhenApproved(host);
    final identity = AccountIdentity(account), hostGeneration = host.generation;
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
            s('computers'),
            padding: const EdgeInsets.only(top: 12, bottom: 8),
            actions: [
              LiquidGlassAction(
                id: 'computers-scan',
                label: s('scan'),
                sfSymbol: 'qrcode.viewfinder',
                onPressed: host.busy ? null : _scan,
                icon: Icons.qr_code_scanner,
              ),
              LiquidGlassAction(
                id: 'computers-connect',
                onPressed: host.busy ? null : _add,
                icon: Icons.add,
                sfSymbol: 'plus',
                label: s('addComputer'),
              ),
            ],
          ),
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
                    onTap: host.busy ? null : _scan,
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
                    onTap: host.busy ? null : _add,
                  ),
                  Text(
                    o('independent'),
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ],
              ),
            ),
          if (host.current != null)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const Icon(
                        Icons.computer_outlined,
                        size: AppIconSize.small,
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          host.current!.name,
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                      ),
                      if (host.access?.approved == true)
                        const Icon(Icons.check_circle_outline, size: 20),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    host.current!.address,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                  const SizedBox(height: 16),
                  if (host.access?.approved == true) ...[
                    LiquidGlassButton(
                      key: const ValueKey('computer-conversations'),
                      prominent: true,
                      onPressed: () => context.go('/sessions'),
                      icon: Icons.chat_bubble_outline,
                      sfSymbol: 'bubble.left.and.bubble.right',
                      label: s('sessions'),
                    ),
                    Text(
                      '${s('paired')} · ${host.access!.device?.name ?? ''}',
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                    ConnectionRouteLabel(host: host),
                  ] else if (host.access?.status == 'pending') ...[
                    Text(s('pendingPair')),
                    const SizedBox(height: 8),
                    Text(o('pendingHint')),
                    const SizedBox(height: 16),
                    SelectableText(
                      host.access?.pending?.verification ?? '',
                      style: Theme.of(context).textTheme.headlineMedium,
                    ),
                    AlignToGutter(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          TextButton.icon(
                            onPressed: () => perform(context, host.refresh),
                            icon: const Icon(Icons.refresh),
                            label: Text(s('refresh')),
                          ),
                          TextButton(
                            key: const ValueKey('pair-cancel'),
                            onPressed: host.busy
                                ? null
                                : () {
                                    _cancelNavigation();
                                    perform(context, host.cancelPairing);
                                  },
                            child: Text(s('cancel')),
                          ),
                        ],
                      ),
                    ),
                  ] else if (host.access != null)
                    _PairForm(
                      key: ValueKey(hostGeneration),
                      onPair: (code, name) async {
                        if (host.generation != hostGeneration) return;
                        _startNavigation(host);
                        await perform(context, () => host.pair(code, name));
                        if (mounted) _navigateWhenApproved(host);
                      },
                      busy: host.busy,
                    ),
                  const SizedBox(height: 8),
                  AlignToGutter(
                    child: Wrap(
                      spacing: 8,
                      children: [
                        TextButton(
                          onPressed: () async {
                            if (await confirmAction(
                                  context,
                                  s('disconnect'),
                                  s('noStopHint'),
                                ) &&
                                mounted &&
                                host.generation == hostGeneration) {
                              _cancelNavigation();
                              host.disconnect();
                            }
                          },
                          child: Text(s('disconnect')),
                        ),
                        if (host.access?.approved == true)
                          TextButton(
                            onPressed: () async {
                              if (await confirmAction(
                                    context,
                                    s('forgetPairing'),
                                    s('noStopHint'),
                                    destructive: true,
                                  ) &&
                                  context.mounted &&
                                  host.generation == hostGeneration) {
                                await perform(context, host.endAccess);
                              }
                            },
                            child: Text(s('forgetPairing')),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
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
                              : Theme.of(context).colorScheme.onSurfaceVariant,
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
                            : () => _connect(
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
                                                device.connectionUri?.origin) {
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
                    : () => _connect(saved.address, name: saved.name),
              ),
          ],
        ],
      ),
    );
  }
}

class _PairForm extends StatefulWidget {
  const _PairForm({super.key, required this.onPair, required this.busy});
  final Future<void> Function(String, String) onPair;
  final bool busy;
  @override
  State<_PairForm> createState() => _PairFormState();
}

class _PairFormState extends State<_PairForm> {
  final _code = TextEditingController(),
      _name = TextEditingController(text: 'AgentKib');
  bool get _valid =>
      RegExp(r'^\d{8}$').hasMatch(_code.text) && _name.text.trim().isNotEmpty;
  @override
  void dispose() {
    _code.clear();
    _code.dispose();
    _name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Text(context.strings('pairHint')),
      const SizedBox(height: 12),
      TextField(
        key: const ValueKey('pair-name'),
        controller: _name,
        enabled: !widget.busy,
        onChanged: (_) => setState(() {}),
        decoration: InputDecoration(
          labelText: context.strings('deviceName'),
          errorText: _name.text.trim().isEmpty
              ? OnboardingStrings.of(context)('nameRequired')
              : null,
          errorMaxLines: 3,
        ),
        maxLength: 80,
      ),
      TextField(
        key: const ValueKey('pair-code'),
        controller: _code,
        enabled: !widget.busy,
        onChanged: (_) => setState(() {}),
        decoration: InputDecoration(
          labelText: context.strings('pairCode'),
          helperText: OnboardingStrings.of(context)('codeHint'),
          helperMaxLines: 3,
        ),
        keyboardType: TextInputType.number,
        inputFormatters: [
          FilteringTextInputFormatter.digitsOnly,
          LengthLimitingTextInputFormatter(8),
        ],
        autofillHints: const [AutofillHints.oneTimeCode],
      ),
      const SizedBox(height: 16),
      LiquidGlassButton(
        key: const ValueKey('pair-submit'),
        prominent: true,
        loading: widget.busy,
        sfSymbol: 'link',
        icon: Icons.link,
        onPressed: widget.busy || !_valid
            ? null
            : () async {
                await widget.onPair(_code.text, _name.text.trim());
                if (mounted) setState(_code.clear);
              },
        label: context.strings('pair'),
      ),
    ],
  );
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
