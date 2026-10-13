import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import '../core/strings.dart';
import '../ui/common.dart';
import '../ui/sheets.dart';
import 'account_repository.dart';

/// A UI interaction belongs to a sign-in generation, including when the same
/// account signs out and back in while a dialog is still open.
class AccountIdentity {
  AccountIdentity(this.repository)
    : generation = repository.identityGeneration,
      accountId = repository.profile?.id;
  final AccountRepository repository;
  final int generation;
  final String? accountId;
  bool get valid =>
      accountId != null &&
      repository.identityGeneration == generation &&
      repository.profile?.id == accountId;
  void check() {
    if (!valid) throw const AccountException('identity_changed');
  }
}

class AccountIdentityGuard extends StatelessWidget {
  const AccountIdentityGuard({
    super.key,
    required this.identity,
    required this.child,
    this.dialog = false,
  });
  final AccountIdentity identity;
  final Widget child;
  final bool dialog;
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: identity.repository,
    builder: (context, _) {
      if (identity.valid) return child;
      final message = context.strings('authentication_required');
      return dialog
          ? AppSheetPage(
              actions: [
                LiquidGlassAction(
                  id: 'identity-close',
                  label: context.strings('close'),
                  onPressed: () => Navigator.pop(context),
                ),
              ],
              children: [Text(message)],
            )
          : EmptyState(icon: Icons.lock_outline, message: message);
    },
  );
}

Future<Map<String, String>?> accountInputDialog(
  BuildContext context,
  AccountIdentity identity,
  String title,
  List<InputField> fields, {
  String? message,
}) async {
  if (!identity.valid) return null;
  return showAppSheet<Map<String, String>>(
    context,
    title: title,
    builder: (_) => AccountIdentityGuard(
      identity: identity,
      dialog: true,
      child: InputSheet(title: title, fields: fields, message: message),
    ),
  );
}
