import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// Activation keys that trigger focused pause-queue resume buttons.
bool isQueueResumeActivationKey(LogicalKeyboardKey key) =>
    key == LogicalKeyboardKey.enter ||
    key == LogicalKeyboardKey.numpadEnter ||
    key == LogicalKeyboardKey.space;

/// Shared keyboard activation policy for every queue-resume control.
///
/// Accepts only a fresh, non-synthesized [KeyDownEvent] on Enter, Numpad
/// Enter, or Space. Consumes auto-repeat, synthesized, and key-up events on
/// those keys so a held key cannot trigger a later pause batch or leak into
/// ancestor shortcuts.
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
