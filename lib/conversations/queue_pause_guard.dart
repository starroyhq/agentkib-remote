import 'dart:async';

import 'package:flutter/foundation.dart' show defaultTargetPlatform, kIsWeb;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// Activation keys that trigger focused pause-queue resume buttons.
///
/// Mirrors Flutter's default [WidgetsApp.defaultShortcuts] activation table so
/// Android's DPAD Select and gamepad A keys receive the same repeat/synthesized
/// protection as Enter, Numpad Enter, and Space while preserving Apple
/// platforms' shortcut table.
bool isQueueResumeActivationKey(LogicalKeyboardKey key) {
  if (key == LogicalKeyboardKey.enter ||
      key == LogicalKeyboardKey.numpadEnter ||
      key == LogicalKeyboardKey.space) {
    return true;
  }
  if (!kIsWeb &&
      defaultTargetPlatform != TargetPlatform.iOS &&
      defaultTargetPlatform != TargetPlatform.macOS &&
      (key == LogicalKeyboardKey.select ||
          key == LogicalKeyboardKey.gameButtonA)) {
    return true;
  }
  return false;
}

bool _hasActivationModifierPressed() {
  final keyboard = HardwareKeyboard.instance;
  return keyboard.isControlPressed ||
      keyboard.isShiftPressed ||
      keyboard.isAltPressed ||
      keyboard.isMetaPressed;
}

/// Shared keyboard activation policy for every queue-resume control.
///
/// Accepts only a fresh, non-synthesized, unmodified [KeyDownEvent] on the
/// platform's default activation keys. Consumes auto-repeat, synthesized, and
/// key-up events on those keys so a held key (including one pressed while a
/// modifier was down and later released) cannot trigger activation or cross
/// into a later pause batch.
KeyEventResult handleQueueResumeKeyEvent(
  KeyEvent event, {
  required VoidCallback onActivate,
}) {
  if (!isQueueResumeActivationKey(event.logicalKey)) {
    return KeyEventResult.ignored;
  }
  if (event is KeyRepeatEvent || event is KeyUpEvent || event.synthesized) {
    return KeyEventResult.handled;
  }
  if (event is! KeyDownEvent) return KeyEventResult.ignored;
  if (_hasActivationModifierPressed()) {
    return KeyEventResult.ignored;
  }
  onActivate();
  return KeyEventResult.handled;
}

/// Shared pointer and batch-generation guard for paused-queue resume controls.
///
/// Tracks pointers that pressed down while the control was disabled or while
/// the painted button represented a retired pause batch, and blocks activation
/// whenever the displayed batch generation no longer matches the live
/// controller generation.
class QueuePauseActionGuard {
  final Set<int> _blockedPointers = <int>{};
  final Map<int, int?> _downGenerations = <int, int?>{};
  bool _suppressNextTap = false;

  /// Returns whether the currently built button still represents the live
  /// paused-queue batch.
  bool isDisplayedCurrent({
    required int? displayedGeneration,
    required int? liveGeneration,
  }) =>
      displayedGeneration == null ||
      liveGeneration == null ||
      displayedGeneration == liveGeneration;

  bool hasRetiredPointer(int? liveGeneration) {
    if (_downGenerations.isEmpty) return false;
    return _downGenerations.values.any((gen) => gen != liveGeneration);
  }

  void handlePointerDown(
    PointerDownEvent event, {
    required bool ready,
    required int? displayedGeneration,
    required int? liveGeneration,
  }) {
    if (!ready ||
        !isDisplayedCurrent(
          displayedGeneration: displayedGeneration,
          liveGeneration: liveGeneration,
        )) {
      _blockedPointers.add(event.pointer);
      _downGenerations.remove(event.pointer);
    } else {
      _blockedPointers.remove(event.pointer);
      _downGenerations[event.pointer] = displayedGeneration ?? liveGeneration;
    }
  }

  void handlePointerUp(
    PointerUpEvent event, {
    required int? liveGeneration,
  }) {
    final blocked = _blockedPointers.remove(event.pointer);
    final hadGeneration = _downGenerations.containsKey(event.pointer);
    final downGeneration = _downGenerations.remove(event.pointer);
    final retired = hadGeneration && downGeneration != liveGeneration;
    if (blocked || retired) {
      _suppressNextTap = true;
      scheduleMicrotask(() => _suppressNextTap = false);
    }
  }

  void handlePointerCancel(PointerCancelEvent event) {
    _blockedPointers.remove(event.pointer);
    _downGenerations.remove(event.pointer);
  }

  bool allowActivation({
    required bool ready,
    required int? displayedGeneration,
    required int? liveGeneration,
    required bool fromPointer,
  }) {
    if (!ready ||
        !isDisplayedCurrent(
          displayedGeneration: displayedGeneration,
          liveGeneration: liveGeneration,
        )) {
      return false;
    }
    if (fromPointer &&
        (_suppressNextTap ||
            _blockedPointers.isNotEmpty ||
            hasRetiredPointer(liveGeneration))) {
      return false;
    }
    return true;
  }

  void reset() {
    _blockedPointers.clear();
    _downGenerations.clear();
    _suppressNextTap = false;
  }
}

/// Wraps a queue-resume control in an independent button [Semantics] node whose
/// element — and therefore platform [SemanticsNode.id] — rotates whenever
/// [scope] or [generation] changes, while grafting [child] across the swap via
/// a [GlobalKey] so keyboard focus stays intact.
///
/// Same-batch revision refreshes keep the same [scope] and [generation], so the
/// node ID remains stable. Once a confirmed pause end advances [generation] or
/// the session [scope] changes, the old [SemanticsNode] is disposed and any
/// delayed platform `SemanticsActionEvent` targeting its ID is discarded by
/// Flutter's `SemanticsOwner`.
class QueueResumeSemanticsTarget extends StatefulWidget {
  const QueueResumeSemanticsTarget({
    super.key,
    required this.scope,
    required this.generation,
    required this.enabled,
    required this.label,
    required this.onTap,
    this.onLongPress,
    required this.child,
  });

  final String? scope;
  final int? generation;
  final bool enabled;
  final String label;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final Widget child;

  @override
  State<QueueResumeSemanticsTarget> createState() =>
      _QueueResumeSemanticsTargetState();
}

class _QueueResumeSemanticsTargetState
    extends State<QueueResumeSemanticsTarget> {
  final GlobalKey _childKey = GlobalKey();

  @override
  Widget build(BuildContext context) {
    final semanticKey = widget.scope == null && widget.generation == null
        ? null
        : ValueKey<(String?, int?)>((widget.scope, widget.generation));
    return Semantics(
      key: semanticKey,
      container: true,
      button: true,
      enabled: widget.enabled,
      label: widget.label,
      onTap: widget.onTap,
      onLongPress: widget.onLongPress,
      excludeSemantics: true,
      child: KeyedSubtree(key: _childKey, child: widget.child),
    );
  }
}
