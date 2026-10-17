import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:go_router/go_router.dart';
import '../core/diagnostics.dart';
import '../core/providers.dart';
import '../hosts/computer_details_screen.dart';
import '../hosts/computer_switcher_sheet.dart';
import '../hosts/connection_flow.dart';
import '../hosts/host_repository.dart';
import '../core/strings.dart';
import '../core/diagnostics_screen.dart';
import '../ui/app_theme.dart';
import '../ui/chrome.dart';
import '../ui/common.dart';
import '../ui/computer_row.dart';
import '../ui/group.dart';
import '../ui/pickers.dart';
import '../ui/popover_menu.dart';
import '../ui/settings_row.dart';
import '../ui/sheets.dart';
import 'account_repository.dart';
import 'account_scope.dart';
import 'account_strings.dart';
import 'auth_screen.dart';
import '../ui/tokens.dart';

Future<bool> verifyAccount(
  BuildContext context,
  AccountRepository repository, {
  AccountIdentity? identity,
}) async {
  final scope = identity ?? AccountIdentity(repository);
  if (!scope.valid) return false;
  final s = context.strings;
  final fields = await accountInputDialog(context, scope, s.reauth, [
    InputField(
      'password',
      s.password,
      secret: true,
      required: true,
      maxLength: 256,
    ),
    InputField('totp', s.totp, numeric: true, maxLength: 6),
    InputField('recoveryCode', s.recoveryCode, secret: true, maxLength: 128),
  ]);
  if (fields == null || !context.mounted || !scope.valid) return false;
  final verified =
      await perform(
        context,
        () => repository.reauthenticate(
          password: fields['password']!,
          totp: fields['totp'],
          recoveryCode: fields['recoveryCode'],
        ),
      ) ??
      false;
  return verified && scope.valid;
}

/// The "Me" tab: the account, the computers this phone knows, account
/// settings, preferences and support.
class AccountScreen extends ConsumerStatefulWidget {
  const AccountScreen({super.key});

  static const path = '/account';

  @override
  ConsumerState<AccountScreen> createState() => _AccountScreenState();
}

class _AccountScreenState extends ConsumerState<AccountScreen>
    with WidgetsBindingObserver, ComputerConnectionFlow<AccountScreen> {
  int? _accountGeneration;
  String? _accountId;
  Future<List<AccountDevice>>? _devices;

  @override
  String get flowPath => AccountScreen.path;

  /// Removes an account computer, after confirming and verifying the
  /// account. Disconnects when it is the current computer.
  Future<void> _revoke(AccountDevice device, AccountIdentity identity) async {
    final s = context.strings, account = ref.read(accountProvider);
    if (!await confirmAction(context, s.revoke, device.id, destructive: true) ||
        !mounted ||
        !identity.valid ||
        !await verifyAccount(context, account, identity: identity) ||
        !mounted ||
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
    final host = ref.read(hostProvider);
    if (result != null && identity.valid && device.connectionUri != null) {
      await host.clearComputerSnapshot(device.connectionUri!.origin);
    }
    if (mounted && identity.valid) {
      setState(() {
        _devices = account.devices();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final account = ref.watch(accountProvider),
        host = ref.watch(hostProvider),
        preferences = ref.watch(preferencesProvider),
        s = context.strings;
    navigateWhenApproved(host);
    final identity = AccountIdentity(account);
    if (_accountGeneration != account.identityGeneration ||
        _accountId != account.profile?.id) {
      _accountGeneration = account.identityGeneration;
      _accountId = account.profile?.id;
      _devices = account.profile == null ? null : account.devices();
    }
    final profile = account.profile;
    final version = ref.watch(diagnosticsProvider).buildInfo.appVersion;
    return ListView(
      padding: const EdgeInsets.fromLTRB(
        AppSpace.gutter,
        0,
        AppSpace.gutter,
        120,
      ),
      children: [
        AppLargeTitle(
          s.account,
          padding: const EdgeInsets.only(top: 12, bottom: 8),
        ),
        if (account.busy) const LinearProgressIndicator(minHeight: 2),
        if (account.error != null)
          ErrorNotice(
            account.error!,
            retry: profile == null
                ? null
                : () => perform(context, account.refresh),
          ),
        if (preferences.error != null) ErrorNotice(preferences.error!),
        if (account.uncertain) ErrorNotice(s.uncertain),
        _ProfileHeader(account: account),
        const SizedBox(height: AppSpace.section),
        _ComputersSection(
          host: host,
          devices: identity.valid ? _devices : null,
          onConnectNew: host.busy ? null : connectByScan,
          onConnect: (address, {name, fromAccount = false}) => connectTo(
            address,
            name: name,
            identity: fromAccount ? identity : null,
          ),
          onRevoke: account.busy || account.uncertain
              ? null
              : (device) => _revoke(device, identity),
        ),
        if (profile != null) ...[
          const SizedBox(height: AppSpace.section),
          AppGroup(
            header: s.accountGroup,
            separatorIndent: SettingsRow.textInset,
            children: [
              SettingsRow(
                key: const ValueKey('account-security'),
                icon: Icons.shield_outlined,
                label: s.security,
                value: profile.totpEnabled ? s.totpOn : s.totpOff,
                onTap: () => Navigator.of(context, rootNavigator: true).push(
                  MaterialPageRoute<void>(
                    builder: (_) => SecurityScreen(identity: identity),
                  ),
                ),
              ),
              SettingsRow(
                icon: Icons.devices_outlined,
                label: s.loginSessions,
                onTap: () => Navigator.of(context, rootNavigator: true).push(
                  MaterialPageRoute<void>(
                    builder: (_) => const AccountListScreen(sessions: true),
                  ),
                ),
              ),
              SettingsRow(
                icon: Icons.history,
                label: s.activity,
                onTap: () => Navigator.of(context, rootNavigator: true).push(
                  MaterialPageRoute<void>(
                    builder: (_) => const AccountListScreen(sessions: false),
                  ),
                ),
              ),
            ],
          ),
        ],
        const SizedBox(height: AppSpace.section),
        AppGroup(
          header: s.preferences,
          separatorIndent: SettingsRow.textInset,
          children: [
            _AppearanceRow(
              value: preferences.theme,
              onChanged: (value) => preferences.update(theme: value),
            ),
            SettingsRow.toggle(
              icon: Icons.blur_off,
              label: s.opaque,
              subtitle: s.opaqueHint,
              selected: preferences.reduceTransparency,
              onChanged: (value) => preferences.update(opaque: value),
            ),
            SettingsRow.toggle(
              icon: Icons.animation,
              label: s.reduceMotion,
              selected: preferences.reduceMotion,
              onChanged: (value) => preferences.update(motion: value),
            ),
            AppPickerRow<String>(
              icon: Icons.translate,
              label: s.language,
              value: preferences.locale?.toLanguageTag() ?? 'system',
              choices: {
                'system': s.system,
                'zh-Hans': '简体中文',
                'zh-Hant': '繁體中文',
                'en': 'English',
                'ja': '日本語',
              },
              onChanged: (value) => preferences.update(language: value),
            ),
          ],
        ),
        const SizedBox(height: AppSpace.section),
        AppGroup(
          header: s.support,
          separatorIndent: SettingsRow.textInset,
          children: [
            SettingsRow(
              icon: Icons.monitor_heart_outlined,
              label: s.diagnostics,
              onTap: () => Navigator.of(context, rootNavigator: true).push(
                MaterialPageRoute<void>(
                  builder: (_) => const DiagnosticsScreen(),
                ),
              ),
            ),
            SettingsRow(
              key: const ValueKey('account-about'),
              icon: Icons.info_outline,
              label: s.aboutLicenses,
              value: version,
              onTap: () => showLicensePage(
                context: context,
                applicationName: 'AgentKib',
                applicationVersion: version,
                useRootNavigator: true,
              ),
            ),
          ],
        ),
        if (profile != null) ...[
          const SizedBox(height: AppSpace.section),
          AppGroup(
            children: [
              _CenteredAction(
                key: const ValueKey('account-logout'),
                label: s.logout,
                onTap: account.busy
                    ? null
                    : () async {
                        if (await confirmAction(
                              context,
                              s.logout,
                              s.logoutHint,
                            ) &&
                            context.mounted &&
                            identity.valid) {
                          await perform(context, account.logout);
                        }
                      },
              ),
            ],
          ),
        ],
      ],
    );
  }
}

/// Who is signed in and how many of the account's computer slots are used,
/// or how to sign in.
class _ProfileHeader extends StatelessWidget {
  const _ProfileHeader({required this.account});
  final AccountRepository account;

  @override
  Widget build(BuildContext context) {
    final s = context.strings, colors = AppColors.of(context);
    final profile = account.profile;
    final avatar = Container(
      width: 56,
      height: 56,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: profile == null ? colors.surface2 : colors.prominent,
      ),
      child: profile == null
          ? Icon(Icons.person_outline, color: colors.textSecondary)
          : Text(
              profile.username.characters.first.toUpperCase(),
              style: AppText.largeTitle.copyWith(
                fontSize: 24,
                color: colors.onProminent,
              ),
            ),
    );
    if (profile == null) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              ExcludeSemantics(child: avatar),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      s.notSignedIn,
                      style: AppText.sectionTitle.copyWith(
                        color: colors.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      s.loginHint,
                      style: AppText.rowSubtitle.copyWith(
                        color: colors.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          LiquidGlassButton(
            prominent: true,
            loading: account.busy,
            onPressed: account.busy
                ? null
                : () => openAccountAuthentication(context),
            icon: Icons.login,
            sfSymbol: 'person.crop.circle',
            label: s.login,
          ),
        ],
      );
    }
    return Row(
      children: [
        ExcludeSemantics(child: avatar),
        const SizedBox(width: 14),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                profile.username,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppText.largeTitle.copyWith(
                  fontSize: 24,
                  color: colors.textPrimary,
                ),
              ),
              Text(
                s.accountSignedIn,
                style: AppText.rowSubtitle.copyWith(
                  color: colors.textSecondary,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(width: 12),
        MergeSemantics(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                '${profile.deviceCount} / ${profile.deviceLimit}',
                style: AppText.sectionTitle.copyWith(color: colors.textPrimary),
              ),
              Text(
                s.computers,
                style: AppText.meta.copyWith(color: colors.textSecondary),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

typedef _Connect =
    void Function(String address, {String? name, bool fromAccount});

/// The computers this phone knows: the current one, which opens its
/// details, the other paired ones and the account's computers, which
/// connect, and connecting a new one.
class _ComputersSection extends StatelessWidget {
  const _ComputersSection({
    required this.host,
    required this.devices,
    required this.onConnectNew,
    required this.onConnect,
    required this.onRevoke,
  });
  final HostRepository host;
  final Future<List<AccountDevice>>? devices;
  final VoidCallback? onConnectNew;
  final _Connect onConnect;
  final ValueChanged<AccountDevice>? onRevoke;

  @override
  Widget build(BuildContext context) {
    final s = context.strings, colors = AppColors.of(context);
    final current = host.current;
    final others = host.saved
        .where((saved) => saved.address != current?.address)
        .toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              flex: 2,
              child: Padding(
                padding: const EdgeInsetsDirectional.only(start: 14),
                child: Semantics(
                  header: true,
                  child: Text(
                    s.computers,
                    style: AppText.rowSubtitle.copyWith(
                      fontWeight: FontWeight.w600,
                      color: colors.textSecondary,
                    ),
                  ),
                ),
              ),
            ),
            Flexible(
              flex: 3,
              child: Align(
                alignment: AlignmentDirectional.centerEnd,
                child: TextButton.icon(
                  key: const ValueKey('account-connect-computer'),
                  onPressed: onConnectNew,
                  style: TextButton.styleFrom(
                    minimumSize: const Size(48, 48),
                    foregroundColor: colors.textPrimary,
                  ),
                  icon: const Icon(
                    Icons.qr_code_scanner,
                    size: AppIconSize.small,
                  ),
                  label: Text(
                    s.connectNewComputer,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
            ),
          ],
        ),
        FutureBuilder<List<AccountDevice>>(
          future: devices,
          builder: (context, snapshot) {
            final known = {current?.address, ...others.map((v) => v.address)};
            final accountDevices = [
              for (final device in snapshot.data ?? const <AccountDevice>[])
                if (!known.contains(device.connectionUri?.origin)) device,
            ];
            final connection = computerConnection(host);
            final access = host.access;
            final rows = [
              if (current != null)
                ComputerRow(
                  key: const ValueKey('account-current-computer'),
                  name: current.name,
                  tone: connection.tone,
                  state:
                      access != null &&
                          !access.approved &&
                          access.status != 'pending' &&
                          !host.busy
                      ? s.notPaired
                      : connection.label(context),
                  detail: s.current,
                  selected: true,
                  trailing: Icon(
                    Icons.chevron_right,
                    size: AppIconSize.small,
                    color: colors.textTertiary,
                  ),
                  onTap: () => context.push(ComputerDetailsScreen.path),
                ),
              for (final saved in others)
                ComputerRow(
                  name: saved.name,
                  tone: StatusTone.neutral,
                  state: s.paired,
                  detail: saved.address,
                  onTap: host.busy
                      ? null
                      : () => onConnect(saved.address, name: saved.name),
                ),
              for (final device in accountDevices)
                ComputerRow(
                  name: device.id,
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
                  hint: device.revoked
                      ? s.revokedComputerHint
                      : device.online
                      ? null
                      : s.offlineComputerHint,
                  trailing: device.revoked || onRevoke == null
                      ? null
                      : Builder(
                          builder: (anchor) => IconButton(
                            tooltip: s.revoke,
                            icon: Icon(
                              Icons.more_horiz,
                              color: colors.textSecondary,
                            ),
                            onPressed: () async {
                              final choice = await showPopoverMenu<bool>(
                                context,
                                anchorContext: anchor,
                                width: 220,
                                sections: [
                                  [
                                    PopoverMenuItem(
                                      value: true,
                                      label: s.revoke,
                                      icon: Icons.link_off,
                                      destructive: true,
                                    ),
                                  ],
                                ],
                              );
                              if (choice == true) onRevoke!(device);
                            },
                          ),
                        ),
                  onTap:
                      device.revoked ||
                          device.connectionUri == null ||
                          host.busy
                      ? null
                      : () => onConnect(
                          device.connectionUri.toString(),
                          fromAccount: true,
                        ),
                ),
            ];
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                AppGroup(
                  separatorIndent: ComputerRow.textInset,
                  children: rows.isEmpty
                      ? [
                          SettingsRow(
                            key: const ValueKey('account-no-computer'),
                            icon: Icons.computer,
                            label: s.noComputer,
                            subtitle: s.linkComputer,
                            onTap: onConnectNew,
                          ),
                        ]
                      : rows,
                ),
                if (snapshot.hasError) ErrorNotice(snapshot.error!),
              ],
            );
          },
        ),
      ],
    );
  }
}

/// Appearance: follow the system, light or dark. The segments sit beside
/// the label when they fit, otherwise below it.
class _AppearanceRow extends StatelessWidget {
  const _AppearanceRow({required this.value, required this.onChanged});
  final ThemeMode value;
  final ValueChanged<ThemeMode> onChanged;

  @override
  Widget build(BuildContext context) {
    final s = context.strings, colors = AppColors.of(context);
    final label = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(
          Icons.brightness_6_outlined,
          size: AppIconSize.small,
          color: colors.textPrimary,
        ),
        const SizedBox(width: 12),
        Flexible(
          child: Text(
            s.appearance,
            style: AppText.rowTitle.copyWith(
              fontWeight: FontWeight.w400,
              color: colors.textPrimary,
            ),
          ),
        ),
      ],
    );
    final segments = LiquidGlassSegmentedControl<ThemeMode>(
      key: const ValueKey('account-appearance'),
      segments: [
        for (final mode in ThemeMode.values)
          LiquidGlassSegment(
            value: mode,
            label: switch (mode) {
              ThemeMode.system => s.system,
              ThemeMode.light => s.light,
              ThemeMode.dark => s.dark,
            },
          ),
      ],
      selected: value,
      onChanged: onChanged,
    );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      child: LayoutBuilder(
        builder: (context, constraints) =>
            constraints.maxWidth >= 300 &&
                MediaQuery.textScalerOf(context).scale(1) <= 1.3
            ? Row(
                children: [
                  label,
                  const SizedBox(width: 12),
                  Expanded(child: segments),
                ],
              )
            : Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    child: label,
                  ),
                  segments,
                ],
              ),
      ),
    );
  }
}

/// A centred action on its own row, such as signing out.
class _CenteredAction extends StatelessWidget {
  const _CenteredAction({super.key, required this.label, this.onTap});
  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    return Semantics(
      button: true,
      child: InkWell(
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 52),
          child: Center(
            child: Text(
              label,
              style: AppText.rowTitle.copyWith(
                fontSize: 16,
                color: onTap == null ? colors.textTertiary : colors.failed.main,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class SecurityScreen extends ConsumerWidget {
  const SecurityScreen({super.key, required this.identity});
  final AccountIdentity identity;
  Future<void> _sensitive(
    BuildContext context,
    WidgetRef ref,
    Future<void> Function(AccountRepository repository) action,
  ) async {
    final account = ref.read(accountProvider);
    if (!identity.valid ||
        !await verifyAccount(context, account, identity: identity) ||
        !context.mounted ||
        !identity.valid) {
      return;
    }
    await perform(context, () => action(account), showSuccess: true);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final account = ref.watch(accountProvider), s = context.strings;
    final enabled =
        account.profile != null && !account.busy && !account.uncertain;
    return Scaffold(
      appBar: appNavigationBar(context, title: s.security),
      body: AccountIdentityGuard(
        identity: identity,
        child: ListView(
          padding: const EdgeInsets.all(AppSpace.gutter),
          children: [
            if (account.busy) const LinearProgressIndicator(),
            if (account.uncertain)
              ErrorNotice(
                'outcome_unconfirmed',
                retry: () => perform(context, account.refresh),
              ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.password),
              title: Text(s.changePassword),
              onTap: !enabled
                  ? null
                  : () async {
                      final value = await accountInputDialog(
                        context,
                        identity,
                        s.changePassword,
                        [
                          InputField(
                            'password',
                            s.newPassword,
                            secret: true,
                            required: true,
                            maxLength: 256,
                          ),
                        ],
                      );
                      if (value == null ||
                          !context.mounted ||
                          !identity.valid) {
                        return;
                      }
                      await _sensitive(context, ref, (repository) async {
                        await repository.mutate('/v1/account/password', {
                          'password': value['password'],
                        });
                        if (identity.valid) await repository.refresh();
                      });
                    },
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.phonelink_lock),
              title: Text(
                account.profile?.totpEnabled == true
                    ? s.disableTotp
                    : s.enableTotp,
              ),
              onTap: !enabled
                  ? null
                  : () async {
                      final disable = account.profile!.totpEnabled;
                      if (disable &&
                          !await confirmAction(
                            context,
                            s.disableTotp,
                            s.reauth,
                            destructive: true,
                          )) {
                        return;
                      }
                      if (!context.mounted || !identity.valid) return;
                      await _sensitive(context, ref, (repository) async {
                        if (disable) {
                          await repository.mutate('/v1/account/totp', {
                            'action': 'disable',
                          });
                        } else {
                          final setup = await repository.mutate(
                            '/v1/account/totp',
                            {'action': 'setup'},
                          );
                          if (!context.mounted || !identity.valid) return;
                          final value = await accountInputDialog(
                            context,
                            identity,
                            s.enableTotp,
                            [
                              InputField(
                                'code',
                                s.code,
                                required: true,
                                numeric: true,
                                maxLength: 6,
                              ),
                            ],
                            message: '${s.totpSecret}\n\n${setup['secret']}',
                          );
                          if (value == null || !identity.valid) return;
                          await repository.mutate('/v1/account/totp', {
                            'action': 'enable',
                            'code': value['code'],
                          });
                        }
                        if (identity.valid) await repository.refresh();
                      });
                    },
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.key),
              title: Text(s.regenerate),
              onTap: !enabled
                  ? null
                  : () async {
                      if (!await confirmAction(
                            context,
                            s.regenerate,
                            s.recoveryHint,
                            destructive: true,
                          ) ||
                          !context.mounted) {
                        return;
                      }
                      await _sensitive(context, ref, (repository) async {
                        final result = await repository.mutate(
                          '/v1/account/recovery-codes',
                        );
                        if (!context.mounted || !identity.valid) return;
                        final codes = (result['recoveryCodes'] as List<Object?>)
                            .cast<String>()
                            .toList();
                        await showAppSheet<void>(
                          context,
                          title: s.recoveryCodes,
                          dismissible: false,
                          builder: (_) => AccountIdentityGuard(
                            identity: identity,
                            dialog: true,
                            child: _RecoveryCodes(codes: codes),
                          ),
                        );
                        codes.fillRange(0, codes.length, '');
                        if (identity.valid) await repository.refresh();
                      });
                    },
            ),
            const Divider(),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(
                Icons.delete_forever,
                color: Theme.of(context).colorScheme.error,
              ),
              title: Text(s.deleteAccount),
              onTap: !enabled
                  ? null
                  : () async {
                      if (!await confirmAction(
                            context,
                            s.deleteAccount,
                            s.deleteHint,
                            destructive: true,
                          ) ||
                          !context.mounted) {
                        return;
                      }
                      await _sensitive(context, ref, (repository) async {
                        await repository.mutate('/v1/account', {}, 'DELETE');
                        identity.check();
                        await repository.forgetLocalLogin();
                        if (context.mounted) Navigator.pop(context);
                      });
                    },
            ),
          ],
        ),
      ),
    );
  }
}

class _RecoveryCodes extends StatefulWidget {
  const _RecoveryCodes({required this.codes});
  final List<String> codes;
  @override
  State<_RecoveryCodes> createState() => _RecoveryCodesState();
}

class _RecoveryCodesState extends State<_RecoveryCodes> {
  bool saved = false;
  @override
  void dispose() {
    widget.codes.fillRange(0, widget.codes.length, '');
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: saved,
    child: AppSheetPage(
      title: context.strings.recoveryCodes,
      actions: [
        LiquidGlassAction(
          id: 'recovery-continue',
          label: context.strings.continueAction,
          onPressed: saved ? () => Navigator.pop(context) : null,
        ),
      ],
      children: [
        Text(context.strings.recoveryHint),
        const SizedBox(height: 16),
        SelectableText(widget.codes.join('\n'), style: appMono),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: TextButton.icon(
            onPressed: () =>
                Clipboard.setData(ClipboardData(text: widget.codes.join('\n'))),
            icon: const Icon(Icons.copy),
            label: Text(context.strings.copy),
          ),
        ),
        CheckboxListTile(
          contentPadding: EdgeInsets.zero,
          value: saved,
          onChanged: (value) => setState(() => saved = value ?? false),
          title: Text(context.strings.savedCodes),
        ),
      ],
    ),
  );
}

class AccountListScreen extends ConsumerStatefulWidget {
  const AccountListScreen({super.key, required this.sessions});
  final bool sessions;
  @override
  ConsumerState<AccountListScreen> createState() => _AccountListScreenState();
}

class _AccountListScreenState extends ConsumerState<AccountListScreen> {
  late Future<List<Json>> _data;
  late AccountIdentity _identity;
  @override
  void initState() {
    super.initState();
    _identity = AccountIdentity(ref.read(accountProvider));
    _load();
  }

  void _load() {
    final repository = ref.read(accountProvider);
    _data = !_identity.valid
        ? Future.value([])
        : widget.sessions
        ? repository.sessions()
        : repository.events();
  }

  @override
  Widget build(BuildContext context) {
    final account = ref.watch(accountProvider), s = context.strings;
    return Scaffold(
      appBar: appNavigationBar(
        context,
        title: widget.sessions
            ? context.strings.loginSessions
            : context.strings.activity,
        actions: [
          LiquidGlassAction(
            id: 'refresh',
            label: s.refresh,
            onPressed: _identity.valid ? () => setState(_load) : null,
            icon: Icons.refresh,
            sfSymbol: 'arrow.clockwise',
          ),
        ],
      ),
      body: AccountIdentityGuard(
        identity: _identity,
        child: FutureBuilder<List<Json>>(
          future: _data,
          builder: (context, snapshot) {
            if (snapshot.hasError) {
              return Padding(
                padding: const EdgeInsets.all(AppSpace.gutter),
                child: ErrorNotice(
                  snapshot.error!,
                  retry: () => setState(_load),
                ),
              );
            }
            if (snapshot.connectionState != ConnectionState.done ||
                !snapshot.hasData) {
              return const Center(child: CircularProgressIndicator());
            }
            if (snapshot.data!.isEmpty) {
              return EmptyState(
                icon: Icons.history,
                message: context.strings.empty,
              );
            }
            return ListView.builder(
              itemCount: snapshot.data!.length,
              itemBuilder: (context, index) {
                final item = snapshot.data![index];
                final label = widget.sessions
                    ? '${s.sessionClient(item)}${item['current'] == true ? ' · ${context.strings.current}' : ''}'
                    : s.accountEvent(item['type']);
                final detail = widget.sessions
                    ? '${s.created}: ${displayTime(context, item['createdAt'])}\n${s.expires}: ${displayTime(context, item['expiresAt'])}'
                    : '${displayTime(context, item['at'])}${item['deviceId'] is String ? '\n${item['deviceId']}' : ''}';
                return ListTile(
                  title: Text(label),
                  subtitle: Text(detail),
                  trailing: widget.sessions
                      ? IconButton(
                          tooltip: context.strings.revoke,
                          icon: const Icon(Icons.logout),
                          onPressed:
                              account.busy ||
                                  account.uncertain ||
                                  item['id'] is! String
                              ? null
                              : () async {
                                  if (!await confirmAction(
                                        context,
                                        context.strings.revoke,
                                        '$label\n\n${s.sessionHint}',
                                        destructive: true,
                                      ) ||
                                      !context.mounted ||
                                      !_identity.valid) {
                                    return;
                                  }
                                  final repository = ref.read(accountProvider);
                                  if (!await verifyAccount(
                                        context,
                                        repository,
                                        identity: _identity,
                                      ) ||
                                      !context.mounted ||
                                      !_identity.valid) {
                                    return;
                                  }
                                  await perform(context, () async {
                                    await repository.mutate(
                                      '/v1/account/sessions/${Uri.encodeComponent(item['id'] as String)}',
                                      {},
                                      'DELETE',
                                    );
                                    if (item['current'] == true) {
                                      _identity.check();
                                      await repository.forgetLocalLogin();
                                      if (context.mounted) {
                                        Navigator.pop(context);
                                      }
                                    } else if (mounted && _identity.valid) {
                                      setState(_load);
                                    }
                                  });
                                },
                        )
                      : null,
                );
              },
            );
          },
        ),
      ),
    );
  }
}
