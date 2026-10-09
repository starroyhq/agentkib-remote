import 'package:flutter/material.dart';
import '../core/strings.dart';
import '../ui/common.dart';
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
          ? AlertDialog(
              content: Text(message),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: Text(context.strings('close')),
                ),
              ],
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
  return showDialog<Map<String, String>>(
    context: context,
    builder: (_) => AccountIdentityGuard(
      identity: identity,
      dialog: true,
      child: _AccountInputDialog(
        title: title,
        fields: fields,
        message: message,
      ),
    ),
  );
}

class _AccountInputDialog extends StatefulWidget {
  const _AccountInputDialog({
    required this.title,
    required this.fields,
    this.message,
  });
  final String title;
  final List<InputField> fields;
  final String? message;
  @override
  State<_AccountInputDialog> createState() => _AccountInputDialogState();
}

class _AccountInputDialogState extends State<_AccountInputDialog> {
  final form = GlobalKey<FormState>();
  late final controllers = {
    for (final field in widget.fields)
      field.key: TextEditingController(text: field.initial),
  };
  @override
  void dispose() {
    for (final c in controllers.values) {
      c.clear();
      c.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.title),
    content: SingleChildScrollView(
      child: Form(
        key: form,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (widget.message != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 16),
                child: SelectableText(widget.message!),
              ),
            for (final field in widget.fields)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: TextFormField(
                  controller: controllers[field.key],
                  decoration: InputDecoration(labelText: field.label),
                  obscureText: field.secret,
                  autocorrect: !field.secret,
                  enableSuggestions: !field.secret,
                  keyboardType: field.numeric
                      ? TextInputType.number
                      : TextInputType.text,
                  maxLength: field.maxLength,
                  validator: (value) =>
                      field.required && (value?.trim().isEmpty ?? true)
                      ? field.label
                      : null,
                ),
              ),
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(context.strings('cancel')),
      ),
      FilledButton(
        onPressed: () {
          if (form.currentState!.validate()) {
            Navigator.pop(context, {
              for (final item in controllers.entries) item.key: item.value.text,
            });
          }
        },
        child: Text(context.strings('confirm')),
      ),
    ],
  );
}
