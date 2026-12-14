import 'dart:async';
import 'dart:math' as math;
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
import 'queue_pause_guard.dart';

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
    this.sessionKey,
    this.onStop,
    this.showStop = false,
    this.showResume = false,
    this.onResume,
    this.displayedResumeGeneration,
    this.resumeGeneration,
    this.stopGuardResetCount = 0,
    this.sendLabel,
    this.onSend,
    this.onSendLongPress,
    this.busy = false,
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

  /// Stable session identifier; changing it clears any active stop-to-resume
  /// guard so protection never leaks across sessions.
  final String? sessionKey;

  final VoidCallback? onStop;

  /// Shows stop in the place of send: the agent is running and there is
  /// nothing to send. [onStop] null shows it disabled, for a run this device
  /// cannot stop.
  final bool showStop;

  /// Shows the amber resume-queue action (`▶`) when the session is idle with a
  /// resumable paused queue and an empty draft.
  final bool showResume;

  /// Resumes the paused queue on an explicit tap or focused key activation.
  /// Empty-draft `Enter` in the text field never invokes this callback.
  final VoidCallback? onResume;

  /// Generation of the paused-queue batch represented by the currently built
  /// `▶` button. Compared against [resumeGeneration] on pointer down, release,
  /// keyboard and semantics activation so a stale unrepainted button cannot
  /// resume a newer batch.
  final int? displayedResumeGeneration;

  /// Live getter returning the current paused-queue batch generation.
  /// Captured on pointer down and rechecked on tap/release so a finger held
  /// down on `▶` during an older pause cannot resume a later pause batch even
  /// when no intermediate empty frame was painted.
  final int Function()? resumeGeneration;

  /// Incremented by the host screen when an attempted stop is rejected or
  /// settles without pausing a queue, cancelling any armed stop-to-resume guard.
  final int stopGuardResetCount;

  /// Optional accessibility label and tooltip override for the send button
  /// (e.g. queue or steer while a turn is running). Defaults to `s.send`.
  final String? sendLabel;

  /// Duration of the post-stop accidental-tap guard when transitioning in place
  /// from stop (`■`) into resume (`▶`).
  static const Duration stopToResumeGuardDuration = Duration(milliseconds: 800);

  /// Sends, or, while the agent is running, sends the way the preferences
  /// choose; null disables the button.
  final ValueChanged<BuildContext>? onSend;

  /// Offers every way to send while the agent is running.
  final ValueChanged<BuildContext>? onSendLongPress;

  /// A send or stop is under way: the button cannot be pressed until it ends,
  /// and shows progress in place after [busyIndicatorDelay].
  final bool busy;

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

class _ChatComposerState extends State<ChatComposer>
    with SingleTickerProviderStateMixin {
  final _focus = FocusNode();
  final _expandedToolsFocus = FocusNode(skipTraversal: true);
  late final FocusNode _primaryActionFocus;
  final _editorSurfaceContent = GlobalKey();
  // Graft the editor subtree when accessibility settings remove its animation
  // wrapper, rather than replacing a focused native text input.
  final _contentKey = GlobalKey();
  late bool _expanded;
  bool? _reportedExpansion;
  bool _expansionScheduled = false;
  Timer? _busyTimer;
  bool _showBusy = false;
  late final AnimationController _guardController;
  Timer? _guardTimer;
  bool _armedStopToResumeGuard = false;
  bool _resumeCooling = false;
  bool _wasShowingResume = false;
  final QueuePauseActionGuard _resumeGuard = QueuePauseActionGuard();

  bool get _hasDraftContent =>
      widget.text.text.trim().isNotEmpty || widget.attachments.isNotEmpty;

  bool get _effectiveShowResume =>
      !widget.showStop && widget.showResume && !_hasDraftContent;

  bool get _isResumeReady =>
      _effectiveShowResume &&
      !_resumeCooling &&
      !widget.busy &&
      widget.onResume != null;

  bool get _needsExpansion =>
      widget.alwaysExpanded ||
      _focus.hasFocus ||
      _expandedToolsFocus.hasFocus ||
      widget.text.text.isNotEmpty ||
      widget.attachments.isNotEmpty ||
      widget.planOn;

  @override
  void initState() {
    super.initState();
    _primaryActionFocus = FocusNode(onKeyEvent: _handlePrimaryActionKeyEvent);
    _guardController = AnimationController(
      vsync: this,
      duration: ChatComposer.stopToResumeGuardDuration,
    );
    _wasShowingResume = _effectiveShowResume;
    _expanded = _needsExpansion;
    _focus.addListener(_updateLayout);
    _expandedToolsFocus.addListener(_updateLayout);
    widget.text.addListener(_updateLayout);
    if (widget.busy) _scheduleBusyIndicator();
    _reportExpansion();
  }

  @override
  void didUpdateWidget(ChatComposer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.text != widget.text) {
      oldWidget.text.removeListener(_updateLayout);
      widget.text.addListener(_updateLayout);
    }
    if (oldWidget.sessionKey != widget.sessionKey) {
      _resetStopToResumeGuard(clearBlockedInputs: true);
      _wasShowingResume = _effectiveShowResume;
    } else if (oldWidget.stopGuardResetCount != widget.stopGuardResetCount) {
      _resetStopToResumeGuard(clearBlockedInputs: false);
    } else if (!oldWidget.showStop && widget.showStop) {
      // A new turn started without a fresh stop tap; clear any leftover arm.
      _resetStopToResumeGuard(clearBlockedInputs: false);
    } else if (_hasDraftContent &&
        (_armedStopToResumeGuard || _resumeCooling)) {
      // Typing or attaching content cancels any pending/active guard so
      // clearing back to empty returns to ▶ with 0ms delay.
      _resetStopToResumeGuard(clearBlockedInputs: false);
    }
    if (oldWidget.busy != widget.busy) {
      if (widget.busy) {
        _scheduleBusyIndicator();
      } else {
        _clearBusyIndicator();
      }
    }
    _syncResumeGuardTransition();
    _expanded = _needsExpansion;
    if (oldWidget.onExpandedChanged != widget.onExpandedChanged) {
      _reportedExpansion = null;
    }
    _reportExpansion();
  }

  void _resetStopToResumeGuard({required bool clearBlockedInputs}) {
    _guardTimer?.cancel();
    _guardTimer = null;
    _guardController.stop();
    _guardController.value = 0;
    _armedStopToResumeGuard = false;
    _resumeCooling = false;
    if (clearBlockedInputs) {
      _resumeGuard.reset();
    }
  }

  void _startResumeCooling() {
    _guardTimer?.cancel();
    _armedStopToResumeGuard = false;
    _resumeCooling = true;
    _guardController.stop();
    _guardController.value = 0;
    // Animate the outer ring only when reduced motion is off; the 800ms lock
    // timer always runs regardless of motion preference.
    if (mounted && !reduceMotionOf(context)) {
      _guardController.forward(from: 0);
    }
    _guardTimer = Timer(ChatComposer.stopToResumeGuardDuration, () {
      if (!mounted) return;
      _guardTimer = null;
      _guardController.stop();
      _guardController.value = 0;
      setState(() => _resumeCooling = false);
    });
  }

  void _syncResumeGuardTransition() {
    // A queue refresh can hide ▶ without ending the pause. Keep the original
    // timer running so reappearance neither unlocks early nor restarts it.
    final nowShowingResume = _effectiveShowResume;
    if (nowShowingResume && !_wasShowingResume && _armedStopToResumeGuard) {
      _startResumeCooling();
    }
    _wasShowingResume = nowShowingResume;
  }

  void _triggerStop() {
    if (widget.busy || widget.onStop == null) return;
    _armedStopToResumeGuard = true;
    widget.onStop!();
  }

  void _triggerResume({bool fromPointer = true}) {
    if (!_resumeGuard.allowActivation(
      ready: _isResumeReady,
      displayedGeneration: widget.displayedResumeGeneration,
      liveGeneration: widget.resumeGeneration?.call(),
      fromPointer: fromPointer,
    )) {
      return;
    }
    widget.onResume!();
  }

  KeyEventResult _handlePrimaryActionKeyEvent(FocusNode node, KeyEvent event) {
    if (widget.showStop) {
      return handleQueueResumeKeyEvent(event, onActivate: _triggerStop);
    }
    if (_effectiveShowResume) {
      return handleQueueResumeKeyEvent(
        event,
        onActivate: () => _triggerResume(fromPointer: false),
      );
    }
    return KeyEventResult.ignored;
  }

  void _scheduleBusyIndicator() {
    _busyTimer?.cancel();
    _busyTimer = Timer(ChatComposer.busyIndicatorDelay, () {
      if (mounted && widget.busy && !_showBusy) {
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
    var dirty = false;
    if (_hasDraftContent && (_armedStopToResumeGuard || _resumeCooling)) {
      _resetStopToResumeGuard(clearBlockedInputs: false);
      dirty = true;
    }
    final beforeResume = _wasShowingResume;
    final beforeCooling = _resumeCooling;
    _syncResumeGuardTransition();
    if (_wasShowingResume != beforeResume || _resumeCooling != beforeCooling) {
      dirty = true;
    }
    final next = _needsExpansion;
    if (_expanded != next) {
      _expanded = next;
      dirty = true;
      _reportExpansion();
    }
    if (dirty && mounted) {
      setState(() {});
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
    _guardTimer?.cancel();
    _guardController.dispose();
    widget.text.removeListener(_updateLayout);
    _expandedToolsFocus.removeListener(_updateLayout);
    _expandedToolsFocus.dispose();
    _primaryActionFocus.dispose();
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
      child: FocusTraversalGroup(
        policy: OrderedTraversalPolicy(),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (composer.attachments.isNotEmpty)
              FocusTraversalOrder(
                order: const NumericFocusOrder(0),
                child: ComposerAttachmentStrip(
                  items: [
                    for (final item in composer.attachments) item.toItem(),
                  ],
                ),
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
                            end: 56,
                          ),
                    child: FocusTraversalOrder(
                      order: const NumericFocusOrder(2),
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
                ),
                PositionedDirectional(
                  start: 0,
                  end: 0,
                  top: _expanded ? null : 0,
                  bottom: 0,
                  child: Row(
                    children: [
                      if (showAdd)
                        FocusTraversalOrder(
                          order: const NumericFocusOrder(1),
                          child: Builder(
                            builder: (anchor) => KeyedSubtree(
                              key: const ValueKey('composer-actions'),
                              child: ComposerCircleButton(
                                key: const ValueKey('composer-attach'),
                                semanticLabel: s.attach,
                                icon: Icons.add,
                                prominent: false,
                                onPressed:
                                    composer.enabled && composer.onAdd != null
                                    ? () => composer.onAdd!(anchor)
                                    : null,
                              ),
                            ),
                          ),
                        ),
                      if (composer.planOn) ...[
                        const SizedBox(width: 8),
                        FocusTraversalOrder(
                          order: const NumericFocusOrder(3),
                          child: _PlanCapsule(
                            onPressed: composer.enabled
                                ? composer.onPlanOff
                                : null,
                          ),
                        ),
                      ],
                      if (_expanded &&
                          (composer.model != null ||
                              composer.permission != null))
                        Expanded(
                          child: Focus(
                            focusNode: _expandedToolsFocus,
                            canRequestFocus: false,
                            skipTraversal: true,
                            child: Padding(
                              padding: const EdgeInsetsDirectional.only(
                                start: 8,
                              ),
                              child: LayoutBuilder(
                                builder: (context, constraints) {
                                  final permission = composer.permission;
                                  final model = composer.model;
                                  final permissionChip = permission == null
                                      ? null
                                      : FocusTraversalOrder(
                                          order: const NumericFocusOrder(4),
                                          child: Builder(
                                            builder: (anchor) {
                                              final tap = !composer.enabled
                                                  ? null
                                                  : composer
                                                            .onPermissionAnchor !=
                                                        null
                                                  ? () => composer
                                                        .onPermissionAnchor!(
                                                      anchor,
                                                    )
                                                  : composer.onPermission;
                                              return composer.compactPermission
                                                  ? _PermissionShield(
                                                      value: permission,
                                                      risky: composer
                                                          .permissionRisky,
                                                      dimmed: composer
                                                          .permissionDimmed,
                                                      onPressed: tap,
                                                    )
                                                  : _ModelCapsule(
                                                      label: permission,
                                                      controlKey:
                                                          const ValueKey(
                                                            'composer-permission',
                                                          ),
                                                      icon: Icons
                                                          .shield_outlined,
                                                      risky: composer
                                                          .permissionRisky,
                                                      dimmed: composer
                                                          .permissionDimmed,
                                                      onPressed: tap,
                                                    );
                                            },
                                          ),
                                        );
                                  final modelChip = model == null
                                      ? null
                                      : FocusTraversalOrder(
                                          order: const NumericFocusOrder(5),
                                          child: Builder(
                                            builder: (anchor) => _ModelCapsule(
                                              label: model,
                                              effort: composer.modelEffort,
                                              controlKey: const ValueKey(
                                                'composer-model',
                                              ),
                                              dimmed: composer.modelDimmed,
                                              onPressed: !composer.enabled
                                                  ? null
                                                  : composer.onModelAnchor !=
                                                        null
                                                  ? () =>
                                                        composer.onModelAnchor!(
                                                          anchor,
                                                        )
                                                  : composer.onModel,
                                            ),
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
                                              alignment: AlignmentDirectional
                                                  .centerEnd,
                                              child: modelChip,
                                            ),
                                          ),
                                      ],
                                    );
                                  }
                                  if (permissionChip != null &&
                                      modelChip != null) {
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
                          ),
                        )
                      else
                        const Spacer(),
                      const SizedBox(width: 8),
                      FocusTraversalOrder(
                        order: const NumericFocusOrder(6),
                        child: Listener(
                          behavior: HitTestBehavior.translucent,
                          onPointerDown: (event) =>
                              _resumeGuard.handlePointerDown(
                                event,
                                ready: _isResumeReady,
                                displayedGeneration:
                                    widget.displayedResumeGeneration,
                                liveGeneration: widget.resumeGeneration?.call(),
                              ),
                          onPointerUp: (event) => _resumeGuard.handlePointerUp(
                            event,
                            liveGeneration: widget.resumeGeneration?.call(),
                          ),
                          onPointerCancel: _resumeGuard.handlePointerCancel,
                          child: _buildPrimaryActionButton(
                            context,
                            s,
                            composer,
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

  Widget _buildPrimaryActionButton(
    BuildContext context,
    AppLocalizations s,
    ChatComposer composer,
  ) {
    if (composer.showStop) {
      return Tooltip(
        message: s.stop,
        child: ComposerCircleButton(
          key: const ValueKey('composer-stop'),
          focusNode: _primaryActionFocus,
          semanticLabel: s.stop,
          icon: Icons.stop,
          prominent: true,
          loading: _showBusy,
          onPressed: composer.busy || composer.onStop == null
              ? null
              : _triggerStop,
        ),
      );
    }
    if (_effectiveShowResume) {
      final reduceMotion = reduceMotionOf(context);
      final cooling = _resumeCooling;
      final palette = ComposerResumePalette.resolve(context, cooling: cooling);
      final iconOffset = Offset(
        Directionality.of(context) == TextDirection.rtl ? -1 : 1,
        0,
      );
      final showRing = cooling && !reduceMotion;
      Widget buildButton(double? progress) {
        final button = ComposerCircleButton(
          key: const ValueKey('composer-resume'),
          focusNode: _primaryActionFocus,
          semanticLabel: s.resumeQueue,
          icon: Icons.play_arrow,
          iconSize: 22,
          iconOffset: iconOffset,
          prominent: true,
          loading: _showBusy,
          fillColor: palette.fill,
          foregroundColor: palette.foreground,
          borderSide: palette.borderSide,
          guardRingProgress: progress,
          guardRingColor: showRing ? palette.ring : null,
          semanticsScope: composer.sessionKey,
          semanticsGeneration: composer.displayedResumeGeneration,
          onPressed: _isResumeReady ? _triggerResume : null,
          onSemanticTap: _isResumeReady
              ? () => _triggerResume(fromPointer: false)
              : null,
        );
        if (cooling) return button;
        return Tooltip(message: s.resumeQueue, child: button);
      }

      if (showRing) {
        return AnimatedBuilder(
          animation: _guardController,
          builder: (context, _) => buildButton(_guardController.value),
        );
      }
      return buildButton(null);
    }
    final sendLabel = composer.sendLabel ?? s.send;
    return Builder(
      builder: (anchor) => Tooltip(
        message: sendLabel,
        // A long press on send is an action, so it never shows the tooltip.
        triggerMode: composer.onSendLongPress == null
            ? null
            : TooltipTriggerMode.manual,
        child: ComposerCircleButton(
          key: const ValueKey('composer-send'),
          focusNode: _primaryActionFocus,
          semanticLabel: sendLabel,
          icon: Icons.arrow_upward,
          prominent: composer.onSend != null || composer.busy,
          loading: _showBusy,
          onPressed: composer.busy || composer.onSend == null
              ? null
              : () => composer.onSend!(anchor),
          onLongPress: composer.busy || composer.onSendLongPress == null
              ? null
              : () => composer.onSendLongPress!(anchor),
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
    this.iconSize = 20,
    this.iconOffset = Offset.zero,
    this.loading = false,
    this.fillColor,
    this.foregroundColor,
    this.borderSide = BorderSide.none,
    this.guardRingProgress,
    this.guardRingColor,
    this.focusNode,
    this.semanticsScope,
    this.semanticsGeneration,
    this.onPressed,
    this.onSemanticTap,
    this.onLongPress,
  });

  final String semanticLabel;
  final IconData icon;
  final double iconSize;
  final Offset iconOffset;
  final bool prominent;
  final bool loading;
  final Color? fillColor;
  final Color? foregroundColor;
  final BorderSide borderSide;
  final double? guardRingProgress;
  final Color? guardRingColor;
  final FocusNode? focusNode;
  final String? semanticsScope;
  final int? semanticsGeneration;
  final VoidCallback? onPressed;
  final VoidCallback? onSemanticTap;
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
    final fill =
        fillColor ??
        (prominent
            ? (enabled || loading ? accent : colors.surface2)
            : colors.surface2);
    final fg =
        foregroundColor ??
        (prominent
            ? (enabled || loading ? onAccent : colors.textTertiary)
            : (enabled ? colors.textPrimary : colors.textTertiary));
    final shape = CircleBorder(side: borderSide);
    final glyph = loading
        ? AppActivityIndicator(
            size: 18,
            style: LiquidGlassActivityIndicatorStyle.medium,
            color: fg,
          )
        : Transform.translate(
            offset: iconOffset,
            child: Icon(icon, size: iconSize, color: fg),
          );
    final circle = Material(
      color: fill,
      shape: shape,
      clipBehavior: Clip.antiAlias,
      animationDuration: reduceMotionOf(context)
          ? Duration.zero
          : const Duration(milliseconds: 160),
      child: SizedBox.square(
        dimension: 38,
        child: Center(child: glyph),
      ),
    );
    return QueueResumeSemanticsTarget(
      scope: semanticsScope,
      generation: semanticsGeneration,
      enabled: enabled,
      label: semanticLabel,
      onTap: onSemanticTap ?? onPressed,
      onLongPress: onLongPress,
      child: InkResponse(
        focusNode: focusNode,
        onTap: onPressed,
        onLongPress: onLongPress,
        customBorder: const CircleBorder(),
        radius: 22,
        child: SizedBox.square(
          dimension: 48,
          child: Stack(
            alignment: Alignment.center,
            children: [
              if (guardRingProgress != null && guardRingColor != null)
                IgnorePointer(
                  child: CustomPaint(
                    key: const ValueKey('composer-resume-guard-ring'),
                    size: const Size.square(44),
                    painter: _ResumeGuardRingPainter(
                      progress: guardRingProgress!.clamp(0.0, 1.0),
                      color: guardRingColor!,
                    ),
                  ),
                ),
              circle,
            ],
          ),
        ),
      ),
    );
  }
}

class _ResumeGuardRingPainter extends CustomPainter {
  const _ResumeGuardRingPainter({
    required this.progress,
    required this.color,
  });

  final double progress;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    // 38pt button radius = 19pt; 1pt outer gap + 1pt half-stroke = 21pt radius.
    const strokeWidth = 2.0;
    const radius = 21.0;
    final trackPaint = Paint()
      ..color = color.withValues(alpha: 0.22)
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth;
    canvas.drawCircle(center, radius, trackPaint);

    if (progress <= 0) return;
    final arcPaint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round;
    canvas.drawArc(
      Rect.fromCircle(center: center, radius: radius),
      -math.pi / 2,
      2 * math.pi * progress,
      false,
      arcPaint,
    );
  }

  @override
  bool shouldRepaint(_ResumeGuardRingPainter oldDelegate) =>
      oldDelegate.progress != progress || oldDelegate.color != color;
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
