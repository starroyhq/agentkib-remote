import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../account/account_scope.dart';
import '../core/providers.dart';
import '../core/strings.dart';
import '../ui/chrome.dart';
import '../ui/common.dart';
import 'computer_switcher_sheet.dart';
import 'computers_screen.dart';
import 'host_repository.dart';
import 'onboarding_strings.dart';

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
  void navigateWhenApproved(HostRepository host) {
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
      cancelConnectionFlow();
      context.go('/inbox');
    });
  }

  Future<void> connectTo(
    String address, {
    String? name,
    AccountIdentity? identity,
  }) async {
    if (!mounted || identity != null && !identity.valid) return;
    cancelConnectionFlow();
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
    if (mounted) navigateWhenApproved(repository);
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

  /// The connected computer: its name and address, then pairing, waiting for
  /// approval, or the way into its conversations, with disconnect and ending
  /// this device's access.
  Widget currentComputerSection(HostRepository host) {
    final s = context.strings, o = OnboardingStrings.of(context);
    final hostGeneration = host.generation;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.computer_outlined, size: 20),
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
                            cancelConnectionFlow();
                            perform(context, host.cancelPairing);
                          },
                    child: Text(s('cancel')),
                  ),
                ],
              ),
            ),
          ] else if (host.access != null)
            PairForm(
              key: ValueKey(hostGeneration),
              onPair: (code, name) async {
                if (host.generation != hostGeneration) return;
                _startNavigation(host);
                await perform(context, () => host.pair(code, name));
                if (mounted) navigateWhenApproved(host);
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
                      cancelConnectionFlow();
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
                          mounted &&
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
    );
  }
}

/// The pairing code and this device's name, for a computer that awaits a
/// pairing request.
class PairForm extends StatefulWidget {
  const PairForm({super.key, required this.onPair, required this.busy});
  final Future<void> Function(String, String) onPair;
  final bool busy;
  @override
  State<PairForm> createState() => _PairFormState();
}

class _PairFormState extends State<PairForm> {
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
