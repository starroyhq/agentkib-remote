import 'package:flutter/material.dart';

import '../core/strings.dart';
import 'app_theme.dart';
import 'tokens.dart';

/// Operations whose outcome is unknown. Hosts that check receipts
/// automatically use the passive card. The other form offers [onVerify].
class VerifyCard extends StatelessWidget {
  const VerifyCard({
    super.key,
    this.title,
    this.message,
    this.actionLabel,
    this.actionKey,
    required this.onVerify,
  }) : _showAction = true;

  const VerifyCard.passive({super.key, this.title, this.message})
    : actionLabel = null,
      actionKey = null,
      onVerify = null,
      _showAction = false;
  final String? title, message, actionLabel;
  final Key? actionKey;

  /// Checks the receipts, or performs an explicit non-replaying recovery
  /// action. Null while that is not possible, for example while another
  /// operation is in flight.
  final VoidCallback? onVerify;
  final bool _showAction;

  @override
  Widget build(BuildContext context) {
    final s = context.strings, colors = AppColors.of(context);
    final icon = SizedBox.square(
      dimension: 32,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: colors.verify.soft,
          shape: BoxShape.circle,
        ),
        child: Icon(Icons.help_outline, size: 18, color: colors.verify.main),
      ),
    );
    final texts = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title ?? s.pendingRequests,
          style: AppText.rowTitle.copyWith(color: colors.textPrimary),
        ),
        const SizedBox(height: 2),
        Text(
          message ?? s.pendingHint,
          style: AppText.meta.copyWith(
            height: 1.45,
            color: colors.textSecondary,
          ),
        ),
      ],
    );
    final button = _showAction
        ? OutlinedButton(
            key: actionKey,
            onPressed: onVerify,
            child: Text(actionLabel ?? s.reconcile),
          )
        : null;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: LayoutBuilder(
          builder: (context, constraints) {
            // The button moves below the text when it would squeeze it, or
            // when a longer explicit recovery label is shown.
            final stacked =
                constraints.maxWidth < 400 ||
                actionLabel != null ||
                MediaQuery.textScalerOf(context).scale(15) > 15 * 1.3;
            final top = Row(
              children: [
                icon,
                const SizedBox(width: 12),
                Expanded(child: texts),
                if (button != null && !stacked) ...[
                  const SizedBox(width: 12),
                  button,
                ],
              ],
            );
            if (!stacked || button == null) return top;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                top,
                const SizedBox(height: 10),
                Align(alignment: AlignmentDirectional.centerEnd, child: button),
              ],
            );
          },
        ),
      ),
    );
  }
}
