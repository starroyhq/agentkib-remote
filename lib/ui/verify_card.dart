import 'package:flutter/material.dart';

import '../core/strings.dart';
import 'app_theme.dart';
import 'tokens.dart';

/// Operations whose outcome is unknown. Nothing is sent again until the
/// person checks the receipts with [onVerify]. The texts default to the
/// generic pending-operation notice.
class VerifyCard extends StatelessWidget {
  const VerifyCard({
    super.key,
    this.title,
    this.message,
    required this.onVerify,
  });
  final String? title, message;

  /// Checks the receipts. Null while that is not possible, for example while
  /// another operation is in flight.
  final VoidCallback? onVerify;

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
          title ?? s('pendingRequests'),
          style: AppText.rowTitle.copyWith(color: colors.textPrimary),
        ),
        const SizedBox(height: 2),
        Text(
          message ?? s('pendingHint'),
          style: AppText.meta.copyWith(
            height: 1.45,
            color: colors.textSecondary,
          ),
        ),
      ],
    );
    final button = OutlinedButton(
      onPressed: onVerify,
      child: Text(s('reconcile')),
    );
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: LayoutBuilder(
          builder: (context, constraints) {
            // The button moves below the text when it would squeeze it.
            final stacked =
                constraints.maxWidth < 300 ||
                MediaQuery.textScalerOf(context).scale(15) > 15 * 1.3;
            final top = Row(
              children: [
                icon,
                const SizedBox(width: 12),
                Expanded(child: texts),
                if (!stacked) ...[const SizedBox(width: 12), button],
              ],
            );
            if (!stacked) return top;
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
