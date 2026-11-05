import 'package:flutter/material.dart';

import '../core/strings.dart';
import '../ui/form_fields.dart';

/// TOTP is requested only after password verification, or when the signed-in
/// account is already known to have an authenticator. Recovery resets passwords.
class AuthenticatorCodeField extends StatelessWidget {
  const AuthenticatorCodeField({
    super.key,
    required this.controller,
    this.enabled = true,
    this.keyPrefix = 'auth',
    this.autofocus = false,
    this.errorText,
    this.onChanged,
  });
  final TextEditingController controller;
  final bool enabled, autofocus;
  final String keyPrefix;
  final String? errorText;
  final ValueChanged<String>? onChanged;

  @override
  Widget build(BuildContext context) {
    final s = context.strings;
    return AppTextField(
      fieldKey: ValueKey('$keyPrefix-totp'),
      controller: controller,
      label: s.authenticator,
      hint: s.sixDigitCode,
      enabled: enabled,
      autofocus: autofocus,
      keyboardType: TextInputType.number,
      textInputAction: TextInputAction.done,
      autofillHints: const [AutofillHints.oneTimeCode],
      maxLength: 6,
      trailingIcon: Icons.key_outlined,
      helper: s.verificationHint,
      errorText: errorText,
      onChanged: onChanged,
      validator: (value) =>
          RegExp(r'^\d{6}$').hasMatch(value ?? '') ? null : s.totpError,
    );
  }
}
