import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';

import '../account/computer_names.dart';
import '../account/account_repository.dart';
import '../account/account_strings.dart';
import '../account/account_scope.dart';
import '../core/strings.dart';
import '../ui/app_theme.dart';
import '../ui/common.dart';
import '../ui/computer_row.dart';
import '../ui/computer_switcher.dart';
import '../ui/group.dart';
import '../ui/sheets.dart';
import '../ui/tokens.dart';
import 'host_repository.dart';

/// What the person chose in the computer switcher. The page that opened it
/// runs the connection, so navigation stays with that page's flow.
sealed class ComputerChoice {
  const ComputerChoice();
}

final class ConnectComputer extends ComputerChoice {
  const ConnectComputer(this.address, {this.name, this.fromAccount = false});
  final String address;
  final String? name;

  /// Chosen from the account's computers, so the account identity applies.
  final bool fromAccount;
}

final class EnterComputerAddress extends ComputerChoice {
  const EnterComputerAddress();
}

final class ScanComputer extends ComputerChoice {
  const ScanComputer();
}

/// The current computer's state as the switcher capsule reports it.
/// 在可用目录（包括电脑已批准的缓存目录）背后刷新时仍是在线。
ComputerConnection computerConnection(HostRepository host) {
  if (host.access?.status == 'ended') return ComputerConnection.revoked;
  if (host.requiresAuthorization) return ComputerConnection.pairing;
  if (host.canDisplayConnectedContent) {
    if (host.connectionIsOffline) return ComputerConnection.offline;
    if (host.showConnectionRecovery) return ComputerConnection.connecting;
    return ComputerConnection.online;
  }
  if (host.connecting) return ComputerConnection.connecting;
  if (host.catalogIsStale) return ComputerConnection.offline;
  final access = host.access;
  if (host.client != null && access?.approved == true) {
    return ComputerConnection.online;
  }
  return ComputerConnection.offline;
}

/// The capsule under a tab title for [host]'s current computer; it opens the
/// switcher. Shows nothing when no computer has been added yet.
class CurrentComputerSwitcher extends StatelessWidget {
  const CurrentComputerSwitcher({
    super.key,
    required this.host,
    required this.account,
    required this.onChoice,
  });
  final HostRepository host;
  final AccountRepository account;
  final ValueChanged<ComputerChoice> onChoice;

  @override
  Widget build(BuildContext context) {
    final current = host.current;
    if (current == null && host.saved.isEmpty) return const SizedBox.shrink();
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: ComputerSwitcher(
        key: const ValueKey('computer-switcher'),
        name: current == null
            ? context.strings.noComputer
            : context.computerName(current),
        connection: current == null
            ? ComputerConnection.offline
            : computerConnection(host),
        onPressed: () async {
          final choice = await showComputerSwitcher(
            context,
            host: host,
            account: account,
          );
          if (choice != null) onChoice(choice);
        },
      ),
    );
  }
}

Future<ComputerChoice?> showComputerSwitcher(
  BuildContext context, {
  required HostRepository host,
  required AccountRepository account,
}) => showAppSheet<ComputerChoice>(
  context,
  title: context.strings.switchComputer,
  builder: (_) => ListenableBuilder(
    listenable: Listenable.merge([account, host]),
    builder: (_, _) => _SwitcherSheet(host: host, account: account),
  ),
);

class _SwitcherSheet extends StatefulWidget {
  const _SwitcherSheet({required this.host, required this.account});
  final HostRepository host;
  final AccountRepository account;

  @override
  State<_SwitcherSheet> createState() => _SwitcherSheetState();
}

class _SwitcherSheetState extends State<_SwitcherSheet> {
  late final _identity = AccountIdentity(widget.account);
  late final Future<List<AccountDevice>>? _devices =
      widget.account.profile == null ? null : widget.account.devices();

  @override
  Widget build(BuildContext context) {
    final s = context.strings, colors = AppColors.of(context);
    final host = widget.host;
    final current = host.current;
    final others = host.saved
        .where((saved) => saved.address != current?.address)
        .toList();
    void choose(ComputerChoice choice) => Navigator.pop(context, choice);
    return AppSheetPage(
      title: s.switchComputer,
      actions: [
        LiquidGlassAction(
          id: 'switcher-address',
          label: s.enterAddress,
          onPressed: () => choose(const EnterComputerAddress()),
        ),
        LiquidGlassAction(
          id: 'switcher-scan',
          label: s.scanConnect,
          icon: Icons.qr_code_scanner,
          sfSymbol: 'qrcode.viewfinder',
          onPressed: () => choose(const ScanComputer()),
        ),
      ],
      children: [
        Text(
          s.switchComputerHint,
          style: AppText.rowSubtitle.copyWith(color: colors.textSecondary),
        ),
        const SizedBox(height: 16),
        FutureBuilder<List<AccountDevice>>(
          future: _devices,
          builder: (context, snapshot) {
            final known = {current?.address, ...others.map((v) => v.address)};
            final devices = [
              for (final device
                  in !_identity.valid
                      ? const <AccountDevice>[]
                      : widget.account.hasDeviceDirectory
                      ? widget.account.cachedDevices
                      : snapshot.data ?? const <AccountDevice>[])
                if (!known.contains(device.connectionUri?.origin)) device,
            ];
            final rows = [
              if (current != null)
                ComputerRow(
                  name: context.computerName(current),
                  tone: computerConnection(host).tone,
                  state: computerConnection(host).label(context),
                  detail: s.current,
                  selected: true,
                ),
              for (final saved in others)
                ComputerRow(
                  name: context.computerName(saved),
                  tone: StatusTone.neutral,
                  state: saved.authorized ? s.paired : s.notPaired,
                  detail: saved.address,
                  onTap: () =>
                      choose(ConnectComputer(saved.address, name: saved.name)),
                ),
              for (final device in devices)
                ComputerRow(
                  name: s.accountDeviceName(device),
                  tone: device.revoked
                      ? StatusTone.neutral
                      : device.online
                      ? StatusTone.completed
                      : StatusTone.neutral,
                  state: device.revoked
                      ? s.revoked
                      : device.online
                      ? s.online
                      : s.offline,
                  detail: displayTime(context, device.lastSeenAt),
                  hint: device.revoked
                      ? s.revokedComputerHint
                      : device.online
                      ? null
                      : s.offlineComputerHint,
                  onTap: device.revoked || device.connectionUri == null
                      ? null
                      : () => choose(
                          ConnectComputer(
                            device.connectionUri.toString(),
                            fromAccount: true,
                          ),
                        ),
                ),
            ];
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (rows.isNotEmpty)
                  AppGroup(
                    separatorIndent: ComputerRow.textInset,
                    children: rows,
                  ),
                if (snapshot.hasError)
                  ErrorNotice(snapshot.error!)
                else if (_devices != null && !snapshot.hasData)
                  const Padding(
                    padding: EdgeInsets.all(16),
                    child: Center(child: CircularProgressIndicator()),
                  ),
                if (widget.account.profile case final profile?)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(4, 12, 4, 0),
                    child: Text(
                      s.pairedQuota(profile.deviceCount, profile.deviceLimit),
                      style: AppText.meta.copyWith(color: colors.textSecondary),
                    ),
                  ),
              ],
            );
          },
        ),
      ],
    );
  }
}
