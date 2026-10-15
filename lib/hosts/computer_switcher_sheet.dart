import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';

import '../account/account_repository.dart';
import '../core/strings.dart';
import '../ui/app_theme.dart';
import '../ui/common.dart';
import '../ui/computer_switcher.dart';
import '../ui/group.dart';
import '../ui/sheets.dart';
import '../ui/status_tag.dart';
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
ComputerConnection computerConnection(HostRepository host) {
  if (host.busy) return ComputerConnection.connecting;
  final access = host.access;
  if (access?.approved == true) return ComputerConnection.online;
  if (access != null && access.status != 'ended') {
    return ComputerConnection.pairing;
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
        name: current?.name ?? context.strings('noComputer'),
        connection: current == null
            ? ComputerConnection.offline
            : computerConnection(host),
        onPressed: host.busy
            ? null
            : () async {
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
  title: context.strings('switchComputer'),
  builder: (_) => _SwitcherSheet(host: host, account: account),
);

class _SwitcherSheet extends StatefulWidget {
  const _SwitcherSheet({required this.host, required this.account});
  final HostRepository host;
  final AccountRepository account;

  @override
  State<_SwitcherSheet> createState() => _SwitcherSheetState();
}

class _SwitcherSheetState extends State<_SwitcherSheet> {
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
      title: s('switchComputer'),
      actions: [
        LiquidGlassAction(
          id: 'switcher-address',
          label: s('enterAddress'),
          onPressed: () => choose(const EnterComputerAddress()),
        ),
        LiquidGlassAction(
          id: 'switcher-scan',
          label: s('scanConnect'),
          icon: Icons.qr_code_scanner,
          sfSymbol: 'qrcode.viewfinder',
          onPressed: () => choose(const ScanComputer()),
        ),
      ],
      children: [
        Text(
          s('switchComputerHint'),
          style: AppText.rowSubtitle.copyWith(color: colors.textSecondary),
        ),
        const SizedBox(height: 16),
        FutureBuilder<List<AccountDevice>>(
          future: _devices,
          builder: (context, snapshot) {
            final known = {current?.address, ...others.map((v) => v.address)};
            final devices = [
              for (final device in snapshot.data ?? const <AccountDevice>[])
                if (!known.contains(device.connectionUri?.origin)) device,
            ];
            final rows = [
              if (current != null)
                _ComputerRow(
                  name: current.name,
                  tone: computerConnection(host).tone,
                  state: computerConnection(host).label(context),
                  detail: s('current'),
                  selected: true,
                ),
              for (final saved in others)
                _ComputerRow(
                  name: saved.name,
                  tone: StatusTone.neutral,
                  state: s('paired'),
                  detail: saved.address,
                  onTap: () =>
                      choose(ConnectComputer(saved.address, name: saved.name)),
                ),
              for (final device in devices)
                _ComputerRow(
                  name: device.id,
                  tone: device.revoked
                      ? StatusTone.neutral
                      : device.online
                      ? StatusTone.completed
                      : StatusTone.neutral,
                  state: s(
                    device.revoked
                        ? 'revoked'
                        : device.online
                        ? 'online'
                        : 'offline',
                  ),
                  detail: displayTime(context, device.lastSeenAt),
                  hint: device.revoked
                      ? s('revokedComputerHint')
                      : device.online
                      ? null
                      : s('offlineComputerHint'),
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
                  AppGroup(separatorIndent: 14 + 40 + 12, children: rows),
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
                      s('pairedQuota')
                          .replaceAll('{n}', '${profile.deviceCount}')
                          .replaceAll('{m}', '${profile.deviceLimit}'),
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

class _ComputerRow extends StatelessWidget {
  const _ComputerRow({
    required this.name,
    required this.tone,
    required this.state,
    this.detail,
    this.hint,
    this.selected = false,
    this.onTap,
  });
  final String name, state;
  final StatusTone tone;
  final String? detail, hint;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final row = ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 56),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Row(
          children: [
            SizedBox.square(
              dimension: 40,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: colors.surface2,
                  borderRadius: BorderRadius.circular(AppRadius.sm),
                ),
                child: Icon(
                  Icons.laptop_mac_outlined,
                  size: AppIconSize.small,
                  color: colors.textPrimary,
                ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppText.rowTitle.copyWith(
                      color: onTap == null && !selected
                          ? colors.textSecondary
                          : colors.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Row(
                    children: [
                      StatusMark(tone),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          detail == null ? state : '$state · $detail',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppText.rowSubtitle.copyWith(
                            color: colors.textSecondary,
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (hint != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Text(
                        hint!,
                        style: AppText.meta.copyWith(
                          color: colors.textTertiary,
                        ),
                      ),
                    ),
                ],
              ),
            ),
            if (selected)
              Icon(
                Icons.check,
                size: AppIconSize.small,
                color: colors.textPrimary,
              ),
          ],
        ),
      ),
    );
    return MergeSemantics(
      child: Semantics(
        selected: selected,
        button: onTap != null,
        child: onTap == null ? row : InkWell(onTap: onTap, child: row),
      ),
    );
  }
}
