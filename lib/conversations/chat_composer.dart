import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';

import '../core/strings.dart';
import '../files/files_screen.dart' show formatBytes;
import '../ui/app_theme.dart';
import '../ui/tokens.dart';

/// One item waiting to go with the next message: an uploaded file, a
/// history reference or a workspace resource.
class ComposerAttachment {
  const ComposerAttachment({
    required this.label,
    required this.icon,
    this.detail,
    this.onRemove,
  });
  final String label;
  final IconData icon;
  final String? detail;
  final VoidCallback? onRemove;
}

/// The floating composer of a conversation: the attachments as cards, the
/// message field (up to six lines, then it scrolls), and a row with the
/// "+" menu, the model capsule and one button at the end that sends or stops.
/// The page decides what the buttons do; the composer reports the button so
/// menus can anchor to it.
class ChatComposer extends StatelessWidget {
  const ChatComposer({
    super.key,
    required this.text,
    required this.hint,
    required this.enabled,
    required this.attachments,
    required this.onChanged,
    this.onAdd,
    this.model,
    this.onModel,
    this.onStop,
    this.showStop = false,
    this.onSend,
    this.onSendLongPress,
    this.busy = false,
  });

  final TextEditingController text;
  final String hint;

  /// Whether the field takes input. A disabled field keeps its draft.
  final bool enabled;
  final List<ComposerAttachment> attachments;
  final ValueChanged<String> onChanged;

  /// Opens the "+" menu next to the given button; null hides the button.
  final ValueChanged<BuildContext>? onAdd;

  /// The model and effort of the conversation, null when it has none.
  final String? model;
  final VoidCallback? onModel;
  final VoidCallback? onStop;

  /// Shows stop in the place of send: the agent is running and there is
  /// nothing to send. [onStop] null shows it disabled, for a run this device
  /// cannot stop.
  final bool showStop;

  /// Sends, or, while the agent is running, sends the way the preferences
  /// choose; null disables the button.
  final ValueChanged<BuildContext>? onSend;

  /// Offers every way to send while the agent is running.
  final ValueChanged<BuildContext>? onSendLongPress;

  /// A send or stop is under way: the button shows progress and cannot be
  /// pressed until it ends.
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final s = context.strings, colors = AppColors.of(context);
    return LiquidGlassSurface(
      radius: AppRadius.xl,
      padding: const EdgeInsets.all(8),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (attachments.isNotEmpty)
            SizedBox(
              height: 64,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.fromLTRB(4, 0, 4, 6),
                itemCount: attachments.length,
                separatorBuilder: (_, _) => const SizedBox(width: 8),
                itemBuilder: (context, index) =>
                    _AttachmentCard(attachments[index]),
              ),
            ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: TextField(
              controller: text,
              style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                fontSize: kChatFontSize,
                height: 1.4,
              ),
              minLines: 1,
              maxLines: 6,
              maxLength: 16000,
              enabled: enabled,
              textInputAction: TextInputAction.newline,
              decoration: InputDecoration(
                hintText: hint,
                counterText: '',
                filled: false,
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                disabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
              ),
              onChanged: onChanged,
            ),
          ),
          Row(
            children: [
              if (onAdd != null)
                // A one-action group rather than an icon button: the native
                // group names the button by its action ID for UI tests;
                // glass 0.5.0 icon buttons use their symbol name instead.
                Builder(
                  builder: (anchor) => LiquidGlassButtonGroup(
                    key: const ValueKey('composer-actions'),
                    actions: [
                      LiquidGlassAction(
                        id: 'composer-attach',
                        label: s.attach,
                        icon: Icons.add,
                        sfSymbol: 'plus',
                        onPressed: enabled ? () => onAdd!(anchor) : null,
                      ),
                    ],
                  ),
                ),
              // The capsule may use all the free width and shrinks to its
              // label; stop and send keep their place at the end.
              if (model != null) ...[
                const SizedBox(width: 8),
                Expanded(
                  child: Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: _ModelCapsule(
                      label: model!,
                      onPressed: enabled ? onModel : null,
                    ),
                  ),
                ),
              ] else
                const Spacer(),
              const SizedBox(width: 8),
              if (showStop)
                Tooltip(
                  message: s.stop,
                  child: LiquidGlassButton(
                    key: const ValueKey('composer-stop'),
                    id: 'composer-stop',
                    semanticLabel: s.stop,
                    sfSymbol: 'stop.fill',
                    icon: Icons.stop,
                    loading: busy,
                    onPressed: onStop,
                  ),
                )
              else
                Builder(
                  builder: (anchor) => Tooltip(
                    message: s.send,
                    // A long press on send is an action, so it never shows the tooltip.
                    triggerMode: onSendLongPress == null
                        ? null
                        : TooltipTriggerMode.manual,
                    child: LiquidGlassButton(
                      key: const ValueKey('composer-send'),
                      id: 'composer-send',
                      semanticLabel: s.send,
                      sfSymbol: 'arrow.up',
                      prominent: onSend != null || busy,
                      loading: busy,
                      icon: Icons.arrow_upward,
                      onPressed: onSend == null ? null : () => onSend!(anchor),
                      onLongPress: onSendLongPress == null
                          ? null
                          : () => onSendLongPress!(anchor),
                    ),
                  ),
                ),
            ],
          ),
          if (!enabled && text.text.isNotEmpty)
            Semantics(
              liveRegion: true,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 4),
                child: Text(
                  s.draftKept,
                  style: AppText.meta.copyWith(color: colors.textTertiary),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// The current model and effort; opens the conversation settings.
class _ModelCapsule extends StatelessWidget {
  const _ModelCapsule({required this.label, this.onPressed});
  final String label;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final color = onPressed == null ? colors.textTertiary : colors.textPrimary;
    return Material(
      color: colors.surface2,
      shape: const StadiumBorder(),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        key: const ValueKey('composer-model'),
        onTap: onPressed,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppText.rowSubtitle.copyWith(
                      fontSize: 15,
                      color: color,
                    ),
                  ),
                ),
                const SizedBox(width: 4),
                Icon(Icons.expand_more, size: AppIconSize.tiny, color: color),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _AttachmentCard extends StatelessWidget {
  const _AttachmentCard(this.item);
  final ComposerAttachment item;

  @override
  Widget build(BuildContext context) {
    final s = context.strings, colors = AppColors.of(context);
    return Container(
      constraints: const BoxConstraints(maxWidth: 220),
      decoration: BoxDecoration(
        color: colors.surface2,
        borderRadius: BorderRadius.circular(AppRadius.md),
      ),
      padding: const EdgeInsets.only(left: 8),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: colors.surface,
              borderRadius: BorderRadius.circular(AppRadius.sm),
            ),
            child: Icon(
              item.icon,
              size: AppIconSize.small,
              color: colors.textSecondary,
            ),
          ),
          const SizedBox(width: 10),
          Flexible(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  item.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppText.rowTitle.copyWith(
                    fontSize: 15,
                    color: colors.textPrimary,
                  ),
                ),
                if (item.detail != null)
                  Text(
                    item.detail!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppText.meta.copyWith(color: colors.textSecondary),
                  ),
              ],
            ),
          ),
          IconButton(
            tooltip: '${s.remove} ${item.label}',
            onPressed: item.onRemove,
            icon: Icon(
              Icons.close,
              size: AppIconSize.tiny,
              color: colors.textSecondary,
            ),
          ),
        ],
      ),
    );
  }
}

/// The card of an uploaded file: a photo or the file's size.
ComposerAttachment uploadedAttachment(
  AppLocalizations s,
  UploadedAttachment item, {
  VoidCallback? onRemove,
}) {
  final image = item.mime.startsWith('image/');
  return ComposerAttachment(
    label: item.name,
    icon: image ? Icons.image_outlined : Icons.insert_drive_file_outlined,
    detail: image
        ? '${s.photo} · ${formatBytes(item.size)}'
        : formatBytes(item.size),
    onRemove: onRemove,
  );
}
