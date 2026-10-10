import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import '../core/providers.dart';
import '../core/diagnostic_strings.dart';
import '../core/diagnostics_screen.dart';
import '../core/strings.dart';
import '../ui/common.dart';
import 'account_repository.dart';
import 'account_scope.dart';
import 'account_strings.dart';
import 'auth_screen.dart';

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
      padding: const EdgeInsets.fromLTRB(24, 12, 24, 120),
      children: [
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
            () => Navigator.push(
              context,
              MaterialPageRoute<void>(
                builder: (_) => SecurityScreen(identity: identity),
              ),
            ),
          ),
          _tile(
            context,
            Icons.devices,
            s('loginSessions'),
            () => Navigator.push(
              context,
              MaterialPageRoute<void>(
                builder: (_) => const AccountListScreen(sessions: true),
              ),
            ),
          ),
          _tile(
            context,
            Icons.history,
            s('activity'),
            () => Navigator.push(
              context,
              MaterialPageRoute<void>(
                builder: (_) => const AccountListScreen(sessions: false),
              ),
            ),
          ),
        ],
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
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(s('opaque')),
          value: preferences.reduceTransparency,
          onChanged: (value) => preferences.update(opaque: value),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(s('reduceMotion')),
          value: preferences.reduceMotion,
          onChanged: (value) => preferences.update(motion: value),
        ),
        DropdownButtonFormField<String>(
          initialValue: preferences.locale?.toLanguageTag() ?? 'system',
          decoration: InputDecoration(labelText: s('language')),
          items: [
            DropdownMenuItem(value: 'system', child: Text(s('system'))),
            const DropdownMenuItem(value: 'zh-Hans', child: Text('简体中文')),
            const DropdownMenuItem(value: 'zh-Hant', child: Text('繁體中文')),
            const DropdownMenuItem(value: 'en', child: Text('English')),
            const DropdownMenuItem(value: 'ja', child: Text('日本語')),
          ],
          onChanged: (value) {
            if (value != null) preferences.update(language: value);
          },
        ),
        const SizedBox(height: 24),
        _tile(
          context,
          Icons.monitor_heart_outlined,
          DiagnosticStrings.of(context)('diagnostics'),
          () => Navigator.push(
            context,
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
    contentPadding: const EdgeInsets.symmetric(horizontal: 8),
    leading: Icon(icon),
    title: Text(title),
    trailing: const Icon(Icons.chevron_right),
    onTap: onTap,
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
      appBar: LiquidGlassNavigationBar(
        title: s('security'),
        leading: [
          LiquidGlassAction(
            id: 'back',
            label: MaterialLocalizations.of(context).backButtonTooltip,
            icon: Icons.chevron_left,
            sfSymbol: 'chevron.left',
            onPressed: () => Navigator.pop(context),
          ),
        ],
      ),
      body: AccountIdentityGuard(
        identity: identity,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            if (account.busy) const LinearProgressIndicator(),
            if (account.uncertain)
              ErrorNotice(
                'outcome_unconfirmed',
                retry: () => perform(context, account.refresh),
              ),
            ListTile(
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
                        await showDialog<void>(
                          context: context,
                          barrierDismissible: false,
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
    child: AlertDialog(
      title: Text(context.strings('recoveryCodes')),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(context.strings('recoveryHint')),
            const SizedBox(height: 16),
            SelectableText(
              widget.codes.join('\n'),
              style: const TextStyle(fontFamily: 'monospace'),
            ),
            TextButton.icon(
              onPressed: () => Clipboard.setData(
                ClipboardData(text: widget.codes.join('\n')),
              ),
              icon: const Icon(Icons.copy),
              label: Text(context.strings('copy')),
            ),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              value: saved,
              onChanged: (value) => setState(() => saved = value ?? false),
              title: Text(context.strings('savedCodes')),
            ),
          ],
        ),
      ),
      actions: [
        FilledButton(
          onPressed: saved ? () => Navigator.pop(context) : null,
          child: Text(context.strings('continue')),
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
      appBar: LiquidGlassNavigationBar(
        title: context.strings(widget.sessions ? 'loginSessions' : 'activity'),
        leading: [
          LiquidGlassAction(
            id: 'back',
            label: MaterialLocalizations.of(context).backButtonTooltip,
            icon: Icons.chevron_left,
            sfSymbol: 'chevron.left',
            onPressed: () => Navigator.pop(context),
          ),
        ],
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
              return ErrorNotice(snapshot.error!, retry: () => setState(_load));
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
                    ? '${s('created')}: ${displayTime(item['createdAt'])}\n${s('expires')}: ${displayTime(item['expiresAt'])}'
                    : '${displayTime(item['at'])}${item['deviceId'] is String ? '\n${item['deviceId']}' : ''}';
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
