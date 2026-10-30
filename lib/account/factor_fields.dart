import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';

import '../core/strings.dart';
import '../ui/form_fields.dart';

/// The second factor of a sign-in or an identity check.
enum SecondFactor { authenticator, recovery }

/// "Two-step verification": the choice of an authenticator code or a
/// recovery code beside its label, or below it when large text leaves no
/// room, then the field for the chosen one. Both codes stay in their
/// controllers; the parent clears the other one when the choice changes.
class SecondFactorFields extends StatelessWidget {
  const SecondFactorFields({
    super.key,
    required this.factor,
    required this.onFactorChanged,
    required this.totp,
    required this.recovery,
    this.enabled = true,
    this.keyPrefix = 'auth',
    this.recoveryError,
    this.onRecoveryChanged,
  });
  final SecondFactor factor;
  final ValueChanged<SecondFactor> onFactorChanged;
  final TextEditingController totp, recovery;
  final bool enabled;

  /// Prefixes the keys of the choice and the fields, such as `auth-totp`.
  final String keyPrefix;
  final String? recoveryError;
  final ValueChanged<String>? onRecoveryChanged;

  @override
  Widget build(BuildContext context) {
    final s = context.strings;
    final segments = LiquidGlassSegmentedControl<SecondFactor>(
      key: ValueKey('$keyPrefix-factor'),
      segments: [
        for (final value in SecondFactor.values)
          LiquidGlassSegment(
            value: value,
            label: switch (value) {
              SecondFactor.authenticator => s.authenticator,
              SecondFactor.recovery => s.recovery,
            },
          ),
      ],
      selected: factor,
      onChanged: (value) {
        if (enabled && value != factor) onFactorChanged(value);
      },
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        LayoutBuilder(
          builder: (context, constraints) {
            final label = FieldLabel(s.verification);
            if (constraints.maxWidth < 320 ||
                MediaQuery.textScalerOf(context).scale(1) > 1.3) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [label, const SizedBox(height: 8), segments],
              );
            }
            return Row(
              children: [
                Expanded(child: label),
                const SizedBox(width: 12),
                SizedBox(width: constraints.maxWidth * .58, child: segments),
              ],
            );
          },
        ),
        const SizedBox(height: 10),
        if (factor == SecondFactor.authenticator)
          AppTextField(
            fieldKey: ValueKey('$keyPrefix-totp'),
            controller: totp,
            semanticLabel: s.authenticator,
            hint: s.sixDigitCode,
            enabled: enabled,
            keyboardType: TextInputType.number,
            autofillHints: const [AutofillHints.oneTimeCode],
            maxLength: 6,
            trailingIcon: Icons.key_outlined,
            helper: s.verificationHint,
            validator: (value) =>
                value == null ||
                    value.isEmpty ||
                    RegExp(r'^\d{6}$').hasMatch(value)
                ? null
                : s.totpError,
          )
        else
          AppTextField(
            fieldKey: ValueKey('$keyPrefix-recovery'),
            controller: recovery,
            semanticLabel: s.recovery,
            enabled: enabled,
            secret: true,
            mono: true,
            maxLength: 128,
            helper: s.verificationHint,
            errorText: recoveryError,
            onChanged: onRecoveryChanged,
          ),
      ],
    );
  }
}
