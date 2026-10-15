import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:go_router/go_router.dart';
import '../core/providers.dart';
import '../hosts/computers_screen.dart';
import '../hosts/host_repository.dart';
import '../core/diagnostic_strings.dart';
import '../core/diagnostics_screen.dart';
import '../core/strings.dart';
import '../ui/chrome.dart';
import '../ui/common.dart';
import '../ui/pickers.dart';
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
  final fields = await accountInputDialog(context, scope, s('reauth'), [
    InputField(
      'password',
      s('password'),
      secret: true,
      required: true,
      maxLength: 256,
    ),
    InputField('totp', s('totp'), numeric: true, maxLength: 6),
    InputField('recoveryCode', s('recoveryCode'), secret: true, maxLength: 128),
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

class AccountScreen extends ConsumerWidget {
  const AccountScreen({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final account = ref.watch(accountProvider),
        preferences = ref.watch(preferencesProvider),
        s = context.strings;
    final identity = AccountIdentity(account);
    return ListView(
      padding: const EdgeInsets.fromLTRB(
        AppSpace.gutter,
        0,
        AppSpace.gutter,
        120,
      ),
      children: [
        AppLargeTitle(
          s('account'),
          padding: const EdgeInsets.only(top: 12, bottom: 8),
        ),
        if (account.busy) const LinearProgressIndicator(),
        if (account.error != null)
          ErrorNotice(
            account.error!,
            retry: account.profile == null
                ? null
                : () => perform(context, account.refresh),
          ),
        if (preferences.error != null) ErrorNotice(preferences.error!),
        if (account.uncertain)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Text(s('uncertain')),
            ),
          ),
        if (account.profile == null)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Icon(Icons.account_circle_outlined, size: 42),
                const SizedBox(height: 16),
                Text(
                  'AgentKib',
                  style: Theme.of(context).textTheme.headlineSmall,
                ),
                const SizedBox(height: 8),
                Text(s('loginHint')),
                const SizedBox(height: 20),
                LiquidGlassButton(
                  prominent: true,
                  loading: account.busy,
                  onPressed: account.busy
                      ? null
                      : () => openAccountAuthentication(context),
                  icon: Icons.login,
                  sfSymbol: 'person.crop.circle',
                  label: s('login'),
                ),
              ],
            ),
          )
        else ...[
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const CircleAvatar(child: Icon(Icons.person_outline)),
            title: Text(account.profile!.username),
            subtitle: Text(
              '${s('computers')} ${account.profile!.deviceCount} / ${account.profile!.deviceLimit}',
            ),
          ),
          const SizedBox(height: 20),
          _tile(
            context,
            Icons.shield_outlined,
            s('security'),
            () => Navigator.of(context, rootNavigator: true).push(
              MaterialPageRoute<void>(
                builder: (_) => SecurityScreen(identity: identity),
              ),
            ),
          ),
          _tile(
            context,
            Icons.devices,
            s('loginSessions'),
            () => Navigator.of(context, rootNavigator: true).push(
              MaterialPageRoute<void>(
                builder: (_) => const AccountListScreen(sessions: true),
              ),
            ),
          ),
          _tile(
            context,
            Icons.history,
            s('activity'),
            () => Navigator.of(context, rootNavigator: true).push(
              MaterialPageRoute<void>(
                builder: (_) => const AccountListScreen(sessions: false),
              ),
            ),
          ),
        ],
        ListTile(
          key: const ValueKey('account-computers'),
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.laptop_mac_outlined),
          title: Text(s('computers')),
          subtitle: ref.watch(hostProvider).current == null
              ? null
              : Text(ref.watch(hostProvider).current!.name),
          trailing: const Icon(Icons.chevron_right, size: AppIconSize.small),
          onTap: () => context.push(ComputersScreen.path),
        ),
        const SizedBox(height: 24),
        Text(s('appearance'), style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 12),
        LiquidGlassSegmentedControl<ThemeMode>(
          segments: [
            for (final mode in ThemeMode.values)
              LiquidGlassSegment(value: mode, label: s(mode.name)),
          ],
          selected: preferences.theme,
          onChanged: (value) => preferences.update(theme: value),
        ),
        _SwitchRow(
          label: s('opaque'),
          value: preferences.reduceTransparency,
          onChanged: (value) => preferences.update(opaque: value),
        ),
        _SwitchRow(
          label: s('reduceMotion'),
          value: preferences.reduceMotion,
          onChanged: (value) => preferences.update(motion: value),
        ),
        const SizedBox(height: 12),
        AppPickerField<String>(
          label: s('language'),
          value: preferences.locale?.toLanguageTag() ?? 'system',
          choices: {
            'system': s('system'),
            'zh-Hans': '简体中文',
            'zh-Hant': '繁體中文',
            'en': 'English',
            'ja': '日本語',
          },
          onChanged: (value) => preferences.update(language: value),
        ),
        const SizedBox(height: 24),
        _tile(
          context,
          Icons.monitor_heart_outlined,
          DiagnosticStrings.of(context)('diagnostics'),
          () => Navigator.of(context, rootNavigator: true).push(
            MaterialPageRoute<void>(builder: (_) => const DiagnosticsScreen()),
          ),
        ),
        if (account.profile != null) ...[
          const SizedBox(height: 32),
          OutlinedButton.icon(
            onPressed: account.busy
                ? null
                : () async {
                    if (await confirmAction(
                          context,
                          s('logout'),
                          s('logoutHint'),
                        ) &&
                        context.mounted &&
                        identity.valid) {
                      await perform(context, account.logout);
                    }
                  },
            icon: const Icon(Icons.logout),
            label: Text(s('logout')),
          ),
        ],
      ],
    );
  }

  Widget _tile(
    BuildContext context,
    IconData icon,
    String title,
    VoidCallback onTap,
  ) => ListTile(
    contentPadding: EdgeInsets.zero,
    leading: Icon(icon),
    title: Text(title),
    trailing: const Icon(Icons.chevron_right, size: AppIconSize.small),
    onTap: onTap,
  );
}

/// A settings row with a glass switch at its trailing edge.
class _SwitchRow extends StatelessWidget {
  const _SwitchRow({
    required this.label,
    required this.value,
    required this.onChanged,
  });
  final String label;
  final bool value;
  final ValueChanged<bool> onChanged;
  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: const BoxConstraints(minHeight: 56),
    child: Row(
      children: [
        Expanded(
          child: Text(label, style: Theme.of(context).textTheme.bodyLarge),
        ),
        LiquidGlassSwitch(
          value: value,
          onChanged: onChanged,
          semanticLabel: label,
        ),
      ],
    ),
  );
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
      appBar: appNavigationBar(context, title: s('security')),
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
              title: Text(s('changePassword')),
              onTap: !enabled
                  ? null
                  : () async {
                      final value = await accountInputDialog(
                        context,
                        identity,
                        s('changePassword'),
                        [
                          InputField(
                            'password',
                            s('newPassword'),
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
                s(
                  account.profile?.totpEnabled == true
                      ? 'disableTotp'
                      : 'enableTotp',
                ),
              ),
              onTap: !enabled
                  ? null
                  : () async {
                      final disable = account.profile!.totpEnabled;
                      if (disable &&
                          !await confirmAction(
                            context,
                            s('disableTotp'),
                            s('reauth'),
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
                            s('enableTotp'),
                            [
                              InputField(
                                'code',
                                s('code'),
                                required: true,
                                numeric: true,
                                maxLength: 6,
                              ),
                            ],
                            message: '${s('totpSecret')}\n\n${setup['secret']}',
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
              title: Text(s('regenerate')),
              onTap: !enabled
                  ? null
                  : () async {
                      if (!await confirmAction(
                            context,
                            s('regenerate'),
                            s('recoveryHint'),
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
                          title: s('recoveryCodes'),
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
              title: Text(s('deleteAccount')),
              onTap: !enabled
                  ? null
                  : () async {
                      if (!await confirmAction(
                            context,
                            s('deleteAccount'),
                            s('deleteHint'),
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
      title: context.strings('recoveryCodes'),
      actions: [
        LiquidGlassAction(
          id: 'recovery-continue',
          label: context.strings('continue'),
          onPressed: saved ? () => Navigator.pop(context) : null,
        ),
      ],
      children: [
        Text(context.strings('recoveryHint')),
        const SizedBox(height: 16),
        SelectableText(widget.codes.join('\n'), style: appMono),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: TextButton.icon(
            onPressed: () =>
                Clipboard.setData(ClipboardData(text: widget.codes.join('\n'))),
            icon: const Icon(Icons.copy),
            label: Text(context.strings('copy')),
          ),
        ),
        CheckboxListTile(
          contentPadding: EdgeInsets.zero,
          value: saved,
          onChanged: (value) => setState(() => saved = value ?? false),
          title: Text(context.strings('savedCodes')),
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
    final account = ref.watch(accountProvider), s = AccountStrings.of(context);
    return Scaffold(
      appBar: appNavigationBar(
        context,
        title: context.strings(widget.sessions ? 'loginSessions' : 'activity'),
        actions: [
          LiquidGlassAction(
            id: 'refresh',
            label: s('refresh'),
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
                message: context.strings('empty'),
              );
            }
            return ListView.builder(
              itemCount: snapshot.data!.length,
              itemBuilder: (context, index) {
                final item = snapshot.data![index];
                final label = widget.sessions
                    ? '${s.session(item)}${item['current'] == true ? ' · ${context.strings('current')}' : ''}'
                    : s.event(item['type']);
                final detail = widget.sessions
                    ? '${s('created')}: ${displayTime(context, item['createdAt'])}\n${s('expires')}: ${displayTime(context, item['expiresAt'])}'
                    : '${displayTime(context, item['at'])}${item['deviceId'] is String ? '\n${item['deviceId']}' : ''}';
                return ListTile(
                  title: Text(label),
                  subtitle: Text(detail),
                  trailing: widget.sessions
                      ? IconButton(
                          tooltip: context.strings('revoke'),
                          icon: const Icon(Icons.logout),
                          onPressed:
                              account.busy ||
                                  account.uncertain ||
                                  item['id'] is! String
                              ? null
                              : () async {
                                  if (!await confirmAction(
                                        context,
                                        context.strings('revoke'),
                                        '$label\n\n${s('sessionHint')}',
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
