import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import '../account/account_repository.dart';
import '../account/account_screen.dart';
import '../account/account_scope.dart';
import '../core/providers.dart';
import '../core/strings.dart';
import '../ui/common.dart';
import 'host_repository.dart';

class ComputersScreen extends ConsumerStatefulWidget {
  const ComputersScreen({super.key});
  @override
  ConsumerState<ComputersScreen> createState() => _ComputersScreenState();
}

class _ComputersScreenState extends ConsumerState<ComputersScreen> {
  int? _accountGeneration;
  String? _accountId;
  Future<List<AccountDevice>>? _devices;
  Future<void> _connect(
    String address, {
    String? name,
    AccountIdentity? identity,
  }) async {
    if (!mounted || identity != null && !identity.valid) return;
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
    final connectionGeneration = repository.generation;
    await work;
    if (mounted &&
        repository.generation == connectionGeneration &&
        repository.access?.approved == true) {
      context.go('/sessions');
    }
  }

  Future<void> _add() async {
    final value = await inputDialog(context, context.strings('addComputer'), [
      InputField(
        'address',
        context.strings('address'),
        required: true,
        maxLength: 500,
      ),
    ]);
    if (value != null && mounted) await _connect(value['address']!);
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
    final identity = AccountIdentity(account), hostGeneration = host.generation;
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
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 120),
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  s('computers'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 28,
                    fontWeight: FontWeight.w600,
                    letterSpacing: -.7,
                  ),
                ),
              ),
              LiquidGlassButtonGroup(
                actions: [
                  LiquidGlassAction(
                    id: 'computers-scan',
                    label: s('scan'),
                    sfSymbol: 'qrcode.viewfinder',
                    onPressed: host.busy
                        ? null
                        : () async {
                            final value = await Navigator.push<String>(
                              context,
                              MaterialPageRoute(
                                builder: (_) => const ScannerScreen(),
                              ),
                            );
                            if (value != null && mounted) await _connect(value);
                          },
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
          if (host.current != null)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const Icon(Icons.computer_outlined, size: 22),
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
                    const SizedBox(height: 16),
                    SelectableText(
                      host.access?.pending?.verification ?? '',
                      style: Theme.of(context).textTheme.headlineMedium,
                    ),
                    TextButton.icon(
                      onPressed: () => perform(context, host.refresh),
                      icon: const Icon(Icons.refresh),
                      label: Text(s('refresh')),
                    ),
                    TextButton(
                      onPressed: () => perform(context, host.cancelPairing),
                      child: Text(s('cancel')),
                    ),
                  ] else if (host.access != null)
                    _PairForm(
                      key: ValueKey(hostGeneration),
                      onPair: (code, name) async {
                        if (host.generation != hostGeneration) return;
                        await perform(context, () => host.pair(code, name));
                        if (context.mounted &&
                            host.generation == hostGeneration &&
                            host.access?.approved == true) {
                          context.go('/sessions');
                        }
                      },
                      busy: host.busy,
                    ),
                  const SizedBox(height: 8),
                  Wrap(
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
                ],
              ),
            ),
          const SizedBox(height: 24),
          if (account.profile == null)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.account_circle_outlined),
              title: Text(s('login')),
              subtitle: Text(s('loginHint')),
              trailing: const Icon(Icons.chevron_right, size: 18),
              onTap: () => context.go('/account'),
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
                              : 'offline')} · ${displayTime(device.lastSeenAt)}',
                        ),
                        onTap: device.connectionUri == null || host.busy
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
          if (host.saved.isNotEmpty) ...[
            const SizedBox(height: 20),
            Text(
              s('paired'),
              style: Theme.of(context).textTheme.labelLarge?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 8),
            for (final saved in host.saved)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.computer_outlined),
                title: Text(saved.name),
                subtitle: Text(saved.address),
                trailing: const Icon(Icons.chevron_right),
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
      _name = TextEditingController(text: 'AgentKib Mobile');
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
        controller: _name,
        decoration: InputDecoration(labelText: context.strings('deviceName')),
        maxLength: 80,
      ),
      TextField(
        controller: _code,
        decoration: InputDecoration(labelText: context.strings('pairCode')),
        keyboardType: TextInputType.number,
        inputFormatters: [
          FilteringTextInputFormatter.digitsOnly,
          LengthLimitingTextInputFormatter(8),
        ],
        autofillHints: const [AutofillHints.oneTimeCode],
      ),
      const SizedBox(height: 16),
      LiquidGlassButton(
        prominent: true,
        loading: widget.busy,
        sfSymbol: 'link',
        icon: Icons.link,
        onPressed: widget.busy
            ? null
            : () async {
                if (_code.text.length != 8 || _name.text.trim().isEmpty) return;
                await widget.onPair(_code.text, _name.text.trim());
                if (mounted) _code.clear();
              },
        label: context.strings('pair'),
      ),
    ],
  );
}

class ScannerScreen extends StatefulWidget {
  const ScannerScreen({super.key});
  @override
  State<ScannerScreen> createState() => _ScannerScreenState();
}

class _ScannerScreenState extends State<ScannerScreen> {
  bool _returned = false;
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(context.strings('scan'))),
    body: MobileScanner(
      onDetect: (capture) {
        if (_returned) return;
        for (final barcode in capture.barcodes) {
          final value = barcode.rawValue;
          if (value == null) continue;
          try {
            HostRepository.connection(value);
          } catch (_) {
            continue;
          }
          _returned = true;
          Navigator.pop(context, value);
          break;
        }
      },
    ),
  );
}
