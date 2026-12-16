import 'dart:async';
import 'dart:typed_data';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';

import '../core/strings.dart';
import '../ui/activity_indicator.dart';
import '../ui/app_theme.dart';
import '../ui/editor_popup.dart';
import '../ui/status_tag.dart' show reduceMotionOf;
import '../ui/tokens.dart';
import 'composer_attachments.dart';

/// One item waiting to go with the next message: an uploaded file, a
/// history reference, a workspace resource, or an in-flight / failed upload.
class ComposerAttachment {
  const ComposerAttachment({
    required this.label,
    required this.icon,
    this.keyId,
    this.mime,
    this.detail,
    this.previewFilePath,
    this.previewBytes,
    this.contentPreview,
    this.uploading = false,
    this.progress,
    this.failed = false,
    this.showRetry = false,
    this.onRetry,
    this.onRemove,
    this.removeKey,
    this.iconKind,
  });
  final String label;
  final IconData icon;
  final String? keyId;
  final String? mime;
  final String? detail;
  final String? previewFilePath;
  final Uint8List? previewBytes;
  final AttachmentContentPreview? contentPreview;
  final bool uploading;
  final double? progress;
  final bool failed, showRetry;
  final VoidCallback? onRetry;
  final VoidCallback? onRemove;
  final Key? removeKey;
  final AttachmentIconKind? iconKind;

  ComposerAttachmentItem toItem() => ComposerAttachmentItem(
    label: label,
    icon: icon,
    keyId: keyId,
    mime: mime,
    detail: detail,
    previewFilePath: previewFilePath,
    previewBytes: previewBytes,
    contentPreview: contentPreview,
    uploading: uploading,
    progress: progress,
    failed: failed,
    showRetry: showRetry,
    onRetry: onRetry,
    onRemove: onRemove,
    removeKey: removeKey,
    iconKind: iconKind,
  );
}

/// The floating composer rests as one line, expanding while editing or holding
/// a draft. Attachments sit above the message field (up to six lines), with
/// the "+" menu, model capsule and send/stop action below it while expanded.
/// The page decides what the buttons do; the composer reports the button so
/// menus can anchor to it.
class ChatComposer extends StatefulWidget {
  const ChatComposer({
    super.key,
    required this.text,
    required this.hint,
    required this.enabled,
    required this.attachments,
    required this.onChanged,
    this.fieldKey,
    this.onAdd,
    this.showAdd = false,
    this.model,
    this.modelEffort,
    this.modelDimmed = false,
    this.onModel,
    this.onModelAnchor,
    this.permission,
    this.permissionRisky = false,
    this.permissionDimmed = false,
    this.compactPermission = false,
    this.onPermission,
    this.onPermissionAnchor,
    this.onStop,
    this.showStop = false,
    this.showSend,
    this.onSend,
    this.onSendLongPress,
    this.busy = false,
    this.stopBusy = false,
    this.sendBusy = false,
    this.alwaysExpanded = false,
    this.onExpandedChanged,
    this.planOn = false,
    this.onPlanOff,
  });

  final TextEditingController text;
  final String hint;
  final Key? fieldKey;

  /// Whether the field takes input. A disabled field keeps its draft.
  final bool enabled;
  final List<ComposerAttachment> attachments;
  final ValueChanged<String> onChanged;

  /// Opens the "+" menu next to the given button; null hides the button.
  final ValueChanged<BuildContext>? onAdd;

  /// The model and effort of the conversation, null when it has none.
  final String? model;
  final String? modelEffort;
  final bool showAdd;
  final bool modelDimmed;
  final VoidCallback? onModel;
  final ValueChanged<BuildContext>? onModelAnchor;
  final String? permission;
  final bool permissionRisky;
  final bool permissionDimmed;

  /// Uses the expanded conversation composer’s shield-only approval entry.
  final bool compactPermission;
  final VoidCallback? onPermission;
  final ValueChanged<BuildContext>? onPermissionAnchor;
  final VoidCallback? onStop;

  /// Shows the stop button. When [showSend] is null (the default), showing stop
  /// replaces send; when both are true, stop sits beside send as a secondary
  /// button so non-empty drafts never flip send into stop.
  final bool showStop;

  /// Explicitly controls whether the send button is shown. Defaults to
  /// `!showStop` when omitted.
  final bool? showSend;

  /// Sends, or, while the agent is running, sends the way the preferences
  /// choose; null disables the button.
  final ValueChanged<BuildContext>? onSend;

  /// Offers every way to send while the agent is running.
  final ValueChanged<BuildContext>? onSendLongPress;

  /// A send or stop is under way: the button cannot be pressed until it ends,
  /// and shows progress in place after [busyIndicatorDelay].
  final bool busy;
  final bool stopBusy;
  final bool sendBusy;

  /// Keeps the toolbar row visible even before the field has focus or text
  /// (used by the empty new-session page).
  final bool alwaysExpanded;

  /// Delay before showing the in-place spinner on the send/stop button, so
  /// fast requests stay visually quiet (NEON-2 / NEON-3 P0-3).
  static const Duration busyIndicatorDelay = Duration(milliseconds: 300);

  /// Reports the initial layout and subsequent changes after layout, so the
  /// page can adjust its bottom spacing without rebuilding an active editor.
  final ValueChanged<bool>? onExpandedChanged;

  /// Plan mode is on for the next turn. As in Codex's and DeepSeek Harness's
  /// own composers it shows here, and [onPlanOff] turns it off here.
  final bool planOn;
  final VoidCallback? onPlanOff;

  @override
  State<ChatComposer> createState() => _ChatComposerState();
}

class _ChatComposerState extends State<ChatComposer> {
  final _focus = FocusNode();
  final _editorSurfaceContent = GlobalKey();
  // Graft the editor subtree when accessibility settings remove its animation
  // wrapper, rather than replacing a focused native text input.
  final _contentKey = GlobalKey();
  late bool _expanded;
  bool? _reportedExpansion;
  bool _expansionScheduled = false;
  Timer? _busyTimer;
  bool _showBusy = false;

  bool get _showSend => widget.showSend ?? !widget.showStop;
  bool get _stopBusy =>
      widget.stopBusy || (widget.busy && widget.showStop && !_showSend);
  bool get _sendBusy =>
      widget.sendBusy || (widget.busy && _showSend && !widget.showStop);
  bool get _anyBusy => widget.busy || widget.stopBusy || widget.sendBusy;

  bool get _needsExpansion =>
      widget.alwaysExpanded ||
      _focus.hasFocus ||
      widget.text.text.isNotEmpty ||
      widget.attachments.isNotEmpty ||
      widget.planOn;

  @override
  void initState() {
    super.initState();
    _expanded = _needsExpansion;
    _focus.addListener(_updateLayout);
    widget.text.addListener(_updateLayout);
    if (_anyBusy) _scheduleBusyIndicator();
    _reportExpansion();
  }

  @override
  void didUpdateWidget(ChatComposer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.text != widget.text) {
      oldWidget.text.removeListener(_updateLayout);
      widget.text.addListener(_updateLayout);
    }
    final wasBusy = oldWidget.busy || oldWidget.stopBusy || oldWidget.sendBusy;
    if (wasBusy != _anyBusy) {
      if (_anyBusy) {
        _scheduleBusyIndicator();
      } else {
        _clearBusyIndicator();
      }
    }
    _expanded = _needsExpansion;
    if (oldWidget.onExpandedChanged != widget.onExpandedChanged) {
      _reportedExpansion = null;
    }
    _reportExpansion();
  }

  void _scheduleBusyIndicator() {
    _busyTimer?.cancel();
    _busyTimer = Timer(ChatComposer.busyIndicatorDelay, () {
      if (mounted && _anyBusy && !_showBusy) {
        setState(() => _showBusy = true);
      }
    });
  }

  void _clearBusyIndicator() {
    _busyTimer?.cancel();
    _busyTimer = null;
    _showBusy = false;
  }

  void _updateLayout() {
    final next = _needsExpansion;
    if (_expanded != next) {
      setState(() => _expanded = next);
      _reportExpansion();
    }
  }

  void _reportExpansion() {
    if (widget.onExpandedChanged == null ||
        _expansionScheduled ||
        _reportedExpansion == _expanded) {
      return;
    }
    _expansionScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _expansionScheduled = false;
      if (!mounted || _reportedExpansion == _expanded) return;
      _reportedExpansion = _expanded;
      widget.onExpandedChanged?.call(_expanded);
    });
  }

  @override
  void dispose() {
    _busyTimer?.cancel();
    widget.text.removeListener(_updateLayout);
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = context.strings;
    final composer = widget;
    final showAdd = composer.showAdd || composer.onAdd != null;
    final content = KeyedSubtree(
      key: _contentKey,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (composer.attachments.isNotEmpty)
            ComposerAttachmentStrip(
              items: [for (final item in composer.attachments) item.toItem()],
            ),
          // Keep the field in the same tree position across both layouts so
          // focus, selection and an IME composing range survive expansion.
          Stack(
            key: const ValueKey('composer-layout'),
            children: [
              ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 48),
                child: Padding(
                  padding: _expanded
                      ? const EdgeInsets.fromLTRB(12, 0, 12, 52)
                      : EdgeInsetsDirectional.only(
                          start: showAdd ? 56 : 12,
                          end: composer.showStop && _showSend ? 104 : 56,
                        ),
                  child: TextField(
                    key: composer.fieldKey,
                    controller: composer.text,
                    focusNode: _focus,
                    style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                      fontSize: kChatFontSize,
                      height: 1.4,
                    ),
                    minLines: _expanded ? 2 : 1,
                    maxLines: 6,
                    enabled: composer.enabled,
                    textInputAction: TextInputAction.newline,
                    decoration: InputDecoration(
                      hintText: composer.hint,
                      isDense: true,
                      contentPadding: EdgeInsets.symmetric(
                        vertical: _expanded ? 8 : 12,
                      ),
                      // Long translated hints must not turn the resting field
                      // into multiple lines before the person starts editing.
                      hintMaxLines: _expanded ? null : 1,
                      counterText: '',
                      filled: false,
                      border: InputBorder.none,
                      enabledBorder: InputBorder.none,
                      disabledBorder: InputBorder.none,
                      focusedBorder: InputBorder.none,
                    ),
                    onChanged: composer.onChanged,
                  ),
                ),
              ),
              PositionedDirectional(
                start: 0,
                end: 0,
                top: _expanded ? null : 0,
                bottom: 0,
                child: Row(
                  children: [
                    if (showAdd)
                      Builder(
                        builder: (anchor) => KeyedSubtree(
                          key: const ValueKey('composer-actions'),
                          child: ComposerCircleButton(
                            key: const ValueKey('composer-attach'),
                            semanticLabel: s.attach,
                            icon: Icons.add,
                            prominent: false,
                            onPressed: composer.enabled && composer.onAdd != null
                                ? () => composer.onAdd!(anchor)
                                : null,
                          ),
                        ),
                      ),
                    if (composer.planOn) ...[
                      const SizedBox(width: 8),
                      _PlanCapsule(
                        onPressed: composer.enabled ? composer.onPlanOff : null,
                      ),
                    ],
                    if (_expanded &&
                        (composer.model != null || composer.permission != null))
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsetsDirectional.only(start: 8),
                          child: LayoutBuilder(
                            builder: (context, constraints) {
                              final permission = composer.permission;
                              final model = composer.model;
                              final permissionChip = permission == null
                                  ? null
                                  : Builder(
                                      builder: (anchor) {
                                        final tap = !composer.enabled
                                            ? null
                                            : composer.onPermissionAnchor !=
                                                  null
                                            ? () =>
                                                  composer.onPermissionAnchor!(
                                                    anchor,
                                                  )
                                            : composer.onPermission;
                                        return composer.compactPermission
                                            ? _PermissionShield(
                                                value: permission,
                                                risky: composer.permissionRisky,
                                                dimmed:
                                                    composer.permissionDimmed,
                                                onPressed: tap,
                                              )
                                            : _ModelCapsule(
                                                label: permission,
                                                controlKey: const ValueKey(
                                                  'composer-permission',
                                                ),
                                                icon: Icons.shield_outlined,
                                                risky: composer.permissionRisky,
                                                dimmed:
                                                    composer.permissionDimmed,
                                                onPressed: tap,
                                              );
                                      },
                                    );
                              final modelChip = model == null
                                  ? null
                                  : Builder(
                                      builder: (anchor) => _ModelCapsule(
                                        label: model,
                                        effort: composer.modelEffort,
                                        controlKey: const ValueKey(
                                          'composer-model',
                                        ),
                                        dimmed: composer.modelDimmed,
                                        onPressed: !composer.enabled
                                            ? null
                                            : composer.onModelAnchor != null
                                            ? () => composer.onModelAnchor!(
                                                anchor,
                                              )
                                            : composer.onModel,
                                      ),
                                    );
                              if (composer.compactPermission &&
                                  constraints.maxWidth >= 88) {
                                return Row(
                                  children: [
                                    ?permissionChip,
                                    if (modelChip != null)
                                      Expanded(
                                        child: Align(
                                          alignment:
                                              AlignmentDirectional.centerEnd,
                                          child: modelChip,
                                        ),
                                      ),
                                  ],
                                );
                              }
                              if (permissionChip != null && modelChip != null) {
                                final limit = BoxConstraints(
                                  maxWidth: constraints.maxWidth,
                                );
                                return SingleChildScrollView(
                                  key: const ValueKey('composer-capsules'),
                                  scrollDirection: Axis.horizontal,
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      ConstrainedBox(
                                        constraints: limit,
                                        child: permissionChip,
                                      ),
                                      const SizedBox(width: 6),
                                      ConstrainedBox(
                                        constraints: limit,
                                        child: modelChip,
                                      ),
                                    ],
                                  ),
                                );
                              }
                              return Align(
                                alignment: AlignmentDirectional.centerStart,
                                child: permissionChip ?? modelChip!,
                              );
                            },
                          ),
                        ),
                      )
                    else
                      const Spacer(),
                    const SizedBox(width: 8),
                    if (composer.showStop)
                      Tooltip(
                        message: s.stop,
                        child: ComposerCircleButton(
                          key: const ValueKey('composer-stop'),
                          semanticLabel: s.stop,
                          icon: Icons.stop,
                          prominent: !_showSend,
                          loading: _showBusy && _stopBusy,
                          onPressed: _anyBusy ? null : composer.onStop,
                        ),
                      ),
                    if (_showSend)
                      Builder(
                        builder: (anchor) => Tooltip(
                          message: s.send,
                          // A long press on send is an action, so it never shows the tooltip.
                          triggerMode: composer.onSendLongPress == null
                              ? null
                              : TooltipTriggerMode.manual,
                          child: ComposerCircleButton(
                            key: const ValueKey('composer-send'),
                            semanticLabel: s.send,
                            icon: Icons.arrow_upward,
                            prominent: composer.onSend != null || _sendBusy,
                            loading: _showBusy && _sendBusy,
                            onPressed: _anyBusy || composer.onSend == null
                                ? null
                                : () => composer.onSend!(anchor),
                            onLongPress:
                                _anyBusy || composer.onSendLongPress == null
                                ? null
                                : () => composer.onSendLongPress!(anchor),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
    );
    final duration = reduceMotionOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 180);
    final editor = reduceMotionOf(context)
        ? content
        : AnimatedSize(
            duration: const Duration(milliseconds: 180),
            curve: Curves.easeOutCubic,
            alignment: Alignment.bottomCenter,
            child: content,
          );
    return LayoutBuilder(
      builder: (context, constraints) => Align(
        alignment: Alignment.bottomCenter,
        heightFactor: 1,
        child: AnimatedContainer(
          duration: duration,
          curve: Curves.easeOutCubic,
          width: constraints.hasBoundedWidth
              ? constraints.maxWidth * (_expanded ? 1 : .88)
              : null,
          child: EditorPopupAnchor(
            child: TextFieldTapRegion(
              child: LiquidGlassSurface(
                key: const ValueKey('composer-surface'),
                radius: AppRadius.xl,
                padding: EdgeInsets.all(_expanded ? 8 : 4),
                child: KeyedSubtree(key: _editorSurfaceContent, child: editor),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Flat/solid inline circular control inside [ChatComposer]'s single glass
/// capsule, eliminating nested glass-on-glass layers.
class ComposerCircleButton extends StatelessWidget {
  const ComposerCircleButton({
    super.key,
    required this.semanticLabel,
    required this.icon,
    required this.prominent,
    this.loading = false,
    this.onPressed,
    this.onLongPress,
  });

  final String semanticLabel;
  final IconData icon;
  final bool prominent;
  final bool loading;
  final VoidCallback? onPressed;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final scheme = Theme.of(context).colorScheme;
    final accent = LiquidGlassTheme.of(context).colors.accent ?? colors.prominent;
    final onAccent = accent == colors.prominent
        ? colors.onProminent
        : scheme.onPrimary;
    final enabled = onPressed != null || onLongPress != null;
    final fill = prominent
        ? (enabled || loading ? accent : colors.surface2)
        : colors.surface2;
    final fg = prominent
        ? (enabled || loading ? onAccent : colors.textTertiary)
        : (enabled ? colors.textPrimary : colors.textTertiary);
    return Semantics(
      button: true,
      enabled: enabled,
      label: semanticLabel,
      excludeSemantics: true,
      child: SizedBox.square(
        dimension: 48,
        child: Center(
          child: Material(
            color: fill,
            shape: const CircleBorder(),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: onPressed,
              onLongPress: onLongPress,
              child: SizedBox.square(
                dimension: 38,
                child: Center(
                  child: loading
                      ? AppActivityIndicator(
                          size: 18,
                          style: LiquidGlassActivityIndicatorStyle.medium,
                          color: fg,
                        )
                      : Icon(icon, size: 20, color: fg),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The current approval mode is exposed to VoiceOver as the shield's value.
class _PermissionShield extends StatelessWidget {
  const _PermissionShield({
    required this.value,
    required this.risky,
    required this.dimmed,
    this.onPressed,
  });
  final String value;
  final bool risky;
  final bool dimmed;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final label = context.strings.approvalSheetTitle;
    final colors = AppColors.of(context);
    final highlighted = risky && !dimmed;
    final color = dimmed
        ? colors.textTertiary
        : highlighted
        ? colors.waiting.main
        : onPressed == null
        ? colors.textTertiary
        : colors.textPrimary;
    return Semantics(
      label: label,
      value: value,
      button: true,
      enabled: onPressed != null,
      onTap: onPressed,
      excludeSemantics: true,
      child: Tooltip(
        message: label,
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            key: const ValueKey('composer-permission'),
            onTap: onPressed,
            customBorder: const CircleBorder(),
            child: SizedBox.square(
              dimension: 44,
              child: Center(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: highlighted ? colors.waiting.soft : colors.surface2,
                    shape: BoxShape.circle,
                  ),
                  child: SizedBox.square(
                    dimension: 34,
                    child: Icon(Icons.shield_outlined, size: 18, color: color),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The current model and effort; opens the conversation settings.
class _ModelCapsule extends StatelessWidget {
  const _ModelCapsule({
    required this.label,
    required this.controlKey,
    this.effort,
    this.icon,
    this.risky = false,
    this.dimmed = false,
    this.onPressed,
  });
  final String label;
  final Key controlKey;
  final String? effort;
  final IconData? icon;
  final bool risky;
  final bool dimmed;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final color = dimmed
        ? colors.textTertiary
        : risky
        ? colors.waiting.main
        : onPressed == null
        ? colors.textTertiary
        : colors.textPrimary;
    return Material(
      color: colors.surface2,
      shape: const StadiumBorder(),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        key: controlKey,
        onTap: onPressed,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (icon != null) ...[
                  Icon(icon, size: 15, color: color),
                  const SizedBox(width: 4),
                ],
                Flexible(child: _label(context, color)),
                if (icon == null) ...[
                  const SizedBox(width: 3),
                  Icon(Icons.expand_more, size: 15, color: color),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _label(BuildContext context, Color color) {
    final style = AppText.rowSubtitle.copyWith(color: color);
    final effort = this.effort;
    final model = Text(
      label,
      semanticsLabel: effort == null ? null : '$label · $effort',
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: style,
    );
    if (effort == null) return model;
    final effortStyle = style.copyWith(
      color: dimmed || onPressed == null
          ? color
          : AppColors.of(context).textSecondary,
    );
    final suffix = ' · $effort';
    final scaler = MediaQuery.textScalerOf(context);
    final painter = TextPainter(
      text: TextSpan(text: suffix, style: effortStyle),
      textDirection: Directionality.of(context),
      textScaler: scaler,
      maxLines: 1,
    )..layout();
    // Reserve room for the model's leading word and ellipsis on very narrow
    // layouts. Otherwise keep the whole effort label and ellipsize the model.
    final minWidth = painter.width + scaler.scale(40);
    painter.dispose();
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth < minWidth) return model;
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(child: model),
            ExcludeSemantics(child: Text(suffix, style: effortStyle)),
          ],
        );
      },
    );
  }
}

/// Plan mode, on for the next turn; a tap turns it off.
class _PlanCapsule extends StatelessWidget {
  const _PlanCapsule({this.onPressed});
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final s = context.strings;
    final colors = AppColors.of(context);
    final color = onPressed == null ? colors.textTertiary : colors.textPrimary;
    return Semantics(
      button: true,
      enabled: onPressed != null,
      label: s.planChipOff,
      excludeSemantics: true,
      child: Material(
        color: colors.surface2,
        shape: const StadiumBorder(),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: const ValueKey('composer-plan'),
          onTap: onPressed,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.lightbulb_outline,
                    size: 15,
                    color: color,
                  ),
                  const SizedBox(width: 4),
                  Text(
                    s.planChip,
                    style: AppText.rowSubtitle.copyWith(color: color),
                  ),
                  const SizedBox(width: 4),
                  Icon(Icons.close, size: 15, color: color),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The card of an uploaded file for [ComposerAttachmentStrip].
ComposerAttachment uploadedAttachment(
  AppLocalizations s,
  UploadedAttachment item, {
  VoidCallback? onRemove,
  bool compressed = false,
  String? previewFilePath,
  Uint8List? previewBytes,
  AttachmentContentPreview? contentPreview,
}) {
  final image = item.mime.startsWith('image/');
  return ComposerAttachment(
    keyId: item.id,
    label: item.name,
    mime: item.mime,
    icon: image ? Icons.image_outlined : Icons.insert_drive_file_outlined,
    previewFilePath: previewFilePath,
    previewBytes: previewBytes,
    contentPreview: contentPreview,
    onRemove: onRemove,
  );
}
