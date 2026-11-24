import 'package:flutter/material.dart';

import 'app_theme.dart';
import 'tokens.dart';

/// One message waiting in a conversation's queue: its place, the text, its
/// status or why it cannot be edited, and edit, move-up and remove buttons.
/// A null callback disables its button.
class QueueItemRow extends StatelessWidget {
  const QueueItemRow({
    super.key,
    required this.position,
    required this.text,
    required this.editLabel,
    required this.moveUpLabel,
    required this.removeLabel,
    this.steerLabel,
    this.status,
    this.attachmentNote,
    this.onSteer,
    this.onEdit,
    this.onMoveUp,
    this.onRemove,
  });
  final int position;
  final String text, editLabel, moveUpLabel, removeLabel;
  final String? status;

  /// Labels the button that moves the message into the running turn. Only
  /// agents that can do that pass it; others show no such button.
  final String? steerLabel;

  /// Shown instead of [status] for an item with attachments, whose text
  /// cannot be edited.
  final String? attachmentNote;
  final VoidCallback? onSteer, onEdit, onMoveUp, onRemove;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    Widget action(
      String key,
      IconData icon,
      String label,
      VoidCallback? onPressed, {
      bool destructive = false,
    }) => IconButton(
      key: ValueKey('$key-$position'),
      tooltip: label,
      onPressed: onPressed,
      color: destructive ? colors.failed.main : colors.textPrimary,
      disabledColor: colors.textTertiary.withValues(alpha: .6),
      icon: Icon(icon, size: AppIconSize.small),
    );
    final actions = <Widget>[
      if (steerLabel != null)
        action(
          'queue-steer',
          Icons.subdirectory_arrow_right,
          steerLabel!,
          onSteer,
        ),
      action('queue-edit', Icons.edit_outlined, editLabel, onEdit),
      action('queue-up', Icons.arrow_upward, moveUpLabel, onMoveUp),
      action(
        'queue-remove',
        Icons.delete_outline,
        removeLabel,
        onRemove,
        destructive: true,
      ),
    ];
    return Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(14, 10, 4, 10),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final inline = constraints.maxWidth >= 156 + actions.length * 48;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  ExcludeSemantics(
                    child: Container(
                      width: 26,
                      height: 26,
                      margin: const EdgeInsets.only(top: 2),
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: colors.surface2,
                        shape: BoxShape.circle,
                      ),
                      child: Text(
                        '$position',
                        style: AppText.meta.copyWith(
                          fontWeight: FontWeight.w600,
                          color: colors.textSecondary,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: MergeSemantics(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            text,
                            style: AppText.rowTitle.copyWith(
                              fontSize: 16,
                              fontWeight: FontWeight.w400,
                              color: colors.textPrimary,
                            ),
                          ),
                          if (attachmentNote != null || status != null)
                            Padding(
                              padding: const EdgeInsets.only(top: 4),
                              child: Row(
                                children: [
                                  if (attachmentNote != null) ...[
                                    Icon(
                                      Icons.attach_file,
                                      size: AppIconSize.tiny,
                                      color: colors.textSecondary,
                                    ),
                                    const SizedBox(width: 4),
                                  ],
                                  Flexible(
                                    child: Text(
                                      attachmentNote ?? status!,
                                      style: AppText.rowSubtitle.copyWith(
                                        color: colors.textSecondary,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                  if (inline) ...actions,
                ],
              ),
              if (!inline)
                Wrap(alignment: WrapAlignment.end, children: actions),
            ],
          );
        },
      ),
    );
  }
}
