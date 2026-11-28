import 'package:flutter/material.dart';

import '../core/strings.dart';
import '../hosts/host_repository.dart';
import '../ui/common.dart';
import '../ui/toast.dart';
import 'account_repository.dart';
import 'account_strings.dart';
import 'account_scope.dart';

/// Account labels are a display overlay; paired hosts and their local names
/// remain independent of signing in or renaming a cloud device.
class AccountComputerNames extends InheritedNotifier<AccountRepository> {
  const AccountComputerNames({
    super.key,
    required AccountRepository account,
    required super.child,
  }) : super(notifier: account);

  static AccountRepository? of(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<AccountComputerNames>()
      ?.notifier;
}

extension ComputerNameContext on BuildContext {
  String computerName(SavedHost computer) =>
      AccountComputerNames.of(this)?.computerAt(computer.address)?.name ??
      computer.name;
}

/// Asks for a new name for an account computer and saves it. Returns
/// whether the account service took a new name.
Future<bool> renameAccountDevice(
  BuildContext context,
  AccountRepository repository,
  AccountDevice device, {
  AccountIdentity? identity,
}) async {
  final scope = identity ?? AccountIdentity(repository);
  if (!scope.valid ||
      !device.renamable ||
      repository.busy ||
      repository.uncertain) {
    return false;
  }
  final s = context.strings;
  final fields = await accountInputDialog(context, scope, s.renameComputer, [
    InputField(
      'name',
      s.computerName,
      required: true,
      initial: device.name ?? '',
      maxLength: AccountDevice.maxNameLength,
    ),
  ], message: s.computerNameHint);
  if (fields == null || !context.mounted || !scope.valid) return false;
  final name = fields['name']!.trim();
  if (name == device.name) return false;
  final renamed = await perform(
    context,
    () => repository.renameDevice(device.id, name),
    errorMessage: (e) =>
        e is AccountException && e.uncertain ? null : s.errorText(e),
  );
  if (renamed == null || !scope.valid) return false;
  if (context.mounted) {
    showAppToast(context, s.computerRenamed(s.accountDeviceName(renamed)));
  }
  return true;
}

class RenameComputerButton extends StatelessWidget {
  const RenameComputerButton({
    super.key,
    required this.account,
    required this.device,
  });
  final AccountRepository account;
  final AccountDevice device;

  @override
  Widget build(BuildContext context) => !device.renamable || device.revoked
      ? const SizedBox.shrink()
      : IconButton(
          key: ValueKey('rename-computer-${device.id}'),
          tooltip: context.strings.renameComputer,
          icon: const Icon(Icons.edit_outlined),
          onPressed: account.busy || account.uncertain
              ? null
              : () => renameAccountDevice(context, account, device),
        );
}
