import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../account/computer_names.dart';
import '../core/strings.dart';
import '../ui/app_theme.dart';
import '../ui/chrome.dart';
import '../ui/common.dart';
import '../ui/computer_switcher.dart';
import '../ui/group.dart';
import '../ui/settings_row.dart';
import '../ui/status_tag.dart';
import '../ui/toast.dart';
import '../ui/tokens.dart';
import 'computer_switcher_sheet.dart';
import 'host_repository.dart';

/// The current computer: its state, how this device reaches it, what it
/// allows this device to do, disconnecting, and, apart in a danger zone,
/// ending this device's access. Permissions are set on the computer and
/// only shown here.
class ComputerDetailsScreen extends ConsumerWidget {
  const ComputerDetailsScreen({super.key});

  /// Pushed from Account, above the tabs.
  static const path = '/account/computer';

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final host = ref.watch(hostProvider), s = context.strings;
    final current = host.current;
    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            AppPageHeader(
              title: s.computerDetails,
              detail: current == null ? null : context.computerName(current),
              actions: (_) => [
                if (current != null)
                  LiquidGlassAction(
                    id: 'computer-refresh',
                    label: s.refresh,
                    icon: Icons.refresh,
                    sfSymbol: 'arrow.clockwise',
                    onPressed: host.busy || host.client == null
                        ? null
                        : () => perform(context, host.refresh),
                  ),
              ],
            ),
            if (host.busy) const LinearProgressIndicator(minHeight: 2),
            Expanded(
              child: current == null
                  ? EmptyState(icon: Icons.computer, message: s.noComputer)
                  : _Details(host: host, computer: current),
            ),
          ],
        ),
      ),
    );
  }
}

class _Details extends StatelessWidget {
  const _Details({required this.host, required this.computer});
  final HostRepository host;
  final SavedHost computer;

  Future<void> _disconnect(BuildContext context) async {
    final s = context.strings, generation = host.generation;
    if (await confirmAction(context, s.disconnect, s.disconnectHint) &&
        context.mounted &&
        host.generation == generation) {
      host.disconnect();
      Navigator.maybePop(context);
    }
  }

  Future<void> _endAccess(BuildContext context) async {
    final s = context.strings, generation = host.generation;
    if (await confirmAction(
          context,
          s.forgetPairing,
          s.endAccessHint,
          destructive: true,
        ) &&
        context.mounted &&
        host.generation == generation) {
      await perform(context, host.endAccess);
      if (context.mounted && host.current == null) Navigator.maybePop(context);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = context.strings, colors = AppColors.of(context);
    final account = AccountComputerNames.of(context);
    final accountDevice = account?.computerAt(computer.address);
    final access = host.access, device = access?.device;
    final approved = access?.approved == true;
    final connection = computerConnection(host);
    final note = AppText.meta.copyWith(color: colors.textSecondary);
    Widget footnote(String text) => Padding(
      padding: const EdgeInsets.fromLTRB(14, 8, 14, 0),
      child: Text(text, style: note),
    );
    return ListView(
      padding: const EdgeInsets.fromLTRB(
        AppSpace.gutter,
        8,
        AppSpace.gutter,
        40,
      ),
      children: [
        Row(
          children: [
            Container(
              width: 64,
              height: 64,
              decoration: BoxDecoration(
                color: colors.surface,
                borderRadius: BorderRadius.circular(AppRadius.md),
              ),
              child: Icon(
                Icons.laptop_mac_outlined,
                size: 30,
                color: colors.textPrimary,
              ),
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Semantics(
                    header: true,
                    child: Text(
                      context.computerName(computer),
                      style: AppText.largeTitle.copyWith(
                        fontSize: 26,
                        color: colors.textPrimary,
                      ),
                    ),
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      StatusTag(
                        switch (connection) {
                          ComputerConnection.online => AppStatus.completed,
                          ComputerConnection.connecting => AppStatus.running,
                          ComputerConnection.pairing => AppStatus.waiting,
                          ComputerConnection.offline ||
                          ComputerConnection.revoked => AppStatus.offline,
                        },
                        label:
                            access != null &&
                                !approved &&
                                connection != ComputerConnection.revoked &&
                                access.status != 'pending' &&
                                !host.busy
                            ? s.notPaired
                            : connection.label(context),
                      ),
                      Text(
                        s.currentComputer,
                        style: AppText.rowSubtitle.copyWith(
                          color: colors.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
        if (host.error != null)
          ErrorNotice(host.error!, retry: () => perform(context, host.refresh)),
        const SizedBox(height: AppSpace.section),
        AppGroup(
          header: s.connectionInfo,
          children: [
            SettingsRow(
              icon: Icons.computer,
              label: s.computerName,
              value: context.computerName(computer),
              onTap:
                  account != null &&
                      accountDevice != null &&
                      accountDevice.renamable &&
                      !account.busy &&
                      !account.uncertain
                  ? () => renameAccountDevice(context, account, accountDevice)
                  : null,
            ),
            _InfoRow(
              label: s.address,
              value: computer.address,
              mono: true,
              trailing: IconButton(
                key: const ValueKey('computer-copy-address'),
                tooltip: s.copy,
                icon: const Icon(Icons.copy, size: AppIconSize.small),
                color: colors.textSecondary,
                onPressed: () async {
                  await Clipboard.setData(
                    ClipboardData(text: computer.address),
                  );
                  if (context.mounted) showAppToast(context, s.copied);
                },
              ),
            ),
            if (approved && host.client?.connection.isLan == false)
              _InfoRow(
                label: s.connectionRoute,
                value: switch (host.routeState) {
                  ConnectionRouteState.lan => s.routeLan,
                  ConnectionRouteState.public => s.routePublic,
                  ConnectionRouteState.recovering => s.routeRecovering,
                },
              ),
            if (device != null && device.name.isNotEmpty)
              _InfoRow(label: s.deviceName, value: device.name),
          ],
        ),
        if (access?.status == 'pending') ...[
          const SizedBox(height: AppSpace.section),
          AppGroup(
            header: s.waitingApproval,
            children: [
              _InfoRow(
                label: s.verificationDigits,
                value: access?.pending?.verification ?? '',
                mono: true,
              ),
            ],
          ),
          footnote(s.verifyOnComputer),
        ],
        if (approved && device != null) ...[
          const SizedBox(height: AppSpace.section),
          AppGroup(
            header: s.grantedPermissions,
            separatorIndent: SettingsRow.textInset,
            children: [
              _PermissionRow(
                icon: Icons.visibility_outlined,
                label: s.permView,
                granted: true,
              ),
              _PermissionRow(
                icon: Icons.send_outlined,
                label: s.permSend,
                granted: device.send,
              ),
              _PermissionRow(
                icon: Icons.verified_user_outlined,
                label: s.permApprove,
                granted: device.approve,
              ),
              _PermissionRow(
                icon: Icons.add_moderator_outlined,
                label: s.permExtended,
                granted: device.extendedApproval,
                note: s.permExtendedOff,
              ),
              _PermissionRow(
                icon: Icons.folder_outlined,
                label: s.permFiles,
                granted: device.files,
              ),
              _PermissionRow(
                icon: Icons.attach_file,
                label: s.permAttachments,
                granted: device.attachments,
              ),
              _PermissionRow(
                icon: Icons.add_comment_outlined,
                label: s.permManage,
                granted: device.manage,
              ),
            ],
          ),
          footnote(s.permissionsNote),
        ],
        const SizedBox(height: AppSpace.section),
        AppGroup(
          children: [
            if (access?.status == 'pending')
              SettingsRow(
                key: const ValueKey('computer-cancel-pairing'),
                icon: Icons.close,
                label: s.cancelPairing,
                chevron: false,
                onTap: host.busy
                    ? null
                    : () => perform(context, host.cancelPairing),
              )
            else
              SettingsRow(
                key: const ValueKey('computer-disconnect'),
                icon: Icons.link_off,
                label: s.disconnect,
                chevron: false,
                onTap: () => _disconnect(context),
              ),
          ],
        ),
        footnote(s.disconnectHint),
        if (approved) ...[
          const SizedBox(height: AppSpace.section),
          AppGroup(
            header: s.dangerZone,
            children: [
              SettingsRow(
                key: const ValueKey('computer-end-access'),
                icon: Icons.logout,
                label: s.forgetPairing,
                destructive: true,
                onTap: host.busy ? null : () => _endAccess(context),
              ),
            ],
          ),
          footnote(s.endAccessHint),
        ],
      ],
    );
  }
}

/// A label and its value on one row, the value at the end.
class _InfoRow extends StatelessWidget {
  const _InfoRow({
    required this.label,
    required this.value,
    this.mono = false,
    this.trailing,
  });
  final String label, value;
  final bool mono;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    return MergeSemantics(
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 52),
        child: Padding(
          padding: EdgeInsetsDirectional.fromSTEB(
            14,
            8,
            trailing == null ? 14 : 2,
            8,
          ),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final titleStyle = AppText.rowTitle.copyWith(
                fontWeight: FontWeight.w400,
                fontSize: 16,
                color: colors.textPrimary,
              );
              final valueStyle = (mono ? appMono : const TextStyle()).copyWith(
                fontSize: mono ? 14 : 16,
                color: colors.textSecondary,
              );
              // The value goes beside the label when both fit on one line,
              // otherwise below it, as for a long address or large text.
              final scaler = MediaQuery.textScalerOf(context);
              double width(String text, TextStyle style) {
                final painter = TextPainter(
                  text: TextSpan(text: text, style: style),
                  textDirection: Directionality.of(context),
                  textScaler: scaler,
                  maxLines: 1,
                )..layout();
                final result = painter.width;
                painter.dispose();
                return result;
              }

              final room =
                  constraints.maxWidth -
                  (trailing == null ? 0 : 48) -
                  16 -
                  width(label, titleStyle);
              final beside = width(value, valueStyle) <= room;
              final title = Text(label, style: titleStyle);
              final shown = Text(
                value,
                textAlign: beside ? TextAlign.end : TextAlign.start,
                style: valueStyle,
              );
              return Row(
                children: [
                  if (beside) ...[
                    title,
                    const SizedBox(width: 16),
                    Expanded(child: shown),
                  ] else
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [title, const SizedBox(height: 2), shown],
                      ),
                    ),
                  ?trailing,
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

/// One permission: granted shows a check mark, otherwise a dash with the
/// row dimmed and a note on how to get it.
class _PermissionRow extends StatelessWidget {
  const _PermissionRow({
    required this.icon,
    required this.label,
    required this.granted,
    this.note,
  });
  final IconData icon;
  final String label;
  final bool granted;

  /// Shown when the permission is off; by default, to turn it on on the
  /// computer.
  final String? note;

  @override
  Widget build(BuildContext context) {
    final s = context.strings, colors = AppColors.of(context);
    final color = granted ? colors.textPrimary : colors.textTertiary;
    return Semantics(
      container: true,
      label: '$label, ${granted ? s.allowed : s.notAllowed}',
      hint: granted ? null : note ?? s.permOffHint,
      excludeSemantics: true,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 52),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          child: Row(
            children: [
              Icon(icon, size: AppIconSize.small, color: color),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      label,
                      style: AppText.rowTitle.copyWith(
                        fontWeight: FontWeight.w400,
                        fontSize: 16,
                        color: granted
                            ? colors.textPrimary
                            : colors.textSecondary,
                      ),
                    ),
                    if (!granted)
                      Text(
                        note ?? s.permOffHint,
                        style: AppText.meta.copyWith(
                          color: colors.textTertiary,
                        ),
                      ),
                  ],
                ),
              ),
              Icon(
                granted ? Icons.check : Icons.remove,
                size: AppIconSize.small,
                color: color,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
