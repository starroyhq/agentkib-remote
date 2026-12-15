import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';
import 'computer_names.dart';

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
import '../ui/page_refresh.dart';
import '../ui/computer_row.dart';
import '../ui/group.dart';
import '../ui/pickers.dart';
import '../push/notification_policy_screen.dart';
import '../ui/settings_row.dart';
import '../ui/sheets.dart';
import '../ui/solid_surface.dart';
import '../ui/toast.dart';
import '../ui/account_rows.dart';
import '../ui/form_fields.dart';
import 'about_screen.dart';
import 'account_repository.dart';
import 'relay_usage_panel.dart';
import 'account_scope.dart';
import 'account_strings.dart';
import 'auth_screen.dart';
import 'factor_fields.dart';
import 'recovery_codes_sheet.dart';
import '../ui/tokens.dart';

export 'computer_names.dart' show renameAccountDevice;

/// Asks for the password and, when two-step verification is on, a second
/// factor, then re-verifies the account before a sensitive change. Returns
/// whether the same account is still signed in and verified.
Future<bool> verifyAccount(
  BuildContext context,
  AccountRepository repository, {
  AccountIdentity? identity,
}) async {
  final scope = identity ?? AccountIdentity(repository);
  if (!scope.valid) return false;
  final fields = await showAppSheet<Map<String, String>>(
    context,
    title: context.strings.reauth,
    builder: (_) => AccountIdentityGuard(
      identity: scope,
      dialog: true,
      child: _ReauthSheet(totpEnabled: repository.profile?.totpEnabled == true),
    ),
  );
  if (fields == null || !context.mounted || !scope.valid) return false;
  final verified =
      await perform(
        context,
        () => repository.reauthenticate(
          password: fields['password']!,
          totp: fields['totp'],
        ),
      ) ??
      false;
  return verified && scope.valid;
}

Future<void> revokeVerifiedAccountComputer(
  BuildContext context,
  AccountIdentity identity,
  HostRepository host,
  AccountDevice device,
) async {
  final account = identity.repository;
  final result = await perform(context, () => account.revokeDevice(device.id));
  if (result == null || !identity.valid) return;
  if (result['revoked'] == true && context.mounted) {
    final s = context.strings;
    final localUnconfirmed = account.diagnosticRevocationUnconfirmed;
    showAppToast(
      context,
      localUnconfirmed
          ? s.computerRevokedDiagnosticsUnconfirmed
          : s.eventDeviceRevoked,
      icon: localUnconfirmed
          ? Icons.warning_amber_rounded
          : Icons.check_circle_outline,
      success: !localUnconfirmed,
    );
  }
  if (device.connectionUri case final uri?) {
    await host.clearComputerSnapshot(uri.origin);
  }
}

String accountComputerDirectoryError(BuildContext context, Object error) {
  final s = context.strings;
  final message = s.errorText(error);
  return message == s.requestFailed ? s.accountComputersReadFailed : message;
}

/// The "Me" tab: the signed-in account, the paired computers and their
/// relay usage, with a page for app settings.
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
  bool? _accountNeedsReauthentication;
  Future<List<AccountDevice>>? _devices;

  @override
  String get flowPath => AccountScreen.path;

  Future<void> _refreshComputers() async {
    final account = ref.read(accountProvider);
    if (account.profile == null || account.busy) return;
    final identity = AccountIdentity(account);
    final refreshed = await perform(context, () async {
      await account.refresh(includeDevices: true);
      return true;
    }, errorMessage: (_) => null);
    if (refreshed == true && mounted && identity.valid) {
      setState(() {
        _devices = Future.value(account.cachedDevices);
      });
    }
  }

  /// Removes an account computer, after confirming and verifying the
  /// account. Disconnects when it is the current computer.
  Future<void> _revoke(AccountDevice device, AccountIdentity identity) async {
    final s = context.strings, account = identity.repository;
    if (!await confirmAction(context, s.revoke, device.id, destructive: true) ||
        !mounted ||
        !identity.valid ||
        !await verifyAccount(context, account, identity: identity) ||
        !mounted ||
        !identity.valid) {
      return;
    }
    await revokeVerifiedAccountComputer(
      context,
      identity,
      ref.read(hostProvider),
      device,
    );
    if (mounted && identity.valid) {
      setState(() {
        _devices = account.devices();
      });
    }
  }

  Future<void> _rename(AccountDevice device, AccountIdentity identity) async {
    final account = ref.read(accountProvider);
    if (await renameAccountDevice(
          context,
          account,
          device,
          identity: identity,
        ) &&
        mounted &&
        identity.valid) {
      setState(() {
        _devices = account.devices();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final account = ref.watch(accountProvider),
        host = ref.watch(hostProvider),
        s = context.strings;
    navigateWhenApproved(host);
    final identity = AccountIdentity(account);
    if (_accountGeneration != account.identityGeneration ||
        _accountId != account.profile?.id ||
        _accountNeedsReauthentication != account.needsReauthentication) {
      _accountGeneration = account.identityGeneration;
      _accountId = account.profile?.id;
      _accountNeedsReauthentication = account.needsReauthentication;
      _devices = account.profile == null || account.needsReauthentication
          ? null
          : account.devices();
      if (account.profile != null && !account.needsReauthentication) {
        final generation = account.identityGeneration;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && generation == account.identityGeneration) {
            account.refreshRelayUsage().catchError((Object _) => null);
          }
        });
      }
    }
    final profile = account.profile;
    Widget buildList(BuildContext context, Widget loading) => ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: EdgeInsets.fromLTRB(
        AppSpace.gutter,
        0,
        AppSpace.gutter,
        math.max(140.0, MediaQuery.paddingOf(context).bottom + 104.0),
      ),
      children: [
        AppLargeTitle(
          s.account,
          padding: const EdgeInsets.only(top: 12, bottom: 8),
        ),
        loading,
        if (account.error != null && !account.needsReauthentication)
          ErrorNotice(
            account.error!,
            retry: profile == null ? account.initialize : _refreshComputers,
          ),
        if (account.uncertain) ErrorNotice(s.uncertain),
        _ProfileHeader(
          account: account,
          onScan: connectByScan,
          onTap: !identity.valid || account.needsReauthentication
              ? null
              : () => Navigator.of(context, rootNavigator: true).push(
                  MaterialPageRoute<void>(
                    builder: (_) => AccountDetailScreen(identity: identity),
                  ),
                ),
        ),
        if (account.needsReauthentication) ...[
          const SizedBox(height: 12),
          OutcomeBanner(
            key: const ValueKey('account-reauth-banner'),
            message: s.accountRefreshSignInRequired,
            icon: Icons.help_outline,
            tone: StatusTone.verify,
          ),
          const SizedBox(height: 12),
          if (profile != null)
            LiquidGlassButton(
              key: const ValueKey('account-sign-in-again'),
              prominent: true,
              onPressed: account.busy
                  ? null
                  : () => openAccountAuthentication(context),
              icon: Icons.login,
              label: s.signInAgain,
            ),
        ],
        const SizedBox(height: AppSpace.section),
        _ComputersSection(
          host: host,
          account: account,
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
          onRename: account.busy || account.uncertain
              ? null
              : (device) => _rename(device, identity),
        ),
        if (profile != null) RelayUsagePanel(account: account),
        const SizedBox(height: AppSpace.section),
        AppGroup(
          separatorIndent: SettingsRow.textInset,
          children: [
            SettingsRow(
              key: const ValueKey('account-settings'),
              icon: Icons.settings_outlined,
              label: s.settings,
              onTap: () => Navigator.of(context, rootNavigator: true).push(
                MaterialPageRoute<void>(builder: (_) => const SettingsScreen()),
              ),
            ),
          ],
        ),
      ],
    );
    return PageRefresh(
      onRefresh: _refreshComputers,
      initialLoading: account.restoring && profile == null,
      builder: buildList,
    );
  }
}

/// The account's pages and signing out, reached from Me.
class AccountDetailScreen extends ConsumerWidget {
  const AccountDetailScreen({super.key, required this.identity});
  final AccountIdentity identity;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final account = ref.watch(accountProvider), s = context.strings;
    final profile = account.profile;
    return Scaffold(
      appBar: appNavigationBar(context, title: s.accountGroup),
      body: AccountIdentityGuard(
        identity: identity,
        child: profile == null
            ? const SizedBox.shrink()
            : ListView(
                padding: const EdgeInsets.fromLTRB(
                  AppSpace.gutter,
                  8,
                  AppSpace.gutter,
                  40,
                ),
                children: [
                  _ProfileHeader(account: account),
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
                        onTap: () =>
                            Navigator.of(context, rootNavigator: true).push(
                              MaterialPageRoute<void>(
                                builder: (_) =>
                                    SecurityScreen(identity: identity),
                              ),
                            ),
                      ),
                      SettingsRow(
                        icon: Icons.devices_outlined,
                        label: s.loginSessions,
                        onTap: () =>
                            Navigator.of(context, rootNavigator: true).push(
                              MaterialPageRoute<void>(
                                builder: (_) => AccountListScreen(
                                  sessions: true,
                                  identity: identity,
                                ),
                              ),
                            ),
                      ),
                      SettingsRow(
                        icon: Icons.history,
                        label: s.activity,
                        onTap: () =>
                            Navigator.of(context, rootNavigator: true).push(
                              MaterialPageRoute<void>(
                                builder: (_) => AccountListScreen(
                                  sessions: false,
                                  identity: identity,
                                ),
                              ),
                            ),
                      ),
                    ],
                  ),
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
                                  if (context.mounted &&
                                      account.profile == null &&
                                      ModalRoute.isCurrentOf(context) == true) {
                                    await Navigator.of(context).maybePop();
                                  }
                                }
                              },
                      ),
                    ],
                  ),
                ],
              ),
      ),
    );
  }
}

/// The app's settings, reached from Me: appearance, language, sending and
/// notifications, then support.
class SettingsScreen extends ConsumerWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final preferences = ref.watch(preferencesProvider), s = context.strings;
    final version = ref.watch(diagnosticsProvider).buildInfo.appVersion;
    return Scaffold(
      appBar: appNavigationBar(context, title: s.settings),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(
          AppSpace.gutter,
          8,
          AppSpace.gutter,
          40,
        ),
        children: [
          if (preferences.error != null) ErrorNotice(preferences.error!),
          AppGroup(
            header: s.preferences,
            separatorIndent: SettingsRow.textInset,
            children: [
              SettingsRow(
                key: const ValueKey('notification-settings'),
                icon: Icons.notifications_outlined,
                label: s.pushAlerts,
                onTap: () => Navigator.of(context, rootNavigator: true).push(
                  MaterialPageRoute<void>(
                    builder: (_) => const NotificationPolicyScreen(),
                  ),
                ),
              ),
              _AppearanceRow(
                value: preferences.theme,
                onChanged: (value) => preferences.update(theme: value),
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
              AppPickerRow<String>(
                key: const ValueKey('account-send-while-running'),
                icon: Icons.send_outlined,
                label: s.sendWhileRunning,
                value: preferences.sendWhileRunning,
                choices: {
                  'queue': s.sendWhileRunningQueue,
                  'steer': s.sendWhileRunningSteer,
                },
                onChanged: (value) =>
                    preferences.update(sendWhileRunning: value),
              ),
              SettingsRow.toggle(
                icon: Icons.blur_off,
                label: s.opaque,
                selected: preferences.reduceTransparency,
                onChanged: (value) => preferences.update(opaque: value),
              ),
              SettingsRow.toggle(
                icon: Icons.animation,
                label: s.reduceMotion,
                selected: preferences.reduceMotion,
                onChanged: (value) => preferences.update(motion: value),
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
                onTap: () => Navigator.of(context, rootNavigator: true).push(
                  MaterialPageRoute<void>(builder: (_) => const AboutScreen()),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Who is signed in, or how to sign in. The computers are listed below it on
/// Me, so it does not count them.
class _ProfileHeader extends StatelessWidget {
  const _ProfileHeader({required this.account, this.onScan, this.onTap});
  final AccountRepository account;

  /// Opens the account's page; signed in, the header is then a card.
  final VoidCallback? onTap;

  /// Starts pairing a computer by its QR code, when sign-in is left for it.
  final VoidCallback? onScan;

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
                child: Text(
                  account.restoring ? s.accountRestoring : s.notSignedIn,
                  style: AppText.sectionTitle.copyWith(
                    color: colors.textPrimary,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          LiquidGlassButton(
            prominent: true,
            loading: account.busy || account.restoring,
            onPressed: account.busy || account.restoring
                ? null
                : () async {
                    if (await openAccountAuthentication(context) &&
                        context.mounted) {
                      onScan?.call();
                    }
                  },
            icon: Icons.login,
            sfSymbol: 'person.crop.circle',
            label: s.login,
          ),
        ],
      );
    }
    final row = Row(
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
            ],
          ),
        ),
        if (onTap != null) ...[
          const SizedBox(width: 6),
          Icon(
            Icons.chevron_right,
            size: AppIconSize.tiny,
            color: colors.textTertiary,
          ),
        ],
      ],
    );
    if (onTap == null) return row;
    // Signed in, the header is the card that opens the account's page.
    return AppGroup(
      children: [
        MergeSemantics(
          child: Semantics(
            button: true,
            child: InkWell(
              key: const ValueKey('account-profile'),
              onTap: onTap,
              child: Padding(padding: const EdgeInsets.all(14), child: row),
            ),
          ),
        ),
      ],
    );
  }
}

typedef _Connect =
    void Function(String address, {String? name, bool fromAccount});

/// What the menu of an account computer offers.
enum _DeviceAction { rename, revoke, sectionRevoke }

/// The computers this phone knows: the current one, which opens its
/// details, the other paired ones and the account's computers, which
/// connect, and connecting a new one.
class _ComputersSection extends StatelessWidget {
  const _ComputersSection({
    required this.host,
    required this.account,
    required this.devices,
    required this.onConnectNew,
    required this.onConnect,
    required this.onRevoke,
    required this.onRename,
  });
  final HostRepository host;
  final AccountRepository account;
  final Future<List<AccountDevice>>? devices;
  final VoidCallback? onConnectNew;
  final _Connect onConnect;
  final ValueChanged<AccountDevice>? onRevoke;
  final ValueChanged<AccountDevice>? onRename;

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
          key: ValueKey((account.identityGeneration, account.profile?.id)),
          future: devices,
          builder: (context, snapshot) {
            final known = {current?.address, ...others.map((v) => v.address)};
            final accountDevices = [
              for (final device
                  in account.hasDeviceDirectory
                      ? account.cachedDevices
                      : snapshot.data ?? const <AccountDevice>[])
                if (!known.contains(device.connectionUri?.origin))
                  (
                    device,
                    device.revoked ||
                        account.isDeviceRevocationConfirmed(device.id),
                  ),
            ];
            final connection = computerConnection(host);
            final access = host.access;
            final rows = [
              if (current != null)
                ComputerRow(
                  key: const ValueKey('account-current-computer'),
                  name: context.computerName(current),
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
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (account.computerAt(current.address)
                          case final device?)
                        RenameComputerButton(account: account, device: device),
                      Icon(
                        Icons.chevron_right,
                        size: AppIconSize.small,
                        color: colors.textTertiary,
                      ),
                    ],
                  ),
                  onTap: () => context.push(ComputerDetailsScreen.path),
                ),
              for (final saved in others)
                ComputerRow(
                  name: context.computerName(saved),
                  tone: StatusTone.neutral,
                  state: saved.authorized ? s.paired : s.notPaired,
                  detail: saved.address,
                  trailing: account.computerAt(saved.address) != null
                      ? RenameComputerButton(
                          account: account,
                          device: account.computerAt(saved.address)!,
                        )
                      : null,
                  onTap: host.busy
                      ? null
                      : () => onConnect(saved.address, name: saved.name),
                ),
              for (final (device, revoked) in accountDevices)
                ComputerRow(
                  name: s.accountDeviceName(device),
                  icon: revoked
                      ? Icons.desktop_access_disabled_outlined
                      : Icons.laptop_mac_outlined,
                  tone: !revoked && device.online
                      ? StatusTone.completed
                      : StatusTone.neutral,
                  state: revoked
                      ? s.revoked
                      : device.online
                      ? s.online
                      : s.offline,
                  detail: displayTime(context, device.lastSeenAt),
                  trailing: revoked || onRevoke == null
                      ? null
                      : Builder(
                          builder: (anchor) => IconButton(
                            tooltip: device.renamable && onRename != null
                                ? s.moreOptions
                                : s.revoke,
                            icon: Icon(
                              Icons.more_horiz,
                              color: colors.textSecondary,
                            ),
                            onPressed: () async {
                              final canRename =
                                  device.renamable && onRename != null;
                              final revokeItem = LiquidGlassMenuItem(
                                value: _DeviceAction.revoke,
                                label: s.revoke,
                                icon: Icons.link_off,
                                sfSymbol: 'minus.circle',
                                destructive: true,
                              );
                              final choice =
                                  await showLiquidGlassMenu<_DeviceAction>(
                                    context: context,
                                    anchorContext: anchor,
                                    semanticLabel: s.accountDeviceName(device),
                                    width: 220,
                                    fitContent: true,
                                    items: [
                                      if (canRename) ...[
                                        LiquidGlassMenuItem(
                                          value: _DeviceAction.rename,
                                          label: s.rename,
                                          icon: Icons.edit_outlined,
                                          sfSymbol: 'pencil',
                                        ),
                                        LiquidGlassMenuItem(
                                          value: _DeviceAction.sectionRevoke,
                                          label: '',
                                          displayInline: true,
                                          children: [revokeItem],
                                        ),
                                      ] else
                                        revokeItem,
                                    ],
                                  );
                              switch (choice) {
                                case _DeviceAction.rename:
                                  onRename?.call(device);
                                case _DeviceAction.revoke:
                                  onRevoke?.call(device);
                                case _DeviceAction.sectionRevoke:
                                case null:
                              }
                            },
                          ),
                        ),
                  onTap: revoked || device.connectionUri == null || host.busy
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
                            label: s.connectNewComputer,
                            onTap: onConnectNew,
                          ),
                        ]
                      : rows,
                ),
                if (snapshot.hasError)
                  ErrorNotice(
                    snapshot.error!,
                    message: accountComputerDirectoryError(
                      context,
                      snapshot.error!,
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

/// Account security: the password, two-step verification, recovery codes and
/// deleting the account. Every change verifies the account again first.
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
    await perform(context, () => action(account));
  }

  Future<void> _changePassword(BuildContext context, WidgetRef ref) async {
    final s = context.strings;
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
    if (value == null || !context.mounted || !identity.valid) return;
    await _sensitive(context, ref, (repository) async {
      await repository.mutate('/v1/account/password', {
        'password': value['password'],
      });
      if (identity.valid) await repository.refresh();
    });
  }

  Future<void> _authenticator(
    BuildContext context,
    WidgetRef ref, {
    required bool disable,
  }) async {
    final s = context.strings;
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
        await repository.mutate('/v1/account/totp', {'action': 'disable'});
      } else {
        final setup = await repository.mutate('/v1/account/totp', {
          'action': 'setup',
        });
        if (!context.mounted || !identity.valid) return;
        final code = await showAppSheet<String>(
          context,
          title: s.enableTotp,
          builder: (_) => AccountIdentityGuard(
            identity: identity,
            dialog: true,
            child: _AuthenticatorSetupSheet(
              secret: '${setup['secret'] ?? ''}',
              link: _authenticatorLink(setup['uri']),
            ),
          ),
        );
        if (code == null || !identity.valid) return;
        await repository.mutate('/v1/account/totp', {
          'action': 'enable',
          'code': code,
        });
      }
      if (identity.valid) await repository.refresh();
    });
  }

  Future<void> _regenerate(BuildContext context, WidgetRef ref) async {
    final s = context.strings;
    if (!await confirmAction(
          context,
          s.regenerate,
          s.regenerateHint,
          destructive: true,
        ) ||
        !context.mounted) {
      return;
    }
    await _sensitive(context, ref, (repository) async {
      final result = await repository.mutate('/v1/account/recovery-codes');
      if (!context.mounted || !identity.valid) return;
      final codes = (result['recoveryCodes'] as List<Object?>)
          .cast<String>()
          .toList();
      await showRecoveryCodesSheet(
        context,
        codes: codes,
        message: s.recoveryHint,
        identity: identity,
      );
      codes.fillRange(0, codes.length, '');
      if (identity.valid) await repository.refresh();
    });
  }

  Future<void> _delete(BuildContext context, WidgetRef ref) async {
    final s = context.strings;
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
      await repository.deleteAccount();
      if (context.mounted) Navigator.pop(context);
    });
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final account = ref.watch(accountProvider), s = context.strings;
    final enabled =
        account.profile != null && !account.busy && !account.uncertain;
    final totpOn = account.profile?.totpEnabled == true;
    return Scaffold(
      appBar: appNavigationBar(
        context,
        title: s.security,
        subtitle: identity.valid ? account.profile?.username : null,
      ),
      body: AccountIdentityGuard(
        identity: identity,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(
            AppSpace.gutter,
            8,
            AppSpace.gutter,
            40,
          ),
          children: [
            if (account.busy)
              const DelayedSpinner(padding: EdgeInsets.symmetric(vertical: 8)),
            if (account.uncertain)
              ErrorNotice(
                'outcome_unconfirmed',
                retry: () => perform(context, account.refresh),
              ),
            _ProfileHeader(account: account),
            const SizedBox(height: AppSpace.section),
            AppGroup(
              header: s.password,
              separatorIndent: SettingsRow.textInset,
              children: [
                SettingsRow(
                  key: const ValueKey('security-password'),
                  icon: Icons.key_outlined,
                  label: s.changePassword,
                  onTap: enabled ? () => _changePassword(context, ref) : null,
                ),
              ],
            ),
            const SizedBox(height: AppSpace.section),
            AppGroup(
              // Wording of the group follows the existing copy until the two
              // names for two-step verification are unified.
              header: s.verification,
              separatorIndent: SettingsRow.textInset,
              children: totpOn
                  ? [
                      SettingsRow(
                        icon: Icons.phone_iphone,
                        label: s.authenticatorApp,
                        value: s.totpOn,
                      ),
                      SettingsRow(
                        key: const ValueKey('security-totp'),
                        icon: Icons.remove_moderator_outlined,
                        label: s.disableTotp,
                        chevron: false,
                        onTap: enabled
                            ? () => _authenticator(context, ref, disable: true)
                            : null,
                      ),
                    ]
                  : [
                      SettingsRow(
                        key: const ValueKey('security-totp'),
                        icon: Icons.phone_iphone,
                        label: s.enableTotp,
                        onTap: enabled
                            ? () => _authenticator(context, ref, disable: false)
                            : null,
                      ),
                    ],
            ),
            const SizedBox(height: AppSpace.section),
            AppGroup(
              header: s.recoveryCodes,
              footer: s.regenerateHint,
              separatorIndent: SettingsRow.textInset,
              children: [
                SettingsRow(
                  key: const ValueKey('security-recovery'),
                  icon: Icons.settings_backup_restore,
                  label: s.regenerate,
                  onTap: enabled ? () => _regenerate(context, ref) : null,
                ),
              ],
            ),
            const SizedBox(height: AppSpace.section),
            AppGroup(
              header: s.dangerZone,
              footer: s.deleteHint,
              separatorIndent: SettingsRow.textInset,
              children: [
                SettingsRow(
                  key: const ValueKey('security-delete'),
                  icon: Icons.delete_outline,
                  label: s.deleteAccount,
                  destructive: true,
                  onTap: enabled ? () => _delete(context, ref) : null,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Only an `otpauth:` link is handed to another app; anything else from the
/// account service is ignored.
Uri? _authenticatorLink(Object? value) {
  final link = value is String ? Uri.tryParse(value) : null;
  return link != null && link.scheme == 'otpauth' ? link : null;
}

/// Sets up an authenticator: the key to add, in groups of four with a copy
/// button, a button that opens the key in an authenticator on this phone
/// when there is a link, and the six-digit code the authenticator then
/// shows. Returns the code.
class _AuthenticatorSetupSheet extends StatefulWidget {
  const _AuthenticatorSetupSheet({required this.secret, this.link});
  final String secret;

  /// The `otpauth:` link that adds the key to an authenticator on this
  /// phone, when the account service gave one.
  final Uri? link;

  /// "K7QD4XNM…" as "K7QD 4XNM …".
  static String grouped(String value) => [
    for (var i = 0; i < value.length; i += 4)
      value.substring(i, math.min(i + 4, value.length)),
  ].join(' ');

  @override
  State<_AuthenticatorSetupSheet> createState() =>
      _AuthenticatorSetupSheetState();
}

class _AuthenticatorSetupSheetState extends State<_AuthenticatorSetupSheet> {
  final _code = TextEditingController();

  @override
  void dispose() {
    _code.clear();
    _code.dispose();
    super.dispose();
  }

  bool get _complete => RegExp(r'^\d{6}$').hasMatch(_code.text);

  void _submit() {
    if (_complete) Navigator.pop(context, _code.text);
  }

  Future<void> _openAuthenticator() async {
    final s = context.strings;
    var opened = false;
    try {
      opened = await launchUrl(
        widget.link!,
        mode: LaunchMode.externalApplication,
      );
    } on PlatformException {
      // No app handles the link; the key can still be copied by hand.
    }
    if (!opened && mounted) showAppToast(context, s.noAuthenticatorApp);
  }

  @override
  Widget build(BuildContext context) {
    final s = context.strings, colors = AppColors.of(context);
    return AppSheetPage(
      actions: [
        LiquidGlassAction(
          id: 'totp-cancel',
          label: s.cancel,
          onPressed: () => Navigator.pop(context),
        ),
        LiquidGlassAction(
          id: 'totp-confirm',
          label: s.confirm,
          onPressed: _complete ? _submit : null,
        ),
      ],
      children: [
        AppSheetHeader(icon: Icons.phone_iphone, title: s.enableTotp),
        const SizedBox(height: 14),
        Text(
          s.totpSecret,
          style: AppText.rowTitle.copyWith(
            fontWeight: FontWeight.w400,
            color: colors.textSecondary,
          ),
        ),
        const SizedBox(height: 16),
        Container(
          padding: const EdgeInsetsDirectional.fromSTEB(18, 14, 10, 14),
          decoration: BoxDecoration(
            color: colors.surface,
            borderRadius: BorderRadius.circular(AppRadius.lg),
          ),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      s.secretKey,
                      style: AppText.meta.copyWith(color: colors.textTertiary),
                    ),
                    const SizedBox(height: 6),
                    SelectableText(
                      _AuthenticatorSetupSheet.grouped(widget.secret),
                      key: const ValueKey('totp-secret'),
                      style: appMono.copyWith(
                        fontSize: 17,
                        fontWeight: FontWeight.w600,
                        height: 1.5,
                        color: colors.textPrimary,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              LiquidGlassButton.icon(
                key: const ValueKey('totp-copy'),
                icon: Icons.copy_outlined,
                sfSymbol: 'doc.on.doc',
                semanticLabel: s.copy,
                onPressed: () async {
                  await Clipboard.setData(ClipboardData(text: widget.secret));
                  if (context.mounted) showAppToast(context, s.copied);
                },
              ),
            ],
          ),
        ),
        if (widget.link != null) ...[
          const SizedBox(height: 12),
          AppSolidButton(
            key: const ValueKey('totp-open'),
            id: 'totp-open',
            icon: Icons.open_in_new,
            label: s.openInAuthenticator,
            onPressed: _openAuthenticator,
          ),
        ],
        const SizedBox(height: 20),
        FieldLabel(s.sixDigitCode),
        const SizedBox(height: 8),
        CodeField(
          controller: _code,
          length: 6,
          groupSize: 3,
          fieldKey: const ValueKey('totp-code'),
          semanticLabel: s.sixDigitCode,
          // The key is copied to the authenticator first; a keyboard would
          // cover it.
          autofocus: false,
          maxBoxHeight: 60,
          onChanged: (_) => setState(() {}),
          onSubmitted: (_) => _submit(),
        ),
        const SizedBox(height: 8),
      ],
    );
  }
}

/// Verifies the account again before a sensitive change: the password and,
/// when two-step verification is on, an authenticator code.
/// Returns the fields for `AccountRepository.reauthenticate`.
class _ReauthSheet extends StatefulWidget {
  const _ReauthSheet({required this.totpEnabled});
  final bool totpEnabled;

  @override
  State<_ReauthSheet> createState() => _ReauthSheetState();
}

class _ReauthSheetState extends State<_ReauthSheet> {
  final _form = GlobalKey<FormState>();
  final _password = TextEditingController(), _totp = TextEditingController();

  @override
  void dispose() {
    for (final controller in [_password, _totp]) {
      controller.clear();
      controller.dispose();
    }
    super.dispose();
  }

  void _submit() {
    if (!_form.currentState!.validate()) return;
    Navigator.pop(context, {
      'password': _password.text,
      if (widget.totpEnabled) 'totp': _totp.text,
    });
  }

  @override
  Widget build(BuildContext context) {
    final s = context.strings, colors = AppColors.of(context);
    return AppSheetPage(
      formKey: _form,
      actions: [
        LiquidGlassAction(
          id: 'reauth-cancel',
          label: s.cancel,
          onPressed: () => Navigator.pop(context),
        ),
        LiquidGlassAction(
          id: 'reauth-confirm',
          label: s.confirm,
          onPressed: _submit,
        ),
      ],
      children: [
        AppSheetHeader(icon: Icons.lock_person_outlined, title: s.reauth),
        const SizedBox(height: 14),
        Text(
          s.reauthenticationRequired,
          style: AppText.rowTitle.copyWith(
            fontWeight: FontWeight.w400,
            color: colors.textSecondary,
          ),
        ),
        const SizedBox(height: 18),
        AppTextField(
          fieldKey: const ValueKey('reauth-password'),
          controller: _password,
          label: s.password,
          secret: true,
          maxLength: 256,
          autofillHints: const [AutofillHints.password],
          validator: (value) =>
              value == null || value.isEmpty ? s.fieldRequired : null,
        ),
        if (widget.totpEnabled)
          AuthenticatorCodeField(keyPrefix: 'reauth', controller: _totp),
      ],
    );
  }
}

/// The account's signed-in sessions, or its recent activity grouped by day.
class AccountListScreen extends ConsumerStatefulWidget {
  const AccountListScreen({super.key, required this.sessions, this.identity});
  final bool sessions;
  final AccountIdentity? identity;
  @override
  ConsumerState<AccountListScreen> createState() => _AccountListScreenState();
}

class _AccountListScreenState extends ConsumerState<AccountListScreen> {
  late Future<List<Json>> _data;
  late AccountIdentity _identity;
  @override
  void initState() {
    super.initState();
    _identity = widget.identity ?? AccountIdentity(ref.read(accountProvider));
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

  Future<void> _refresh() async {
    setState(_load);
    try {
      await _data;
    } catch (_) {
      // The list shows the error.
    }
  }

  /// Revokes another session after confirming and verifying the account.
  /// This device's own session is not offered; signing out covers it.
  Future<void> _revoke(Json item, String label) async {
    final s = context.strings;
    if (!await confirmAction(
          context,
          label,
          s.sessionHint,
          destructive: true,
          confirmLabel: s.revoke,
        ) ||
        !mounted ||
        !_identity.valid) {
      return;
    }
    final repository = ref.read(accountProvider);
    if (!await verifyAccount(context, repository, identity: _identity) ||
        !mounted ||
        !_identity.valid) {
      return;
    }
    await perform(context, () async {
      await repository.mutate(
        '/v1/account/sessions/${Uri.encodeComponent(item['id'] as String)}',
        {},
        'DELETE',
      );
      if (mounted && _identity.valid) setState(_load);
    });
  }

  @override
  Widget build(BuildContext context) {
    final account = ref.watch(accountProvider), s = context.strings;
    return Scaffold(
      appBar: appNavigationBar(
        context,
        title: widget.sessions ? s.loginSessions : s.activity,
        subtitle: _identity.valid ? account.profile?.username : null,
      ),
      body: AccountIdentityGuard(
        identity: _identity,
        child: FutureBuilder<List<Json>>(
          future: _data,
          builder: (context, snapshot) {
            const padding = EdgeInsets.fromLTRB(
              AppSpace.gutter,
              8,
              AppSpace.gutter,
              40,
            );
            return PageRefresh(
              onRefresh: _refresh,
              initialLoading: !snapshot.hasData && !snapshot.hasError,
              builder: (context, loading) {
                final rows = snapshot.data;
                if (rows != null && rows.isEmpty) {
                  return LayoutBuilder(
                    builder: (context, constraints) => SingleChildScrollView(
                      physics: const AlwaysScrollableScrollPhysics(),
                      child: ConstrainedBox(
                        constraints: BoxConstraints(
                          minHeight: constraints.maxHeight,
                        ),
                        child: EmptyState(
                          icon: Icons.history,
                          message: s.empty,
                        ),
                      ),
                    ),
                  );
                }
                return ListView(
                  physics: const AlwaysScrollableScrollPhysics(),
                  padding: padding,
                  children: [
                    loading,
                    if (snapshot.hasError)
                      ErrorNotice(snapshot.error!, retry: _refresh)
                    else if (rows != null)
                      if (widget.sessions)
                        _sessions(context, account, rows)
                      else
                        ..._activity(context, rows),
                  ],
                );
              },
            );
          },
        ),
      ),
    );
  }

  Widget _sessions(
    BuildContext context,
    AccountRepository account,
    List<Json> items,
  ) {
    final s = context.strings, colors = AppColors.of(context);
    return AppGroup(
      separatorIndent: LoginSessionRow.textInset,
      children: [
        for (final item in items)
          Builder(
            builder: (context) {
              final label = s.sessionClient(item);
              final current = item['current'] == true;
              return LoginSessionRow(
                key: ValueKey('session-${item['id']}'),
                icon: switch (item['kind']) {
                  'web' => Icons.language,
                  'desktop' => Icons.desktop_windows_outlined,
                  'mobile' => Icons.phone_iphone,
                  _ => Icons.devices_other,
                },
                title: label,
                currentLabel: current ? s.current : null,
                lines: [
                  '${s.created} ${displayTime(context, item['createdAt'])}',
                  '${s.expires} ${displayTime(context, item['expiresAt'])}',
                ],
                action: current || item['id'] is! String
                    ? null
                    : TextButton(
                        key: ValueKey('session-revoke-${item['id']}'),
                        style: TextButton.styleFrom(
                          foregroundColor: colors.failed.main,
                          minimumSize: const Size(48, 48),
                        ),
                        onPressed: account.busy || account.uncertain
                            ? null
                            : () => _revoke(item, label),
                        child: Text(
                          s.revoke,
                          semanticsLabel: '${s.revoke} $label',
                        ),
                      ),
              );
            },
          ),
      ],
    );
  }

  List<Widget> _activity(BuildContext context, List<Json> items) {
    final s = context.strings;
    final l10n = MaterialLocalizations.of(context);
    final use24 = MediaQuery.alwaysUse24HourFormatOf(context);
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    // Events arrive newest first; keep that order within and across days.
    final days = <DateTime?, List<(Json, DateTime?)>>{};
    for (final item in items) {
      final time = _eventTime(item['at']);
      final day = time == null
          ? null
          : DateTime(time.year, time.month, time.day);
      (days[day] ??= []).add((item, time));
    }
    String header(DateTime? day) {
      if (day == null) return s.unknown;
      final ago = today.difference(day).inDays;
      if (ago == 0) return s.today;
      if (ago == 1) return s.yesterday;
      return day.year == now.year
          ? l10n.formatShortMonthDay(day)
          : l10n.formatShortDate(day);
    }

    return [
      for (final MapEntry(key: day, value: events) in days.entries) ...[
        AppGroup(
          header: header(day),
          separatorIndent: ActivityRow.textInset,
          children: [
            for (final (item, time) in events)
              ActivityRow(
                icon: _eventIcon(item['type']),
                title: s.accountEvent(item['type']),
                subtitle: item['deviceId'] is String
                    ? item['deviceId'] as String
                    : null,
                time: time == null
                    ? null
                    : l10n.formatTimeOfDay(
                        TimeOfDay.fromDateTime(time),
                        alwaysUse24HourFormat: use24,
                      ),
                warning: item['type'] == 'refresh_replay',
              ),
          ],
        ),
        const SizedBox(height: AppSpace.section),
      ],
    ];
  }

  static DateTime? _eventTime(Object? value) =>
      (value is num
              ? DateTime.fromMillisecondsSinceEpoch(value.toInt())
              : DateTime.tryParse(value?.toString() ?? ''))
          ?.toLocal();

  static IconData _eventIcon(Object? type) => switch (type) {
    'mobile_login' || 'login' || 'desktop_login' => Icons.login,
    'signup' => Icons.person_add_alt,
    'password_reset' || 'password_changed' => Icons.key_outlined,
    'reauthenticate' => Icons.lock_person_outlined,
    'refresh_replay' => Icons.gpp_maybe_outlined,
    'session_revoked' => Icons.logout,
    'device_registered' || 'device_claimed' => Icons.laptop_mac_outlined,
    'device_revoked' => Icons.desktop_access_disabled_outlined,
    'recovery_codes_changed' => Icons.settings_backup_restore,
    'totp_setup' || 'totp_enable' => Icons.verified_user_outlined,
    'totp_disable' => Icons.remove_moderator_outlined,
    'account_deleted' => Icons.delete_outline,
    'operator_update' => Icons.admin_panel_settings_outlined,
    _ => Icons.history,
  };
}
