import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'package:agentkib_client/agentkib_client.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollDirection;
import 'package:flutter/services.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import '../core/providers.dart';
import '../core/reason_codes.dart';
import '../account/computer_names.dart';
import '../core/strings.dart';
import '../files/files_screen.dart';
import '../history/history_search_screen.dart';
import '../ui/web_page_links.dart';
import '../ui/app_theme.dart';
import '../ui/chrome.dart' show AppScrollEdgeEffect, appNavigationBar;
import '../ui/common.dart';
import '../ui/compaction_boundary.dart';
import '../ui/duo_layout.dart';
import '../ui/file_rows.dart';
import '../ui/form_fields.dart';
import '../ui/group.dart';
import '../ui/markdown.dart';
import '../ui/agent_identity.dart';
import '../ui/question_card.dart';
import '../ui/status_tag.dart';
import '../ui/toast.dart';
import '../ui/tool_activity.dart';
import '../ui/turn_cards.dart';
import 'advanced_screen.dart' show SessionSettingsPanel, composerModelDisplay;
import 'conversation_controller.dart';
import 'outcome_status_slot.dart';
import 'chat_composer.dart';
import 'composer_attachments.dart';
import 'composer_writer_lock.dart';
import 'conversation_controls.dart';
import 'conversation_menu.dart';
import 'conversation_header.dart';
import 'slash_command_menu.dart';
import 'tool_details.dart';
import 'conversation_status.dart';
import 'request_prompts.dart';
import 'conversation_state_store.dart';
import 'file_references.dart';
import 'turn_summary.dart';
import '../ui/tokens.dart';
import 'interaction_screen.dart';
import 'message_images.dart';
import 'photo_picking.dart';
import 'photo_uploads.dart';
import 'policy_labels.dart';
import 'queue_dock.dart';
import 'sent_attachments.dart';
import 'session_status_slot.dart';
import 'subagents.dart';
import 'usage_limit_notice.dart';
import 'user_message_fold.dart';
import 'worker_report_card.dart';
import 'conversation_scroll.dart';
import 'read_state_repository.dart';
export 'interaction_screen.dart';

const _maxConversationReadingWidth = 720.0;
const _transcriptGutter = 16.0;
const _floatingControlGutter = 12.0;

/// Opens a conversation created a moment ago together with the message the
/// person wrote for it and the images they chose to send with it.
class ConversationLaunch {
  const ConversationLaunch(
    this.session, {
    required this.firstMessage,
    this.firstImages = const [],
  });
  final SessionSummary session;
  final String firstMessage;
  final List<XFile> firstImages;
}

class ConversationScreen extends ConsumerStatefulWidget {
  const ConversationScreen({
    super.key,
    required this.session,
    this.firstMessage,
    this.firstImages = const [],
    this.initialDraft,
    this.reviewState,
    this.focusInteraction = false,
  });
  final SessionSummary session;

  /// Sent once, as soon as the new conversation can send, unless the person
  /// edits it first. It stays in the composer as the draft otherwise.
  final String? firstMessage;

  /// Uploaded as soon as the new conversation takes files, then sent with
  /// [firstMessage]. If one does not upload, nothing is sent: the message and
  /// the images that did upload stay in the composer.
  final List<XFile> firstImages;

  /// Draft typed while connecting in place; preserved into the composer
  /// without auto-sending.
  final String? initialDraft;
  final ConversationReadState? reviewState;
  final bool focusInteraction;
  @override
  ConsumerState<ConversationScreen> createState() => _ConversationScreenState();
}

class _ConversationScreenState extends ConsumerState<ConversationScreen>
    with WidgetsBindingObserver {
  late final ConversationController controller;
  late final ConversationControls controls;
  late final ConversationStateStore stateStore;
  late final ReadStateRepository _reading;
  late final VoidCallback _releaseReading;
  bool _readScheduled = false, _readForeground = true;
  bool _preparingReading = false, _readingAcknowledging = false;
  String? _readingProofVersion, _readingProofResultId;
  List<ConversationItem> _readingProofEvents = const [];
  final _attemptedReadingResults = <String>{};
  Timer? _readingRetryTimer, _readingWriteCooldown;
  ({ConversationReadState state, Object scope})? _pendingReadAck;
  static const _readingWriteInterval = Duration(seconds: 5);
  int _readingRetryAttempts = 0;
  Duration _readingRetryElapsed = Duration.zero;
  static const _readRetryFirstDelay = Duration(milliseconds: 400);
  static const _readRetryMaxDelay = Duration(seconds: 8);
  static const _readRetryMaxAttempts = 11;
  static const _readRetryWindow = Duration(seconds: 70);
  final composer = TextEditingController();
  late final ScrollController scroll;
  final _viewport = GlobalKey();
  final _headerKey = GlobalKey();
  final _footerKey = GlobalKey();
  final _footerControlsKey = GlobalKey();
  FocusNode? _activityRequestFocus;
  bool _focusedActivityRequest = false;
  double _headerHeight = 48, _footerHeight = 0, _footerControlsHeight = 0;
  bool _footerMeasureScheduled = false;
  bool _reconnecting = false, _resumingDelegation = false;
  final _messageKeys = <String, GlobalKey>{};
  bool _restoring = false, _adjustingScroll = false;
  bool _captureScheduled = false, _bottomScheduled = false;
  int? _changeFrame;
  bool _nearBottom = true, _awayFromBottom = false;
  bool _bottomDistanceScheduled = false;
  Offset? _keyboardDragStart;
  bool _composerExpanded = false;

  /// 手指正在拖动会话，或松手后仍在惯性滚动。跟随最新消息要等它停下：
  /// 懒加载列表在拖动时几乎每帧都会重估长度，这时跳到底部会打断拖动，
  /// 离底部不到跟随阈值时就再也拖不上去。
  bool get _userScrolling =>
      scroll.hasClients &&
      scroll.position.userScrollDirection != ScrollDirection.idle;
  int _itemCount = 0;
  int _draftPresentation = 0;
  Map<String, String> _content = {};
  String _stream = '';
  List<ConversationItem>? _transcriptItems;
  String _dockedQuestionKey = '';
  List<_TranscriptBlock> _transcriptBlocks = const [];
  // A new page starts its own connection even when it reuses cached history.
  bool _hasConnected = false;
  bool _disconnectPending = false;
  bool _showDisconnectDot = false;
  Timer? _disconnectTimer;
  (int, int?, String?)? _draftMenuSnapshot;

  /// `/` 菜单：主动关掉菜单的那条草稿，草稿再变化即重新打开（对应 web 端的
  /// Escape 关闭）。手机端没有 Escape，所以空格结尾或完成的草稿让 slashCommandQuery
  /// 返回 null 自然关闭，重新键入 `/` 再打开。
  String? _slashDismissed;

  /// 被拒命令的说明：草稿仍等于被拒的那条时显示，草稿一变就隐藏。
  String? _commandNoticeDraft, _commandNoticeReason;

  /// Folded tool runs the person opened, by the first call's ID.
  final _expandedTools = <String>{};

  /// Context usage stays current for the Details page.
  final _usage = ContextUsageWatch();

  /// The person pressed stop, or send, and the request is under way. Other
  /// requests, such as an approval, leave the button without progress.
  bool _stopping = false, _sending = false;
  bool _awaitingPostStopSettlement = false;
  int _stopGuardResetCount = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    stateStore = ref.read(conversationStateProvider);
    // The conversation this one replaces may still be on screen. Its page
    // hears that its stream closed after this frame, not while this page is
    // being built.
    controller = stateStore.acquire(widget.session, exclusive: false);
    if (widget.reviewState != null) controller.readingPosition.reset();
    _reading = ref.read(readStateProvider);
    _reading.addListener(_readChanged);
    _releaseReading = _reading.observe(widget.session.id);
    controls = ConversationControls(controller);
    controls.addListener(_controlsChanged);
    scroll = ScrollController(
      initialScrollOffset: controller.readingPosition.followLatest
          ? 0
          : controller.readingPosition.scrollOffset,
    );
    final first = widget.firstMessage?.trim() ?? '';
    final initialDraft = widget.initialDraft ?? '';
    if (first.isNotEmpty && controller.draftText.trim().isEmpty) {
      controller.updateDraft(first);
    } else if (initialDraft.isNotEmpty && controller.draftText.isEmpty) {
      controller.updateDraft(initialDraft);
    }
    composer.text = controller.draftText;
    _nearBottom = controller.readingPosition.followLatest;
    _restoring = !_nearBottom && controller.items.isNotEmpty;
    _itemCount = controller.items.length;
    _draftPresentation = controller.draftPresentationRevision;
    final resuming = controller.suspended;
    controller.addListener(_changed);
    _observeConnection();
    composer.addListener(() => controller.updateDraft(composer.text));
    scroll.addListener(() {
      if (!scroll.hasClients) return;
      _updateBottomDistance();
      if (!_adjustingScroll && !_restoring) {
        _nearBottom = scroll.position.extentAfter < conversationBottomThreshold;
        _scheduleCapture();
        _scheduleReadCheck();
      }
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      stateStore.releaseOthers(controller);
      _restoreReading(initial: true);
      // The queue's length shows in the "More" menu; the capabilities it
      // depends on arrive with the conversation.
      unawaited(
        (resuming ? _resume() : controller.initialize()).then(
          (_) => mounted ? controls.load(capabilities: false) : null,
        ),
      );
      if (widget.firstImages.isNotEmpty) {
        unawaited(_uploadFirstImages(first));
      } else if (first.isNotEmpty) {
        _sendFirstMessage(first);
      }
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _scheduleReadCheck();
  }

  void _readChanged() {
    if (!mounted) return;
    setState(() {});
    _scheduleReadCheck();
  }

  bool get _isAtBottom =>
      scroll.hasClients &&
      scroll.position.extentAfter < conversationBottomThreshold;

  bool _canCheckReading() {
    if (!mounted ||
        !_readForeground ||
        ModalRoute.of(context)?.isCurrent != true ||
        !_reading.current ||
        !controller.valid ||
        controller.suspended ||
        controller.loading ||
        controller.error != null ||
        !controller.connected ||
        !_isAtBottom) {
      return false;
    }
    final visibleBounds = _visibleTranscriptBounds();
    return visibleBounds != null && visibleBounds.height > 0;
  }

  static bool _sameReadResult(
    ConversationReadState before,
    ConversationReadState after,
  ) {
    final left = before.latestResult, right = after.latestResult;
    return before.source == after.source &&
        before.firstUnread?['type'] == after.firstUnread?['type'] &&
        left?.id == right?.id &&
        left?.turnId == right?.turnId &&
        left?.itemId == right?.itemId &&
        left?.outcome == right?.outcome &&
        left?.completedAt == right?.completedAt;
  }

  static String _readResultKey(ConversationReadState reading) =>
      '${reading.source}:${reading.latestResult?.id ?? 'threadStart'}';

  bool _historyMatchesProof(List<ConversationItem> displayed) {
    if (_readingProofEvents.isEmpty) return displayed.isEmpty;
    if (displayed.isEmpty ||
        displayed.last.id != _readingProofEvents.last.id) {
      return false;
    }
    final byId = {for (final item in displayed) item.id: item.json};
    for (final item in _readingProofEvents) {
      if (!sameJson(byId[item.id], item.json)) return false;
    }
    return true;
  }

  bool _historyContinuesAfterResult(
    List<ConversationItem> events,
    ConversationResult result,
    String? activeTurnId,
  ) {
    final completedAt = result.completedAt;
    if (completedAt == null ||
        (activeTurnId != null && activeTurnId == result.turnId)) {
      return false;
    }
    return events.any(
      (event) =>
          event.kind == 'user-message' &&
          event.turnId != null &&
          event.turnId != result.turnId &&
          event.timestamp != null &&
          event.timestamp!.isAfter(completedAt),
    );
  }

  /// Foreground at the bottom of currently rendered history covers all
  /// completed results already rendered, without requiring scrolling back
  /// through earlier replies; it never covers a newer result absent from
  /// rendered history.
  bool _historyCoversReading(ConversationReadState reading) {
    if (!_historyMatchesProof(controller.items)) return false;
    final result = reading.latestResult;
    if (result == null) {
      if (!reading.emptyThreadUnread) return false;
      if (controller.items.isEmpty) {
        return controller.nextCursor == null &&
            controller.visibleStreamText.isEmpty &&
            controller.live?.status == 'idle';
      }
      return true;
    }
    final activeTurnId = controller.live?.status != 'idle'
        ? (controller.live?.transcriptTurnId ?? controller.live?.turnId)
        : null;
    if (activeTurnId != null && activeTurnId == result.turnId) return false;
    final items = _readingProofEvents;
    if (result.itemId != null) {
      if (items.any((item) => item.id == result.itemId)) return true;
      return _historyContinuesAfterResult(items, result, activeTurnId);
    }
    if (result.turnId != null) {
      if (items.any((item) => item.turnId == result.turnId)) return true;
      return _historyContinuesAfterResult(items, result, activeTurnId);
    }
    return _historyContinuesAfterResult(items, result, activeTurnId);
  }

  void _cancelReadingRetryTimer() {
    _readingRetryTimer?.cancel();
    _readingRetryTimer = null;
  }

  void _resetReadingRetry() {
    _cancelReadingRetryTimer();
    _readingRetryAttempts = 0;
    _readingRetryElapsed = Duration.zero;
  }

  void _clearReadingProof() {
    _readingProofVersion = null;
    _readingProofResultId = null;
    _readingProofEvents = const [];
  }

  void _scheduleReadingRetry() {
    if (!_canCheckReading()) {
      _cancelReadingRetryTimer();
      return;
    }
    if (_readingRetryTimer?.isActive == true) return;
    if (_readingRetryAttempts >= _readRetryMaxAttempts) return;
    final shift = _readingRetryAttempts > 5 ? 5 : _readingRetryAttempts;
    var delay = Duration(
      milliseconds: math.min(
        _readRetryMaxDelay.inMilliseconds,
        _readRetryFirstDelay.inMilliseconds << shift,
      ),
    );
    final hostBackoff = controller.client.requestBackoffRemaining;
    if (hostBackoff > delay) delay = hostBackoff;
    if (_readingRetryElapsed + delay > _readRetryWindow) return;
    _readingRetryAttempts++;
    _readingRetryElapsed += delay;
    _readingRetryTimer = Timer(delay, () {
      _readingRetryTimer = null;
      if (!_canCheckReading()) return;
      _clearReadingProof();
      unawaited(_prepareReadingSnapshot());
    });
  }

  /// The footer is transparent but its controls can obscure a result. Reading
  /// receipts and saved anchors use only the unobstructed part of the viewport.
  Rect? _visibleTranscriptBounds() {
    final viewport = _viewport.currentContext?.findRenderObject();
    final footer = _footerKey.currentContext?.findRenderObject();
    final header = _headerKey.currentContext?.findRenderObject();
    if (viewport is! RenderBox ||
        footer is! RenderBox ||
        !viewport.attached ||
        !footer.attached ||
        !viewport.hasSize ||
        !footer.hasSize) {
      return null;
    }
    final bounds = viewport.localToGlobal(Offset.zero) & viewport.size;
    final headerBottom = header is RenderBox && header.attached && header.hasSize
        ? header.localToGlobal(Offset(0, header.size.height)).dy
        : bounds.top;
    final top = math.max(bounds.top, headerBottom);
    final footerTop = footer.localToGlobal(Offset.zero).dy;
    return Rect.fromLTRB(
      bounds.left,
      top,
      bounds.right,
      math.max(top, math.min(bounds.bottom, footerTop)),
    );
  }

  Future<void> _prepareReadingSnapshot() async {
    if (_preparingReading || _readingAcknowledging || !_canCheckReading()) {
      return;
    }
    _preparingReading = true;
    var shouldRetry = false;
    try {
      final first = await _reading.refresh(widget.session.id);
      if (!_canCheckReading()) return;
      final firstError = _reading.error(widget.session.id);
      if (firstError != null) {
        if (isTemporaryReadStateError(firstError)) shouldRetry = true;
        return;
      }
      if (first == null) return;
      if (!first.unread && first.current) {
        _resetReadingRetry();
        return;
      }
      if (!first.canAutoAcknowledge) {
        // Host says temporarily unconfirmable (canAcknowledge: false, empty
        // version, stale, or unknown): retry with backoff without consuming
        // this result's auto-ack opportunity.
        shouldRetry = true;
        return;
      }
      final page = await controller.readLatestForReceipt();
      if (page == null || !_canCheckReading()) return;
      final last = await _reading.refresh(widget.session.id, force: true);
      if (!_canCheckReading()) return;
      final lastError = _reading.error(widget.session.id);
      if (lastError != null) {
        if (isTemporaryReadStateError(lastError)) shouldRetry = true;
        return;
      }
      if (last == null) return;
      if (!last.unread && last.current) {
        _resetReadingRetry();
        return;
      }
      if (!last.canAutoAcknowledge ||
          first.version != last.version ||
          !_sameReadResult(first, last)) {
        shouldRetry = true;
        return;
      }
      // The visible history was loaded between two identical authoritative
      // snapshots. Cached item IDs and a live connection alone cannot ACK.
      _readingProofVersion = last.version;
      _readingProofResultId = last.latestResult?.id;
      _readingProofEvents = page.events;
    } catch (error) {
      if (isTemporaryReadStateError(error)) shouldRetry = true;
    } finally {
      _preparingReading = false;
      if (mounted) {
        if (_readingProofVersion != null) {
          setState(() {});
          _scheduleReadCheck();
        } else if (shouldRetry) {
          _scheduleReadingRetry();
        }
      }
    }
  }

  void _queueAcknowledgement(ConversationReadState reading, String resultKey) {
    // Only called with proof for the visible result. The newest verified
    // result covers the preceding results in the same conversation.
    if (_readingWriteCooldown != null) {
      _pendingReadAck = (state: reading, scope: _reading.scopeIdentity);
      return;
    }
    _pendingReadAck = null;
    _readingWriteCooldown = Timer(_readingWriteInterval, () {
      _readingWriteCooldown = null;
      if (_pendingReadAck != null) _scheduleReadCheck();
    });
    unawaited(_acknowledgeReading(reading, resultKey));
  }

  void _flushPendingReadAck() {
    final pending = _pendingReadAck;
    _pendingReadAck = null;
    if (pending == null ||
        _readingAcknowledging ||
        !_readForeground ||
        !_reading.current ||
        pending.scope != _reading.scopeIdentity ||
        !controller.valid ||
        !controller.connected ||
        controller.suspended) {
      return;
    }
    final current = _reading.state(widget.session.id);
    if (current != null &&
        current.version == pending.state.version &&
        _sameReadResult(current, pending.state)) {
      unawaited(_reading.acknowledge(widget.session.id, pending.state));
    }
  }

  Future<void> _acknowledgeReading(
    ConversationReadState reading,
    String resultKey,
  ) async {
    _attemptedReadingResults.add(resultKey);
    _readingAcknowledging = true;
    try {
      final outcome = await _reading.acknowledge(widget.session.id, reading);
      if (!mounted) return;
      switch (outcome) {
        case ReadAckOutcome.acknowledged:
          _resetReadingRetry();
        case ReadAckOutcome.retryable:
          _attemptedReadingResults.remove(resultKey);
          _clearReadingProof();
          _scheduleReadingRetry();
        case ReadAckOutcome.conflict:
          final next = _reading.state(widget.session.id);
          if (next != null &&
              next.source == reading.source &&
              next.unread &&
              next.firstUnread?['type'] != 'threadStart' &&
              next.version != reading.version) {
            _attemptedReadingResults.remove(resultKey);
            _clearReadingProof();
            _scheduleReadingRetry();
          }
        case ReadAckOutcome.uncertain || ReadAckOutcome.ignored:
          break;
      }
    } finally {
      _readingAcknowledging = false;
      if (mounted) _scheduleReadCheck();
    }
  }

  void _scheduleReadCheck() {
    if (_readScheduled) return;
    _readScheduled = true;
    WidgetsBinding.instance.ensureVisualUpdate();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _readScheduled = false;
      if (!_canCheckReading()) {
        _cancelReadingRetryTimer();
        return;
      }
      final reading = _reading.state(widget.session.id);
      if (reading == null) {
        if (_reading.supported &&
            !_preparingReading &&
            _readingRetryTimer == null) {
          unawaited(_prepareReadingSnapshot());
        }
        return;
      }
      if (!reading.unread && reading.current) {
        _resetReadingRetry();
        return;
      }
      final resultKey = _readResultKey(reading);
      if (_attemptedReadingResults.contains(resultKey) ||
          _readingAcknowledging) {
        return;
      }
      if (!reading.canAutoAcknowledge) {
        if (!_preparingReading && _readingRetryTimer == null) {
          _scheduleReadingRetry();
        }
        return;
      }
      if (_readingProofVersion != reading.version ||
          _readingProofResultId != reading.latestResult?.id) {
        if (!_preparingReading && _readingRetryTimer == null) {
          unawaited(_prepareReadingSnapshot());
        }
        return;
      }
      if (_historyCoversReading(reading)) {
        _queueAcknowledgement(reading, resultKey);
      } else if (!_preparingReading && _readingRetryTimer == null) {
        _scheduleReadingRetry();
      }
    });
  }

  void _scheduleCapture() {
    if (_captureScheduled) return;
    _captureScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _captureScheduled = false;
      if (mounted) _captureReading();
    });
  }

  void _captureReading() {
    if (!scroll.hasClients ||
        !controller.valid ||
        _restoring ||
        _adjustingScroll) {
      return;
    }
    final position = controller.readingPosition;
    position.followLatest = _nearBottom;
    position.scrollOffset = scroll.offset;
    position.historyCacheEpoch = controller.history.historyCacheEpoch;
    if (_nearBottom) {
      position.itemId = null;
      return;
    }
    final bounds = _visibleTranscriptBounds();
    if (bounds == null || bounds.height <= 0) return;
    final top = bounds.top;
    for (final item in controller.items) {
      final id = controller.messagePresentationId(item);
      final render = _messageKeys[id]?.currentContext?.findRenderObject();
      if (render is! RenderBox || !render.hasSize) continue;
      final offset = render.localToGlobal(Offset.zero).dy - top;
      if (offset + render.size.height > 0 && offset < bounds.height) {
        position.itemId = item.id;
        position.viewportOffset = offset;
        break;
      }
    }
  }

  void _restoreReading({bool initial = false}) {
    if (!mounted || !scroll.hasClients || !controller.valid) return;
    final position = controller.readingPosition;
    final anchorId = position.itemId;
    final anchor = anchorId == null
        ? null
        : controller.items.where((item) => item.id == anchorId).firstOrNull;
    if (position.historyCacheEpoch != null &&
            position.historyCacheEpoch !=
                controller.history.historyCacheEpoch ||
        anchorId != null && anchor == null) {
      position.reset();
      _nearBottom = true;
    }
    if (position.followLatest) {
      _restoring = false;
      _bottom(animated: false);
      return;
    }
    if (initial) {
      _adjustingScroll = true;
      scroll.jumpTo(
        position.scrollOffset.clamp(0, scroll.position.maxScrollExtent),
      );
      _adjustingScroll = false;
      WidgetsBinding.instance.addPostFrameCallback((_) => _restoreReading());
      return;
    }
    final key = anchor == null ? null : controller.messagePresentationId(anchor);
    final render = _messageKeys[key]?.currentContext
        ?.findRenderObject();
    final bounds = _visibleTranscriptBounds();
    if (render is RenderBox && render.hasSize && bounds != null) {
      final actual = render.localToGlobal(Offset.zero).dy - bounds.top;
      _adjustingScroll = true;
      scroll.jumpTo(
        (scroll.offset + actual - position.viewportOffset).clamp(
          0,
          scroll.position.maxScrollExtent,
        ),
      );
      _adjustingScroll = false;
    }
    _restoring = false;
  }

  SessionConnectionStatus? get _connectionStatus {
    if (!_showDisconnectDot) return null;
    if (controller.host.hasRepeatedConnectionFailures) {
      return SessionConnectionStatus.computerOffline;
    }
    return _hasConnected
        ? SessionConnectionStatus.interrupted
        : SessionConnectionStatus.connecting;
  }

  void _observeConnection() {
    if (controller.connected) _hasConnected = true;
    final availability = controller.composerAvailability;
    final disconnected =
        controller.valid &&
        controller.shouldReportConnectionLoss &&
        (controller.relayConnectionInterrupted ||
            availability == ComposerAvailability.reconnecting ||
            (controller.connectionRestoring &&
                (_hasConnected ||
                    controller.client.routeState ==
                        ConnectionRouteState.recovering)));
    if (disconnected == _disconnectPending) return;
    _disconnectPending = disconnected;
    _showDisconnectDot = false;
    _disconnectTimer?.cancel();
    _disconnectTimer = disconnected
        ? Timer(ConversationStatusStrip.settleDelay, () {
            if (mounted) setState(() => _showDisconnectDot = true);
          })
        : null;
  }

  void _controlsChanged() {
    if (!mounted) return;
    _changeFrame ??= WidgetsBinding.instance.scheduleFrameCallback((_) {
      _changeFrame = null;
      if (mounted) _applyChange();
    });
  }

  bool _canResumeDelegation(SessionOrchestration? role) {
    final device = controller.host.access?.device;
    if (!controller.valid ||
        controller.client.connection.isLan ||
        !controller.canControl ||
        device == null ||
        device.accessMode != 'full' ||
        !device.send ||
        !device.manage ||
        !device.advancedControl) {
      return false;
    }
    if (role?.reason == 'approval-permission-required' && !device.approve) {
      return false;
    }
    return true;
  }

  Future<void> _retryConnection() async {
    if (_reconnecting || !controller.valid) return;
    setState(() => _reconnecting = true);
    try {
      await controller.host.ensureConnected();
      if (!mounted || !controller.valid) return;
      await controller.resume(preserveLive: true);
      if (mounted && controller.valid) {
        unawaited(controls.load(capabilities: false));
      }
    } catch (_) {
      // Host and controller keep their own connection errors; Slot A stays
      // offline so the user can retry again without duplicating dialogs.
    } finally {
      if (mounted) setState(() => _reconnecting = false);
    }
  }

  Future<void> _resumeDelegation() async {
    final role = _catalogEntry()?.orchestration ?? widget.session.orchestration;
    if (_resumingDelegation || !_canResumeDelegation(role)) return;
    setState(() => _resumingDelegation = true);
    try {
      await controller.client.manageProjectAgent(widget.session.id, 'resume');
      if (!mounted || !controller.valid) return;
      unawaited(controller.host.refresh(background: true));
    } catch (e) {
      if (!mounted) return;
      if (e is ApiException && e.outcomeUnknown) {
        // Never auto-replay an unknown mutation; reconcile via read-only refresh.
        unawaited(controller.host.refresh(background: true));
      } else {
        final message = context.strings.errorText(e);
        await showPaneAwareAlert<void>(
          context: context,
          title: Text(context.strings.failed),
          content: Text(message),
          semanticLabel: message,
          actions: [
            LiquidGlassAlertAction<void>(
              value: null,
              label: context.strings.close,
              cancel: true,
            ),
          ],
        );
      }
    } finally {
      if (mounted) setState(() => _resumingDelegation = false);
    }
  }

  void _changed() {
    if (!mounted) return;
    // The status lives in a lazy transcript now; keep usage fresh even while
    // its tail is outside the viewport.
    _usage.observe(controller);
    _observeConnection();
    if (!controller.valid) {
      // Identity loss must remove the private body immediately, even when a
      // burst of text already queued a frame for this screen.
      _cancelChangeFrame();
      _transcriptItems = null;
      _dockedQuestionKey = '';
      _transcriptBlocks = const [];
      _applyChange();
      return;
    }
    // Network frames can arrive in a burst. Merge their display work at the
    // next frame's start, without delaying text by a fixed timer or rescanning
    // the complete transcript for every delta.
    _changeFrame ??= WidgetsBinding.instance.scheduleFrameCallback((_) {
      _changeFrame = null;
      if (mounted) _applyChange();
    });
  }

  void _cancelChangeFrame() {
    final frame = _changeFrame;
    _changeFrame = null;
    if (frame != null) WidgetsBinding.instance.cancelFrameCallbackWithId(frame);
  }

  void _applyChange() {
    if (_readingProofVersion != null && !_historyMatchesProof(controller.items)) {
      _clearReadingProof();
    }
    _scheduleReadCheck();
    if (!_nearBottom) _captureReading();
    if (!controller.valid) composer.clear();
    _syncDraftEditor();
    final newContent =
        controller.items.length != _itemCount ||
        _stream != controller.visibleStreamText ||
        controller.items.any(
          (item) =>
              _content.containsKey(item.id) &&
              _content[item.id] != item.content,
        );
    _itemCount = controller.items.length;
    _stream = controller.visibleStreamText;
    _content = {for (final item in controller.items) item.id: item.content};
    _checkPostStopSettlement();
    setState(() {});
    if (newContent &&
        _nearBottom &&
        !_restoring &&
        !controller.loadingMore &&
        !_userScrolling) {
      _bottom(animated: false);
    } else if (!_nearBottom) {
      // 新内容到达时保持正在读的那条不动；手指拖动时位置由手指决定。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!_userScrolling) _restoreReading();
      });
    }
  }

  void _bottom({bool animated = true}) {
    _nearBottom = true;
    _restoring = false;
    controller.readingPosition.followLatest = true;
    if (_bottomScheduled) return;
    _bottomScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _bottomScheduled = false;
      // The reader may have moved away after a layout change queued a follow.
      if (!mounted || !scroll.hasClients || !_nearBottom) return;
      if (animated && !reduceMotionOf(context)) {
        scroll.animateTo(
          scroll.position.maxScrollExtent,
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOut,
        );
      } else {
        _adjustingScroll = true;
        scroll.jumpTo(scroll.position.maxScrollExtent);
        _adjustingScroll = false;
      }
      _updateBottomDistance();
      _scheduleReadCheck();
    });
  }

  void _updateBottomDistance() {
    if (!mounted || !scroll.hasClients) return;
    final away =
        controller.valid &&
        scroll.position.extentAfter >= conversationBottomThreshold;
    if (away != _awayFromBottom) setState(() => _awayFromBottom = away);
  }

  void _scheduleBottomDistance() {
    if (_bottomDistanceScheduled) return;
    _bottomDistanceScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _bottomDistanceScheduled = false;
      _updateBottomDistance();
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_readForeground && state != AppLifecycleState.resumed) {
      // Flush a verified read before hidden/paused suspends the host route.
      _flushPendingReadAck();
      _readingWriteCooldown?.cancel();
      _readingWriteCooldown = null;
    }
    _readForeground = state == AppLifecycleState.resumed;
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached ||
        state == AppLifecycleState.hidden) {
      _cancelReadingRetryTimer();
      controller.suspend();
    }
    if (state == AppLifecycleState.resumed) {
      unawaited(
        _resume()
            .then((_) => _reading.refresh(widget.session.id))
            .whenComplete(_scheduleReadCheck),
      );
    }
  }

  Future<void> _resume() async {
    await controller.resume();
    if (!mounted || !controller.valid) return;
    // Refresh queue and schedule state alongside live/capabilities on
    // foreground return so passive Slot B states update automatically.
    unawaited(controls.load(capabilities: false));
    // Lifecycle recovery refreshes the display without repeating a receipt
    // whose outcome was unknown.
    _clearReadingProof();
    _resetReadingRetry();
    await _reading.refresh(widget.session.id);
    _scheduleReadCheck();
  }

  Future<void> _more() async {
    final offset = scroll.hasClients ? scroll.offset : 0.0;
    final extent = scroll.hasClients ? scroll.position.maxScrollExtent : 0.0;
    await controller.more();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && scroll.hasClients) {
        scroll.jumpTo(
          (offset + scroll.position.maxScrollExtent - extent).clamp(
            0.0,
            scroll.position.maxScrollExtent,
          ),
        );
      }
    });
  }

  /// A connection or receipt failure is already represented by the
  /// connection strip or the passive receipt card.
  bool _recoveryCovers(Object error) {
    final verifying =
        controller.pending.isNotEmpty ||
        controller.hasUncertainSend ||
        controller.hasUncertainInteraction;
    if (!controller.connectionRestoring && !verifying) {
      return false;
    }
    if (error is ApiException) {
      if (error.outcomeUnknown) return true;
      final s = context.strings;
      if (controller.connectionRestoring &&
          (error.code == 'request_failed' ||
              const {502, 503, 504}.contains(error.statusCode) &&
                  s.errorText(error) == s.requestFailed)) {
        return true;
      }
    }
    final category = ConnectionRouteFailureCategory.fromError(error);
    return category == ConnectionRouteFailureCategory.network ||
        category == ConnectionRouteFailureCategory.timeout;
  }

  String _conversationErrorText(AppLocalizations s, Object error) {
    final message = s.errorText(error);
    return message == s.requestFailed ? s.conversationRequestFailed : message;
  }

  bool _isInlineInteractionTerminal(Object error, {bool includeNotDelivered = false}) {
    if (error is! ApiException) return false;
    final interactionExpired =
        AgentKibRemoteContract.remoteErrorCodes['interactionExpired']!;
    final notDispatched =
        AgentKibRemoteContract.remoteControlOutcomes['notDispatched']!;
    return error.code == interactionExpired ||
        error.code == 'interaction_already_submitted' ||
        error.outcomeUnknown ||
        (includeNotDelivered && error.controlOutcome == notDispatched);
  }

  Future<T?> _performControl<T>(
    BuildContext context,
    Future<T> Function() action, {
    bool showError = true,
    bool Function(Object error)? suppressError,
  }) => perform(
    context,
    action,
    errorMessage: (error) {
      if (!showError) {
        controller.recordDraftFailure(error);
        return null;
      }
      if (suppressError?.call(error) == true) return null;
      return controller.relaySendFailure != null || _recoveryCovers(error)
          ? null
          : _conversationErrorText(context.strings, error);
    },
  );

  Widget? _conversationErrorNotice(BuildContext context) {
    final error = controller.error;
    if (error == null ||
        controller.relaySendFailure != null ||
        (controller.connectionRestoring && controller.client.supportsControl) ||
        _recoveryCovers(error)) {
      return null;
    }
    final s = context.strings;
    final resolved = resolveReasonCode(
      error,
      Localizations.localeOf(context),
      scope: ReasonScope.history,
    );
    if (resolved.recognized) {
      final canAct = !controller.acting && !controller.connectionRestoring;
      final VoidCallback? onAction = !canAct
          ? null
          : switch (resolved.action) {
              ReasonActionKind.refresh ||
              ReasonActionKind.retry => () => perform(context, _resume),
              ReasonActionKind.reconcile => () => perform(
                context,
                controller.reconcile,
              ),
              ReasonActionKind.searchAgain ||
              ReasonActionKind.reconnect ||
              ReasonActionKind.none => null,
            };
      return ErrorNotice(
        error,
        key: const ValueKey('conversation-reason-notice'),
        message: resolved.phrase,
        actionLabel: reasonActionLabel(resolved.action, s),
        retry: onAction,
      );
    }
    final message = _conversationErrorText(context.strings, error);
    return ErrorNotice(
      error,
      message: message,
      retry:
          controller.acting ||
              controller.connectionRestoring ||
              message == s.conversationRequestFailed
          ? null
          : () => perform(context, _resume),
    );
  }

  Widget? _historyWarningNotice(BuildContext context) {
    final raw = controller.historyWarnings
        .where(
          (code) =>
              code.isNotEmpty &&
              code !=
                  AgentKibRemoteContract
                      .remoteErrorCodes['antigravityAcpDisabled'],
        )
        .toList();
    if (raw.isEmpty) return null;
    final s = context.strings;
    final locale = Localizations.localeOf(context);
    final primary = raw.first;
    final hasLoadedItems = controller.items.isNotEmpty;
    final resolved = resolveReasonCode(
      ApiException(primary),
      locale,
      scope: ReasonScope.history,
    );
    final message = hasLoadedItems && isCachedHistoryWarning(primary)
        ? cachedHistoryWarningPhrase(locale)
        : resolved.phrase;
    final VoidCallback? onAction = controller.acting
        ? null
        : switch (resolved.action) {
            ReasonActionKind.refresh ||
            ReasonActionKind.retry => () => perform(context, _resume),
            ReasonActionKind.reconcile => () => perform(
              context,
              controller.reconcile,
            ),
            ReasonActionKind.searchAgain ||
            ReasonActionKind.reconnect ||
            ReasonActionKind.none => null,
          };
    return ErrorNotice(
      primary,
      key: const ValueKey('conversation-history-warning'),
      message: message,
      actionLabel: reasonActionLabel(resolved.action, s),
      retry: onAction,
    );
  }

  void _syncDraftEditor() {
    if (_draftPresentation == controller.draftPresentationRevision) return;
    _draftPresentation = controller.draftPresentationRevision;
    final text = controller.draftText;
    if (composer.text == text) return;
    composer.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
  }

  Future<void> _send() async {
    final text = composer.text;
    await _performControl(context, () {
      final command = controller.send(text);
      _syncDraftEditor();
      if (_nearBottom) _bottom();
      return command;
    }, showError: false);
  }

  Future<void> _submitAlternative(String operation) async {
    final text = composer.text;
    final snapshot = _draftMenuSnapshot;
    _draftMenuSnapshot = null;
    if (!mounted || !controller.valid) return;
    await _performControl(context, () {
      // A menu selection belongs to the turn/revision shown when it opened.
      // Never silently apply a stale choice to a newer execution state.
      if (snapshot == null ||
          snapshot.$1 != controller.host.generation ||
          snapshot.$2 != controller.live?.revision ||
          snapshot.$3 != controller.live?.turnId ||
          !controller.canSubmitDraft(operation) ||
          !controller.validDraft(text) ||
          !_hasDraftContent) {
        throw const ApiException(
          'operation_unavailable',
          controlOutcome: 'not-dispatched',
        );
      }
      final command = controller.submitDraft(operation, text);
      _syncDraftEditor();
      if (_nearBottom) _bottom();
      return command;
    }, showError: false);
  }

  /// The "+" menu: a file, a photo or a new one from the camera, workspace
  /// resources and a history reference. What the computer has not granted
  /// stays disabled in the menu.
  bool get _canOpenGoal {
    final device = controller.host.access?.device;
    return controller.valid &&
        device?.accessMode == 'full' &&
        device?.advancedControl == true &&
        controls.goalReadable;
  }

  Future<void> _add(BuildContext anchor) async {
    final s = context.strings;
    final plan = _plan;
    final resources = controller.capabilities?.allows('resources') == true;
    final history = controller.host.access?.historySearch == true;
    final choice = await showLiquidGlassMenu<String>(
      context: context,
      anchorContext: anchor,
      semanticLabel: s.attach,
      fitContent: true,
      items: [
        LiquidGlassMenuItem(
          value: 'add-file',
          label: s.pickFile,
          icon: Icons.insert_drive_file_outlined,
          sfSymbol: 'doc',
          enabled: controller.canUploadFiles,
        ),
        LiquidGlassMenuItem(
          value: 'add-photo',
          label: s.photo,
          icon: Icons.image_outlined,
          sfSymbol: 'photo',
          enabled: controller.canUploadImages,
        ),
        LiquidGlassMenuItem(
          value: 'add-camera',
          label: s.takePhoto,
          icon: Icons.photo_camera_outlined,
          sfSymbol: 'camera',
          enabled: controller.canUploadImages,
        ),
        LiquidGlassMenuItem(
          value: 'section:context',
          label: '',
          displayInline: true,
          children: [
            LiquidGlassMenuItem(
              value: 'add-resources',
              label: s.workspaceResources,
              icon: Icons.account_tree_outlined,
              sfSymbol: 'folder',
              enabled: resources && controller.canControl,
            ),
            LiquidGlassMenuItem(
              value: 'add-history',
              label: s.referenceHistory,
              icon: Icons.history,
              sfSymbol: 'clock.arrow.circlepath',
              enabled: history && controller.valid,
            ),
          ],
        ),
        LiquidGlassMenuItem(
          value: 'section:modes',
          label: '',
          displayInline: true,
          children: [
            LiquidGlassMenuItem(
              value: 'add-plan',
              label: s.planChip,
              icon: Icons.rule_outlined,
              sfSymbol: 'checklist',
              enabled: plan.available,
              selected: plan.on,
            ),
            LiquidGlassMenuItem(
              value: 'add-goal',
              label: s.goals,
              icon: Icons.track_changes,
              sfSymbol: 'target',
              enabled: _canOpenGoal,
            ),
          ],
        ),
      ],
    );
    if (!mounted || !controller.valid || choice == null) return;
    switch (choice) {
      case 'add-plan':
        if (_plan.available && _plan.on == plan.on) await _setPlan(!plan.on);
      case 'add-goal':
        if (!_canOpenGoal || !mounted) return;
        await controls.openGoal(context);
      case 'add-file':
        if (!controller.canUploadFiles) return;
        final result = await perform(
          context,
          () =>
              FilePicker.pickFiles(withReadStream: true, allowMultiple: false),
        );
        if (!mounted || !controller.valid || result == null) return;
        for (final file in result.files) {
          final mime = attachmentMime(file.name);
          final path = file.path;
          final bytes = file.bytes;
          String? imageFilePath;
          Uint8List? thumbBytes;
          AttachmentContentPreview? contentPreview;
          if (path != null && File(path).existsSync()) {
            if (mime.startsWith('image/')) {
              imageFilePath = path;
            } else {
              contentPreview = await loadAttachmentContentPreviewFromPath(
                path,
                name: file.name,
                mime: mime,
              );
            }
            if (!mounted || !controller.valid) return;
            await controller.startUpload(
              file.name,
              mime,
              openStream: () => File(path).openRead(),
              size: file.size,
              previewFilePath: imageFilePath,
              contentPreview: contentPreview,
            );
          } else if (bytes != null) {
            if (mime.startsWith('image/')) {
              thumbBytes = await buildAttachmentImageThumbnailBytes(bytes);
            } else {
              contentPreview = buildAttachmentContentPreviewFromBytes(
                bytes,
                name: file.name,
                mime: mime,
              );
            }
            if (!mounted || !controller.valid) return;
            await controller.startUpload(
              file.name,
              mime,
              openStream: () => Stream<List<int>>.value(bytes),
              size: file.size,
              previewBytes: thumbBytes,
              contentPreview: contentPreview,
            );
          } else if (file.readStream != null) {
            await controller.startUpload(
              file.name,
              mime,
              stream: file.readStream!,
              size: file.size,
            );
          }
        }
      case 'add-photo' || 'add-camera':
        if (!controller.canUploadImages) return;
        final photos = await perform(
          context,
          () => pickPhotos(ImagePicker(), camera: choice == 'add-camera'),
        );
        if (photos == null) return;
        await uploadPickedPhotos(
          controller,
          photos,
          proceed: () => mounted && controller.valid,
        );
      case 'add-resources':
        await _resources();
      case 'add-history':
        await _history();
    }
  }

  Future<void> _resources() async {
    if (!controller.valid) return;
    await Navigator.push<void>(
      context,
      MaterialPageRoute(builder: (_) => ResourcePicker(controller: controller)),
    );
  }

  Future<void> _history() async {
    final result = await Navigator.push<HistoryReference>(
      context,
      MaterialPageRoute(
        builder: (_) =>
            HistorySearchScreen(host: controller.host, selectReference: true),
      ),
    );
    if (mounted && controller.valid && result != null) {
      await perform(
        context,
        () => controller.addReference(result, text: composer.text),
      );
    }
  }

  VoidCallback? _firstMessageListener;

  /// Uploads the images chosen with the new conversation, then sends the
  /// first message with them, unless the person changed the draft meanwhile.
  Future<void> _uploadFirstImages(String message) async {
    bool proceed() => mounted && controller.valid && composer.text == message;
    final uploaded = await uploadHandedOffPhotos(
      controller,
      widget.firstImages,
      ready: _whenUploadable,
      proceed: proceed,
    );
    if (uploaded && proceed()) _sendFirstMessage(message);
  }

  VoidCallback? _uploadableListener;
  Completer<bool>? _uploadable;
  Timer? _uploadableDeadline;

  /// Whether the new conversation takes files within the time a first
  /// message waits for it to become ready.
  Future<bool> _whenUploadable() {
    if (controller.canUpload) return Future.value(true);
    final ready = _uploadable = Completer<bool>();
    _uploadableDeadline = Timer(
      const Duration(seconds: 30),
      () => _stopWaitingToUpload(false),
    );
    void check() {
      if (!mounted || !controller.valid) {
        _stopWaitingToUpload(false);
      } else if (controller.canUpload) {
        _stopWaitingToUpload(true);
      }
    }

    _uploadableListener = check;
    controller.addListener(check);
    return ready.future;
  }

  void _stopWaitingToUpload(bool ready) {
    _uploadableDeadline?.cancel();
    _uploadableDeadline = null;
    if (_uploadableListener case final listener?) {
      controller.removeListener(listener);
      _uploadableListener = null;
    }
    final waiting = _uploadable;
    _uploadable = null;
    if (waiting != null && !waiting.isCompleted) waiting.complete(ready);
  }

  /// Sends the new conversation's first message once it can send. Nothing is
  /// sent if the person changes the draft first or the conversation does not
  /// become ready in time; the message then simply stays as the draft.
  void _sendFirstMessage(String message) {
    final deadline = DateTime.now().add(const Duration(seconds: 30));
    void stop() {
      if (_firstMessageListener != null) {
        controller.removeListener(_firstMessageListener!);
        _firstMessageListener = null;
      }
    }

    void check() {
      if (!mounted || _firstMessageListener == null) return;
      if (composer.text != message || DateTime.now().isAfter(deadline)) {
        stop();
      } else if (controller.canControl && controller.canSend) {
        stop();
        unawaited(_send());
      }
    }

    _firstMessageListener = check;
    controller.addListener(check);
    check();
  }

  @override
  void dispose() {
    _disconnectTimer?.cancel();
    _cancelReadingRetryTimer();
    _cancelChangeFrame();
    _reading.removeListener(_readChanged);
    _readingWriteCooldown?.cancel();
    _flushPendingReadAck();
    _releaseReading();
    if (_firstMessageListener != null) {
      controller.removeListener(_firstMessageListener!);
    }
    _stopWaitingToUpload(false);
    _captureReading();
    WidgetsBinding.instance.removeObserver(this);
    controller.removeListener(_changed);
    controls.removeListener(_controlsChanged);
    controls.dispose();
    stateStore.release(controller);
    composer.dispose();
    _activityRequestFocus?.dispose();
    scroll.dispose();
    super.dispose();
  }

  /// This conversation as the host's catalog lists it now, if it does.
  SessionSummary? _catalogEntry() {
    for (final item in controller.host.catalog?.sessions ?? const []) {
      if (item.id == widget.session.id) return item;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final s = context.strings, live = controller.live, host = controller.host;
    final session = _catalogEntry() ?? widget.session;
    final title = controller.title.isEmpty ? s.sessions : controller.title;
    final writerRestart = controller.writerRestartRequired;
    final turnStatus = _showDisconnectDot
        ? null
        : writerRestart
        ? s.restartComputerShort
        : sessionTurnStatus(s, Localizations.localeOf(context), live);
    final computer = host.current == null ? '' : context.computerName(host.current!);
    final readOnly = switch (controller.composerAvailability) {
      ComposerAvailability.readOnlyProtocol ||
      ComposerAvailability.readOnlyHost ||
      ComposerAvailability.readOnlyPermission => true,
      _ => false,
    };
    final insets = MediaQuery.paddingOf(context);
    final composerBottom = readOnly || writerRestart
        ? 4.0
        : math.max(4.0, insets.bottom - (_composerExpanded ? 0 : 12));
    return Scaffold(
      body: SafeArea(
        top: false,
        bottom: !controller.valid,
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (!controller.valid)
              Padding(
                padding: EdgeInsets.only(top: insets.top + _headerHeight),
                child: const HostChangedState(),
              )
            else
              _floatingConversation(
                context,
                live,
                composerBottom,
                topInset: insets.top + _headerHeight + 8,
                readOnly: readOnly,
                writerRestart: writerRestart,
              ),
            PositionedDirectional(
              top: insets.top,
              start: 0,
              end: 0,
              child: NotificationListener<SizeChangedLayoutNotification>(
                onNotification: (_) {
                  _scheduleFooterMeasure();
                  return false;
                },
                child: SizeChangedLayoutNotifier(
                  child: ConversationHeader(
                    key: _headerKey,
                    title: title,
                    session: session,
                    catalog: host.catalog,
                    host: host,
                    workspace: conversationWorkspaceName(host.catalog, session.workspaceId),
                    computer: computer,
                    terminalClaude: controls.terminalClaude,
                    connectionStatus: _connectionStatus,
                    reconnecting: _reconnecting,
                    shortStatus: turnStatus,
                    actions: (anchor) => [
                      LiquidGlassAction(
                        id: 'conversation-create',
                        label: s.newSession,
                        icon: Icons.edit_square,
                        sfSymbol: 'square.and.pencil',
                        onPressed: controls.canCreateInWorkspace
                            ? () => controls.createInWorkspace(context)
                            : null,
                      ),
                      LiquidGlassAction(
                        id: 'conversation-controls',
                        label: s.sessionMenu,
                        icon: Icons.more_horiz,
                        sfSymbol: 'ellipsis',
                        onPressed: controller.valid ? () => controls.openHeaderMenu(context, anchor, usage: _usage) : null,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _scheduleFooterMeasure() {
    if (_footerMeasureScheduled) return;
    _footerMeasureScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _footerMeasureScheduled = false;
      if (!mounted) return;
      final footer = _footerKey.currentContext?.findRenderObject();
      final controlsBox = _footerControlsKey.currentContext?.findRenderObject();
      final header = _headerKey.currentContext?.findRenderObject();
      double measure(RenderObject? box, double previous) =>
          box is RenderBox && box.hasSize ? box.size.height : previous;
      final nextHeaderHeight = measure(header, _headerHeight);
      final nextFooterHeight = measure(footer, _footerHeight);
      final nextControlsHeight = measure(controlsBox, _footerControlsHeight);
      if ((_headerHeight - nextHeaderHeight).abs() < .5 &&
          (_footerHeight - nextFooterHeight).abs() < .5 &&
          (_footerControlsHeight - nextControlsHeight).abs() < .5) {
        return;
      }
      setState(() {
        _headerHeight = nextHeaderHeight;
        _footerHeight = nextFooterHeight;
        _footerControlsHeight = nextControlsHeight;
      });
      _scheduleCapture();
      _scheduleReadCheck();
    });
  }

  Widget _floatingConversation(
    BuildContext context,
    LiveState? live,
    double composerBottom, {
    required double topInset,
    required bool readOnly,
    required bool writerRestart,
  }) {
    _scheduleFooterMeasure();
    return LayoutBuilder(
      builder: (context, constraints) {
        final readingInset =
            (constraints.maxWidth - _maxConversationReadingWidth) / 2;
        final transcriptInset = math.max(_transcriptGutter, readingInset);
        // The cards and composer already apply their own horizontal gutter.
        final footerInset = math.max(
          0.0,
          readingInset - _floatingControlGutter,
        );
        final messagePaneWidth = math.min(
          constraints.maxWidth,
          _maxConversationReadingWidth + 2 * _transcriptGutter,
        );
        final available = math.max(
          0.0,
          constraints.maxHeight - _footerControlsHeight - topInset,
        );
        final s = context.strings;
        final currentHost = controller.host.current;
        final computerName = currentHost == null
            ? null
            : context.computerName(currentHost);
        final orchestration =
            _catalogEntry()?.orchestration ?? widget.session.orchestration;
        final schedule = controls.schedule;
        final requests = _requests(
          context,
          live,
          maxHeight: math.max(available * .45, available - 160),
        );
        final actionStatus = resolveConversationActionStatus(
          strings: s,
          offline: _connectionStatus == SessionConnectionStatus.computerOffline &&
              !_reconnecting,
          computerName: computerName,
          onRetryConnection: _retryConnection,
          orchestration: _connectionStatus == null && !_reconnecting
              ? orchestration
              : null,
          canResumeDelegation: _canResumeDelegation(orchestration),
          resumingDelegation: _resumingDelegation,
          onResumeDelegation: _resumeDelegation,
        );
        final writerRecovery =
            controller.canEndOwnedProcess || controller.endingOwnedProcess;
        final outcomeSlot =
            writerRestart || (writerRecovery && requests == null)
            ? null
            : _notSentSlot(
                context,
                readOnly: readOnly,
                hasActiveRequests: requests != null,
              );
        final composerReplaced = readOnly || writerRestart;
        final composerSlot = outcomeSlot != null
            ? null
            : resolveComposerStatusSlot(
                strings: s,
                controller: controller,
                controls: controls,
                orchestration: orchestration,
                hasActiveRequestCard: requests != null,
                composerReplaced: composerReplaced,
                writerRestart: writerRestart,
                locale: Localizations.localeOf(context),
                onResumeSchedule: (expectedPauseGeneration) => unawaited(
                  controls.resumeSchedule(
                    context,
                    expectedPauseGeneration: expectedPauseGeneration,
                  ),
                ),
                onTakeOver: () => unawaited(controls.handoverTerminal(context)),
                onEndProcess: (revision) => unawaited(
                  perform(
                    context,
                    () => controller.endOwnedProcess(revision),
                    errorMessage: (error) =>
                        error is ApiException && error.outcomeUnknown
                        ? null
                        : s.errorText(error),
                  ),
                ),
                onRecoveryFork: (revision) => unawaited(
                  controls.run(context, 'fork', revision: revision),
                ),
              );
        final scheduleResumeInline =
            !controls.stopPausesQueue && controls.queueHasVisibleItems
            ? composerSlot?.queueResumeAction
            : null;
        final activeSlotB =
            outcomeSlot ??
            (composerSlot != null && scheduleResumeInline == null
                ? SessionStatusSlot(data: composerSlot)
                : null);
        return Stack(
          fit: StackFit.expand,
          children: [
            LiquidGlassScrollEdgeEffect(
              bottom: _footerHeight + 12,
              child: _messages(
                context,
                horizontalInset: transcriptInset,
                messagePaneWidth: messagePaneWidth,
                topInset: topInset,
              ),
            ),
            ConversationHeaderBackdrop(
              scroll: scroll,
              headerBottom: topInset - 8,
            ),
            Positioned(
              left: footerInset,
              right: footerInset,
              bottom: 0,
              child: KeyedSubtree(
                key: const ValueKey('conversation-floating-footer'),
                child: NotificationListener<SizeChangedLayoutNotification>(
                  onNotification: (_) {
                    _scheduleFooterMeasure();
                    return false;
                  },
                  child: SizeChangedLayoutNotifier(
                    child: Column(
                      key: _footerKey,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        // Loose flex also bounds a tall request on the initial
                        // frame, before the controls have been measured.
                        if (requests != null)
                          Flexible(child: _focusActivityRequest(requests)),
                        Column(
                          key: _footerControlsKey,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (actionStatus != null)
                              Padding(
                                padding: const EdgeInsets.symmetric(horizontal: _floatingControlGutter),
                                child: ConversationActionCapsule(data: actionStatus),
                              )
                            else if (const {
                              'codex',
                              'claude-code',
                              'deepseek-harness',
                              'devin',
                            }.contains(widget.session.agent))
                              SubagentPanel(
                                key: ValueKey('subagents:${widget.session.id}'),
                                parent: controller,
                              ),
                            Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: _floatingControlGutter,
                              ),
                              child: QueueDock(
                                controls: controls,
                                maxListHeight: math.min(
                                  220,
                                  constraints.maxHeight / 2,
                                ),
                                schedulePaused: schedule?.paused == true,
                                scheduleResumeAction: scheduleResumeInline,
                              ),
                            ),
                            if (activeSlotB != null)
                              Padding(
                                padding: const EdgeInsets.fromLTRB(
                                  _floatingControlGutter,
                                  2,
                                  _floatingControlGutter,
                                  1,
                                ),
                                child: activeSlotB,
                              ),
                            AnimatedPadding(
                              duration: reduceMotionOf(context)
                                  ? Duration.zero
                                  : const Duration(milliseconds: 180),
                              padding: EdgeInsets.fromLTRB(
                                _floatingControlGutter,
                                4,
                                _floatingControlGutter,
                                composerBottom,
                              ),
                              child: SafeArea(
                                top: false,
                                bottom: readOnly || writerRestart,
                                child: KeyedSubtree(
                                  key: readOnly
                                      ? const ValueKey('composer-read-only')
                                      : null,
                                  child: writerRestart
                                      ? _writerLock(context, readOnly: readOnly)
                                      : readOnly
                                      ? const ComposerWriterLock(readOnly: true)
                                      : _composer(context),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  bool get _canFillFix {
    final live = controller.live;
    return live != null &&
        live.status == 'idle' &&
        live.externalTurn?.running != true &&
        live.activity != 'compacting' &&
        !live.cancelling &&
        live.approvals.isEmpty &&
        live.questions.isEmpty &&
        controller.composerAvailability == ComposerAvailability.ready;
  }

  /// Adds [text] to the draft without sending it. Text already typed stays;
  /// the addition goes on a new line after it.
  void _fillFix(String text) {
    if (!_canFillFix) return;
    final next = appendToDraft(composer.text, text);
    if (!controller.fitsMessage(next)) {
      showAppToast(
        context,
        context.strings.draftTooLong,
        icon: Icons.error_outline,
        success: false,
      );
      return;
    }
    composer.value = TextEditingValue(
      text: next,
      selection: TextSelection.collapsed(offset: next.length),
    );
    setState(() {});
  }

  /// Diagnostics for the last failed tool in an ended turn.
  Widget? _endFailureCard(BuildContext context) {
    final live = controller.live;
    if (live == null ||
        live.status != 'idle' ||
        live.approvals.isNotEmpty ||
        live.questions.isNotEmpty ||
        controller.visibleStreamText.isNotEmpty) {
      return null;
    }
    if (live.externalTurn?.running == true) return null;
    final sessionTurn = live.completedTurnId ?? live.turnId;
    final historyTurn = latestTurnFailure(
      controller.items,
      hasOlder: controller.nextCursor != null,
    );
    if (historyTurn == null ||
        (sessionTurn != null &&
            historyTurn.turnId != null &&
            sessionTurn != historyTurn.turnId)) {
      return null;
    }
    final s = context.strings;
    String? time(DateTime? value) =>
        value == null ? null : displayTime(context, value.toIso8601String());
    final outcome = historyTurn.outcome ?? live.lastOutcome;
    if ({'cancelled', 'aborted'}.contains(outcome)) return null;
    final failure = historyTurn.failure;
    final tool = failure.item.toolName;
    final kind = failure.kind;
    final command = failure.command?.trim();
    final namedCommand =
        command != null &&
            command.length <= 120 &&
            !command.contains('\n') &&
            !command.contains('\r')
        ? command
        : null;
    final detail = [
      if (failure.exitCode != null) s.exitCode(failure.exitCode!),
      if (command == null || command.isEmpty) ?tool,
      ?time(failure.item.timestamp),
    ].join(' · ');
    return FailureCard(
      title: switch (kind) {
        ToolKind.command => s.commandFailed,
        ToolKind.fileChange => s.fileChangeFailed,
        ToolKind.other => s.toolFailed,
      },
      subtitle: detail.isEmpty ? null : detail,
      command: command,
      output: failure.output,
      onViewLog: failure.hasLog
          ? () => showMessageDetails(
              context,
              failure.item,
              controller: controller,
            )
          : null,
      onFix: _canFillFix
          ? () => _fillFix(switch (kind) {
              ToolKind.command =>
                namedCommand == null || namedCommand.isEmpty
                    ? s.fixCommandPrompt
                    : s.fixNamedCommandPrompt(namedCommand),
              ToolKind.fileChange => s.fixFileChangePrompt,
              ToolKind.other => s.fixToolPrompt(tool ?? s.toolFailed),
            })
          : null,
    );
  }

  /// Observe the transcript's own drag without competing with scrolling or
  /// reacting to nested code/output viewports.
  bool _dismissKeyboardOnBodyDrag(ScrollNotification notification) {
    if (notification.depth != 0 || notification.metrics.axis != Axis.vertical) {
      return false;
    }
    switch (notification) {
      case ScrollStartNotification(:final dragDetails):
        _keyboardDragStart = dragDetails?.globalPosition;
      case ScrollEndNotification():
        _keyboardDragStart = null;
      case ScrollUpdateNotification(:final dragDetails) ||
          OverscrollNotification(:final dragDetails):
        final start = _keyboardDragStart;
        if (start != null && dragDetails != null) {
          // Finger travel works at either edge and in short conversations too;
          // their content may not move. Ignore inertia and programmatic scrolls.
          final travel = dragDetails.globalPosition - start;
          if (travel.dy >= conversationKeyboardDismissDistance &&
              travel.dy > travel.dx.abs()) {
            _keyboardDragStart = null;
            FocusManager.instance.primaryFocus?.unfocus();
          }
        }
      default:
        break;
    }
    return false;
  }

  /// The conversation, with each run of consecutive tool calls folded into
  /// one row.
  Widget _messages(
    BuildContext context, {
    required double horizontalInset,
    required double messagePaneWidth,
    double topInset = 8,
  }) {
    final s = context.strings;
    final files = controller.host.access?.device?.files == true;
    final dockedQuestions = dockedPendingQuestionIds(controller);
    final dockedKey = dockedQuestions.isEmpty
        ? ''
        : (dockedQuestions.toList()..sort()).join('\n');
    if (!identical(_transcriptItems, controller.displayItems) ||
        _dockedQuestionKey != dockedKey) {
      _transcriptItems = controller.displayItems;
      _dockedQuestionKey = dockedKey;
      bool visible(ConversationItem item) =>
          !isHiddenWrapperTool(item) &&
          !isHiddenBlankMessage(item) &&
          !dockedQuestions.contains(item.id);

      // A hidden end marker can carry the duration or outcome for the turn.
      final turns = conversationTurns([
        for (final item in controller.displayItems)
          if (visible(item) || item.turnMeta != null) item,
      ]);
      final blocks = <_TranscriptBlock>[];
      for (final (index, turn) in turns.indexed) {
        final rows = turn.where(visible).toList();
        final process = ProcessTurn(turn, latest: index == turns.length - 1);
        for (final row in groupTurnRows(rows)) {
          blocks.add(
            row.isProcess
                ? _TranscriptBlock.process(row.items, process, anchor: row.anchor)
                : _TranscriptBlock.row(row.items),
          );
        }
        if (turnFileChanges(rows).isNotEmpty) {
          blocks.add(_TranscriptBlock.files(rows));
        }
      }
      _transcriptBlocks = blocks;
    }
    final blocks = _transcriptBlocks;
    final transcript = Stack(
      children: [
        NotificationListener<ScrollMetricsNotification>(
          onNotification: (_) {
            // A lazy list refines its extent as rows are laid out; keyboard
            // and status changes also resize its viewport.
            if (_nearBottom && !_restoring && !_userScrolling) {
              _bottom(animated: false);
            }
            _scheduleBottomDistance();
            return false;
          },
          child: ListView.builder(
            key: _viewport,
            controller: scroll,
            // Even a short conversation must accept the keyboard-dismiss drag.
            physics: const AlwaysScrollableScrollPhysics(),
            // The transcript listener applies the downward distance threshold.
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.manual,
            // Paint behind floating controls, while allowing the final result
            // to scroll fully above their current (possibly animated) height.
            padding: EdgeInsets.fromLTRB(
              horizontalInset,
              topInset,
              horizontalInset,
              _footerHeight + 16,
            ),
            itemCount: blocks.length + 3,
            itemBuilder: (context, index) {
              if (index == blocks.length + 2) {
                final card = _endFailureCard(context);
                return Column(
                  key: const ValueKey('conversation-transcript-tail'),
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (card != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 8, bottom: 4),
                        child: card,
                      ),
                    ?_conversationErrorNotice(context),
                    ?_historyWarningNotice(context),
                    ConversationStatusStrip(
                      key: const ValueKey('conversation-transcript-status'),
                      controller: controller,
                      hasConnected: _hasConnected,
                      onOpenRequests: _openRequests,
                    ),
                  ],
                );
              }
              if (index == 0) {
                return controller.nextCursor == null
                    ? const SizedBox(height: 8)
                    : Center(
                        child: TextButton(
                          onPressed: controller.loadingMore ? null : _more,
                          child: Text(s.loadMore),
                        ),
                      );
              }
              if (index == blocks.length + 1) {
                return controller.visibleStreamText.isEmpty
                    ? const SizedBox.shrink()
                    : Padding(
                        padding: const EdgeInsets.symmetric(vertical: 16),
                        child: SafeMarkdown(
                          controller.visibleStreamText,
                          onOpenFile: files
                              ? (reference) => openFileReference(
                                  context,
                                  controller,
                                  reference,
                                )
                              : null,
                        ),
                      );
              }
              final block = blocks[index - 1];
              if (block.files) {
                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: TurnFileChanges(items: block.items),
                );
              }
              final row = block.items, anchor = block.anchor ?? row.first;
              final presentationId = controller.messagePresentationId(anchor);
              final key = _messageKeys.putIfAbsent(presentationId, GlobalKey.new);
              final process = block.process;
              if (process == null) {
                return MessageCard(
                  key: key,
                  item: row.first,
                  presentationId: presentationId,
                  controller: controller,
                  paneWidth: messagePaneWidth,
                );
              }
              return ToolActivityGroup(
                key: key,
                items: row,
                turn: process,
                live: controller.live,
                expanded: _expandedTools.contains(anchor.id),
                onExpandedChanged: (value) => setState(
                  () => value
                      ? _expandedTools.add(anchor.id)
                      : _expandedTools.remove(anchor.id),
                ),
                onOpen: (item) =>
                    showMessageDetails(context, item, controller: controller),
              );
            },
          ),
        ),
        if (_awayFromBottom)
          Positioned(
            left: 0,
            right: 0,
            bottom: _footerHeight + 8,
            child: Center(
              child: Tooltip(
                message: s.jumpLatest,
                child: LiquidGlassButton.icon(
                  key: const ValueKey('conversation-jump-latest'),
                  icon: Icons.arrow_downward,
                  sfSymbol: 'arrow.down',
                  semanticLabel: s.jumpLatest,
                  onPressed: _bottom,
                ),
              ),
            ),
          ),
      ],
    );
    return NotificationListener<ScrollNotification>(
      onNotification: _dismissKeyboardOnBodyDrag,
      child: transcript,
    );
  }

  void _openRequests() => Navigator.push<void>(
    context,
    MaterialPageRoute(
      builder: (_) => InteractionScreen(controller: controller),
    ),
  );

  Widget _focusActivityRequest(Widget requests) {
    if (!widget.focusInteraction) return requests;
    final focus = _activityRequestFocus ??= FocusNode(
      debugLabel: 'Live Activity request',
    );
    if (!_focusedActivityRequest) {
      _focusedActivityRequest = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && ModalRoute.of(context)?.isCurrent == true) {
          focus.requestFocus();
        }
      });
    }
    return Focus(focusNode: focus, child: requests);
  }

  /// Slot B keeps retry available for a draft proven not to have been sent.
  Widget? _notSentSlot(
    BuildContext context, {
    required bool readOnly,
    required bool hasActiveRequests,
  }) {
    if (controller.connectionRestoring) return null;
    final s = context.strings;
    if (controller.lastSendNotDispatched &&
        !controller.hasUncertainSend &&
        !hasActiveRequests) {
      final alternatives = [
        for (final op in ['steer', 'queue-add'])
          if (controller.capabilities?.features.containsKey(op) == true) op,
      ];
      final canRetry =
          !readOnly &&
          controller.valid &&
          !controller.acting &&
          !controller.hasUploadingDrafts &&
          !controller.hasFailedDraftUploads &&
          controller.validDraft(composer.text) &&
          _hasDraftContent &&
          (controller.canSubmitDraft('send') ||
              alternatives.any(controller.canSubmitDraft));
      return OutcomeStatusSlot(
        key: const ValueKey('conversation-not-dispatched'),
        tone: OutcomeStatusTone.muted,
        title: s.diagnosticNotDispatched,
        actions: [
          OutcomeStatusAction(
            key: const ValueKey('conversation-not-dispatched-retry'),
            label: s.retry,
            style: OutcomeStatusActionStyle.secondary,
            onPressed: canRetry
                ? () => unawaited(_sendingWhile(_sendPressed(context)))
                : null,
          ),
        ],
      );
    }
    return null;
  }

  /// The first approval or question above the composer. A taller card scrolls.
  Widget? _requests(
    BuildContext context,
    LiveState? live, {
    required double maxHeight,
  }) {
    if (controller.connectionRestoring) return null;
    final s = context.strings;
    final approvals = activeLiveApprovals(controller);
    final questions = activeLiveQuestions(controller);
    final checkingApproval = approvals
        .where(controller.approvalChecking)
        .firstOrNull;
    final checkingQuestion = questions
        .where(controller.questionChecking)
        .firstOrNull;
    final retainedApproval = controller.retainedTerminalApprovals.firstOrNull;
    final retainedQuestion = controller.retainedTerminalQuestions.firstOrNull;
    final approval =
        checkingApproval ??
        (checkingQuestion == null
            ? (retainedApproval ??
                (retainedQuestion == null ? approvals.firstOrNull : null))
            : null);
    final question =
        checkingQuestion ??
        (approval == null ? (retainedQuestion ?? questions.firstOrNull) : null);
    final count = {
      for (final item in approvals) ('approve', item.requestId, item.turnId),
      for (final item in controller.retainedTerminalApprovals)
        ('approve', item.requestId, item.turnId),
      for (final item in questions) ('answer', item.requestId, item.turnId),
      for (final item in controller.retainedTerminalQuestions)
        ('answer', item.requestId, item.turnId),
    }.length;
    final Widget? card = approval != null
        ? ApprovalPrompt(
            key: ValueKey(('approval', approval.requestId)),
            controller: controller,
            approval: approval,
            checkAutomatically: true,
            onDecide: (choice) => _performControl(
              context,
              () => controller.approve(
                approval,
                decision: choice.decision,
                nativeDecision: choice.nativeDecision,
                interactionDecision: choice.interactionDecision,
                confirmExtendedScope: choice.broad,
              ),
              suppressError: _isInlineInteractionTerminal,
            ),
          )
        : question != null
        ? QuestionPrompt(
            key: ValueKey(('question', question.requestId)),
            controller: controller,
            question: question,
            title: s.questionKind,
            subtitle: agentName(widget.session.agent),
            checkAutomatically: true,
            onAnswer: (answers, decision, {answerNotes}) => _performControl(
              context,
              () => controller.answer(
                question,
                answers,
                answerNotes: answerNotes,
                interactionDecision: decision,
              ),
              suppressError: (error) => _isInlineInteractionTerminal(
                error,
                includeNotDelivered: true,
              ),
            ),
          )
        : null;
    if (card == null) return null;
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: maxHeight),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(
          _floatingControlGutter,
          4,
          _floatingControlGutter,
          4,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            card,
            if (count > 1)
              Align(
                alignment: AlignmentDirectional.centerEnd,
                child: TextButton(
                  key: const ValueKey('conversation-requests'),
                  onPressed: _openRequests,
                  child: Text('${s.approvals} ($count)'),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _writerLock(BuildContext context, {required bool readOnly}) {
    final s = context.strings;
    final revision = controller.live!.revision;
    final canFork =
        !readOnly &&
        controller.capabilities?.allows('recovery-fork') == true &&
        controls.allowed('fork', revision: revision);
    return ComposerWriterLock(
      key: const ValueKey('composer-writer-lock'),
      readOnly: readOnly,
      draftText: composer.text,
      draftItems: [
        for (final item in controller.attachments)
          item.name.isNotEmpty ? item.name : s.permAttachments,
        for (final item in controller.draftUploads) item.name,
        for (final _ in controller.references) s.reference,
        for (final _ in controller.resourceIds) s.resources,
      ],
      onFork: canFork
          ? () {
              if (controller.writerRestartRequired &&
                  controller.host.access?.device?.send == true &&
                  controller.capabilities?.allows('recovery-fork') == true) {
                unawaited(controls.run(context, 'fork', revision: revision));
              }
            }
          : null,
    );
  }

  // An HTTP snapshot can still send during the initial stream grace period.
  bool get _composerWaitingForConnection =>
      _connectionStatus != null ||
      _reconnecting ||
      controller.client.routeState == ConnectionRouteState.recovering;

  bool? get _turnRunning {
    final live = controller.live;
    if (live == null) return null;
    return live.status != 'idle' ||
        live.activity == 'compacting' ||
        live.cancelling ||
        live.externalTurn?.running == true;
  }

  bool get _composerAllowsResume =>
      controls.stopPausesQueue &&
      !_composerWaitingForConnection &&
      _turnRunning == false &&
      !_hasDraftContent &&
      controller.draftUploads.isEmpty;

  void _resumeFromComposer({int? expectedPauseGeneration}) {
    // The pointer can be released after a live update but before repaint.
    if (!_composerAllowsResume || controller.canStop) return;
    unawaited(
      controls.resumeSchedule(
        context,
        expectedPauseGeneration: expectedPauseGeneration,
      ),
    );
  }

  Widget _composer(BuildContext context) {
    final s = context.strings;
    final waitingForConnection = _composerWaitingForConnection;
    final enabled =
        controller.valid &&
        (waitingForConnection || !controller.acting || controller.sendingDraft);
    final alternatives = [
      for (final op in ['steer', 'queue-add'])
        if (controller.capabilities?.features.containsKey(op) == true) op,
    ];
    final sendable =
        !waitingForConnection &&
        !controller.hasUploadingDrafts &&
        !controller.hasFailedDraftUploads &&
        controller.validDraft(composer.text) &&
        _hasDraftContent &&
        (controller.canSubmitDraft('send') ||
            alternatives.any(controller.canSubmitDraft));
    // With a sendable draft the button sends, also while the agent runs.
    // An unsendable draft still allows the current turn to be stopped.
    // A send or stop under way shows progress on its own button.
    final live = controller.live;
    final running = _turnRunning == true;
    final stopBusy = controller.acting && _stopping || live?.cancelling == true;
    final sendBusy =
        controller.acting && _sending && !controller.sendingDraft && !stopBusy;
    final resumeBusy =
        controls.stopPausesQueue &&
        controls.resumingQueue &&
        !stopBusy &&
        !sendBusy;
    final showStop =
        !sendBusy &&
        !resumeBusy &&
        (stopBusy ||
            !sendable &&
                (!waitingForConnection && controller.canStop ||
                    running && !_hasDraftContent));
    final showResume =
        _composerAllowsResume &&
        !showStop &&
        !sendBusy &&
        (resumeBusy || controls.isQueueResumable);
    final pauseGeneration = controls.queuePauseGeneration;
    final plan = _plan;
    final model = composerModelDisplay(
      controller.effectiveSettings,
      terminalClaude: isTerminalClaudeSession(controller),
    );
    final effort = model.effort ?? model.defaultEffort;
    final settingsOptions = controller.effectiveSettings?.options;
    final hasPermissionOptions =
        settingsOptions?.policies.isNotEmpty == true ||
        settingsOptions?.permissionModes.isNotEmpty == true;
    final composerWidget = ChatComposer(
      key: const ValueKey('conversation-composer-body'),
      sessionKey: controller.session.id,
      stopGuardResetCount: _stopGuardResetCount,
      onExpandedChanged: _composerExpansionChanged,
      planOn: plan.on,
      onPlanOff: !waitingForConnection && plan.available
          ? () => unawaited(_setPlan(false))
          : null,
      text: composer,
      hint: s.composerHint,
      enabled: enabled,
      attachments: [
        for (final item in controller.attachments)
          uploadedAttachment(
            s,
            item,
            compressed: controller.compressedAttachmentIds.contains(item.id),
            previewFilePath: controller.attachmentImagePaths[item.id],
            previewBytes: controller.attachmentImagePreviews[item.id],
            contentPreview: controller.attachmentContentPreviews[item.id],
            onRemove:
                controller.acting ||
                    (waitingForConnection &&
                        !controller.invalidAttachmentIds.contains(item.id))
                ? null
                : () =>
                      perform(context, () => controller.removeAttachment(item)),
          ),
        for (final draft in controller.draftUploads)
          ComposerAttachment(
            keyId: draft.id,
            label: draft.name,
            mime: draft.mime,
            icon: draft.mime.startsWith('image/')
                ? Icons.image_outlined
                : Icons.insert_drive_file_outlined,
            previewFilePath: draft.previewFilePath,
            previewBytes: draft.previewBytes,
            contentPreview: draft.contentPreview,
            uploading: draft.status == DraftUploadStatus.uploading,
            progress: draft.progress,
            failed: draft.status == DraftUploadStatus.failed,
            showRetry: draft.canRetry,
            onRetry:
                !waitingForConnection &&
                    !controller.acting &&
                    draft.status == DraftUploadStatus.failed &&
                    draft.canRetry
                ? () => unawaited(controller.retryDraftUpload(draft.id))
                : null,
            onRemove: controller.acting
                ? null
                : () => controller.removeDraftUpload(draft.id),
          ),
        for (final item in controller.references)
          ComposerAttachment(
            keyId: 'ref:${item.recordId}',
            label: s.reference,
            detail: item.recordId,
            icon: Icons.format_quote_outlined,
            iconKind: AttachmentIconKind.reference,
            onRemove: controller.acting
                ? null
                : () => controller.removeReference(item),
          ),
        for (final id in controller.resourceIds)
          ComposerAttachment(
            keyId: 'res:$id',
            label: s.resources,
            icon: Icons.account_tree_outlined,
            iconKind: AttachmentIconKind.resource,
            onRemove: controller.acting
                ? null
                : () => controller.toggleResource(id),
          ),
      ],
      onChanged: (_) => setState(() {}),
      showAdd: controller.client.supportsControl,
      onAdd: controller.client.supportsControl && !waitingForConnection
          ? _add
          : null,
      compactPermission: true,
      permission:
          _permissionLabel(context) ??
          (hasPermissionOptions ? s.permission : null),
      permissionRisky: _permissionRisky(),
      permissionDimmed:
          waitingForConnection ||
          running ||
          (!(isTerminalClaudeSession(controller) && !running) &&
              (!controls.allowed('settings'))),
      onPermission:
          !waitingForConnection &&
              !isTerminalClaudeSession(controller) &&
              controls.allowed('settings')
          ? () => controls.openSettings(
              context,
              preserveEditorFocus: true,
              panel: SessionSettingsPanel.approval,
            )
          : null,
      model: controller.capabilities?.features.containsKey('settings') == true
          ? model.model ?? s.model
          : null,
      modelEffort: effort == null ? null : s.effortLabel(effort),
      onModel: !waitingForConnection && controller.valid && !controller.loading
          ? () => controls.openSettings(
              context,
              preserveEditorFocus: true,
              panel: SessionSettingsPanel.model,
            )
          : null,
      showStop: showStop,
      onStop: !waitingForConnection && controller.canStop ? _stop : null,
      showResume: showResume,
      onResume: showResume && controls.isQueueResumable
          ? () => _resumeFromComposer(expectedPauseGeneration: pauseGeneration)
          : null,
      displayedResumeGeneration: showResume ? pauseGeneration : null,
      resumeGeneration: () => controls.queuePauseGeneration,
      sendLabel: _composerSendLabel(
        s,
        sendable: sendable,
        sendWhileRunning: ref.watch(
          preferencesProvider.select((p) => p.sendWhileRunning),
        ),
      ),
      onSend: sendable ? (anchor) => _sendingWhile(_sendPressed(anchor)) : null,
      onSendLongPress: sendable
          ? (anchor) => _sendingWhile(_sendLongPressed(anchor))
          : null,
      busy: showStop
          ? stopBusy
          : showResume
          ? resumeBusy
          : sendBusy,
    );

    // `/` 命令菜单浮在输入框正上方，被拒说明留在下方；仅对可输入的托管会话出现。
    final agent = controller.session.agent;
    final draft = composer.text;
    final commands = controller.capabilities?.commands;
    // DeepSeek Harness 自己运行以它的命令开头的消息；它没有上报命令时不出现菜单。
    final dsh = agent == 'deepseek-harness' && (commands?.isNotEmpty ?? false);
    final query =
        (agent == 'codex' || agent == 'claude-code' || dsh) &&
            enabled &&
            !waitingForConnection
        ? slashCommandQuery(draft)
        : null;
    final catalogKnown = agent == 'codex' || (commands?.isNotEmpty ?? false);
    final options = query == null
        ? const <SlashCommandOption>[]
        : slashCommandOptions(
            s,
            agent: agent,
            commands: commands,
            fullAccess: controller.host.access?.device?.accessMode == 'full',
          );
    // Plan mode, where this conversation can switch it: first in the list
    // when the agent's own commands have none, and for `/plan` typed after a
    // space anywhere in the draft.
    final planOption = enabled && !waitingForConnection && plan.available
        ? SlashCommandOption(name: 'plan', description: s.slashPlanMode)
        : null;
    final planQuery = planOption != null && query == null
        ? slashPlanQuery(draft)
        : null;
    final matches = query != null
        ? matchSlashCommands(
            planOption != null && !options.any((o) => o.name == 'plan')
                ? [planOption, ...options]
                : options,
            query,
          )
        : planQuery != null
        ? [planOption!]
        : const <SlashCommandOption>[];
    final menuOpen =
        (query != null || planQuery != null) &&
        _slashDismissed != draft &&
        (matches.isNotEmpty || query != null && !catalogKnown);
    final noticeReason =
        _commandNoticeReason != null && _commandNoticeDraft == draft
        ? _commandNoticeReason
        : null;
    // Keep the editor mounted across live updates to preserve focus and
    // selection.
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (menuOpen) ...[
          SlashCommandMenu(
            key: const ValueKey('slash-command-menu'),
            options: options,
            draft: draft,
            catalogKnown: catalogKnown,
            label: agent == 'codex'
                ? s.slashMenuCodexLabel
                : agent == 'deepseek-harness'
                ? s.slashMenuDshLabel
                : s.slashMenuLabel,
            planOption: planOption,
            onPlan: planOption == null ? null : () => _enterPlan(draft),
            onChoose: (text) {
              composer.value = TextEditingValue(
                text: text,
                selection: TextSelection.collapsed(offset: text.length),
              );
              _slashDismissed = null;
              setState(() {});
            },
          ),
          const SizedBox(height: 8),
        ],
        composerWidget,
        if (noticeReason != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 6, 12, 0),
            child: Semantics(
              liveRegion: true,
              child: Text(
                commandRefusalText(s, noticeReason),
                key: const ValueKey('composer-command-notice'),
                style: AppText.meta.copyWith(
                  color: AppColors.of(context).waiting.text,
                ),
              ),
            ),
          ),
      ],
    );
  }

  void _composerExpansionChanged(bool expanded) {
    if (mounted && _composerExpanded != expanded) {
      setState(() => _composerExpanded = expanded);
    }
  }

  /// The direct alternative action performed when tapping the primary `↑`
  /// button while direct send is unavailable, or `null` when tapping falls back
  /// to the draft actions menu ([_sendOptions]).
  String? _primaryRunningDraftAction(String sendWhileRunning) {
    final preferred = sendWhileRunning == 'steer' ? 'steer' : 'queue-add';
    return _draftReady(preferred) ? preferred : null;
  }

  String? _composerSendLabel(
    AppLocalizations s, {
    required bool sendable,
    required String sendWhileRunning,
  }) {
    if (!sendable || controller.canSend) return null;
    return switch (_primaryRunningDraftAction(sendWhileRunning)) {
      'steer' => s.composerSteerAction,
      'queue-add' => s.composerQueueAction,
      _ => s.draftActions,
    };
  }

  /// Sends now, or, while the agent is running, does what the person chose
  /// in preferences: queue the message for after the turn, or insert it into
  /// the current turn. When that cannot be done now, offers both.
  Future<void> _sendPressed(BuildContext anchor) async {
    // Slash commands keep the existing send gate. The negotiated Claude
    // admission path is only for ordinary messages.
    if (controller.canSend && _dispatchSlashCommand(anchor)) return;
    if (controller.canSend) return _send();
    final action = _primaryRunningDraftAction(
      ref.read(preferencesProvider).sendWhileRunning,
    );
    if (action != null) {
      _draftMenuSnapshot = (
        controller.host.generation,
        controller.live?.revision,
        controller.live?.turnId,
      );
      return _submitAlternative(action);
    }
    return _sendOptions(anchor);
  }

  /// Marks a press of send until [work] ends, so the send button shows
  /// progress while its request is under way.
  Future<void> _sendingWhile(Future<void> work) async {
    setState(() => _sending = true);
    try {
      await work;
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  void _checkPostStopSettlement() {
    if (!_awaitingPostStopSettlement ||
        _stopping ||
        controller.acting ||
        controls.loading) {
      return;
    }
    if (_turnRunning == false && controls.queuePauseEnded) {
      _awaitingPostStopSettlement = false;
      _stopGuardResetCount++;
    }
  }

  /// Stops the run. The button shows progress until the request ends.
  Future<void> _stop() async {
    setState(() {
      _stopping = true;
      _awaitingPostStopSettlement = true;
    });
    var resetGuard = false;
    try {
      final result = await _performControl(context, () async {
        try {
          return await controller.run(controller.client.stop);
        } on ApiException catch (error) {
          if (!error.outcomeUnknown) resetGuard = true;
          rethrow;
        }
      });
      if (result != null && !result.accepted) {
        resetGuard = true;
      }
    } finally {
      if (mounted) {
        setState(() {
          _stopping = false;
          if (resetGuard) {
            _awaitingPostStopSettlement = false;
            _stopGuardResetCount++;
          } else {
            _checkPostStopSettlement();
          }
        });
      }
    }
  }

  /// A long press on send while the agent is running offers both ways, and
  /// stopping the run while the draft waits.
  Future<void> _sendLongPressed(BuildContext anchor) async {
    if (controller.canSend) return _sendPressed(anchor);
    return _sendOptions(anchor);
  }

  bool _draftReady(String op) =>
      controller.capabilities?.features.containsKey(op) == true &&
      controller.canSubmitDraft(op) &&
      controller.validDraft(composer.text) &&
      _hasDraftContent;

  /// Offers to insert the message into the current turn or to queue it for
  /// after the turn, or to stop the turn and keep the draft.
  Future<void> _sendOptions(BuildContext anchor) async {
    final s = context.strings;
    final features = controller.capabilities?.features ?? const {};
    final queued = controls.queue == null ? null : controls.pendingQueue.length;
    bool ready(String op) =>
        controller.canSubmitDraft(op) &&
        controller.validDraft(composer.text) &&
        _hasDraftContent;
    // A choice belongs to the turn and revision shown when the menu opened.
    _draftMenuSnapshot = (
      controller.host.generation,
      controller.live?.revision,
      controller.live?.turnId,
    );
    final draftItems = <LiquidGlassMenuItem<String>>[
      if (features.containsKey('steer'))
        LiquidGlassMenuItem(
          value: 'composer-steer',
          label: s.steer,
          icon: Icons.subdirectory_arrow_right,
          sfSymbol: 'arrow.turn.down.right',
          enabled: ready('steer'),
        ),
      if (features.containsKey('queue-add'))
        LiquidGlassMenuItem(
          value: 'composer-queue-add',
          label: s.queueAdd,
          subtitle: queued == null || queued == 0 ? null : '$queued',
          icon: Icons.playlist_add,
          sfSymbol: 'text.badge.plus',
          enabled: ready('queue-add'),
        ),
    ];
    final stopItem = LiquidGlassMenuItem(
      value: 'composer-stop-turn',
      label: s.stop,
      icon: Icons.stop,
      sfSymbol: 'stop.fill',
    );
    final op = await showLiquidGlassMenu<String>(
      context: context,
      anchorContext: anchor,
      semanticLabel: s.draftActions,
      fitContent: true,
      items: [
        ...draftItems,
        if (controller.canStop)
          if (draftItems.isNotEmpty)
            LiquidGlassMenuItem(
              value: 'section:stop',
              label: '',
              displayInline: true,
              children: [stopItem],
            )
          else
            stopItem,
      ],
    );
    if (op == null) {
      _draftMenuSnapshot = null;
      return;
    }
    if (op == 'composer-stop-turn') {
      _draftMenuSnapshot = null;
      if (controller.canStop) await _stop();
      return;
    }
    await _submitAlternative(op == 'composer-steer' ? 'steer' : 'queue-add');
  }

  /// 在普通发送前处理 `/` 命令：为无参命令打开 AgentKib 对应控制面板，
  /// 执行命令映射到的 AgentKib 动作，或保留草稿并说明为何没有发送。
  /// 仅拦截纯文本草稿——带附件、引用或资源时照常发送。
  /// 返回是否已处理草稿（true 表示不要发送它）；动作本身不等待即执行，
  /// 与输入框其它按钮的做法一致。
  bool _dispatchSlashCommand(BuildContext anchor) {
    if (controller.attachments.isNotEmpty ||
        controller.references.isNotEmpty ||
        controller.resourceIds.isNotEmpty) {
      return false;
    }
    final agent = controller.session.agent;
    final draft = composer.text;
    final claude = agent == 'claude-code'
        ? claudeCommandDecision(
            draft,
            owner: false,
            commands: controller.capabilities?.commands ?? const [],
          )
        : null;
    final codex = agent == 'codex' ? codexCommandDecision(draft) : null;
    if (claude == null && codex == null) return false;

    // 不带参数输入的命令，为其打开 AgentKib 对应的控制面板。
    final panel = claude != null
        ? agentKibPanel(command: claude.command, args: claude.args)?.name
        : codex?.panel?.name;
    if (panel != null) {
      unawaited(_openCommandPanel(panel, anchor));
      return true;
    }

    // 被拒命令映射到的 AgentKib 动作，以及保留草稿的原因。
    final Object? mapped = claude != null
        ? (claude.refusal != null
              ? agentKibCommand(
                  command: claude.command,
                  args: claude.args,
                  refusal: claude.refusal,
                )
              : null)
        : codex?.action;
    final refusal = claude != null ? claude.refusal : codex!.refusal;
    final key = commandFeatureKey(mapped);
    final runnable =
        mapped != null &&
        key != null &&
        controller.capabilities?.allows(key) == true;
    if (refusal != null && !runnable) {
      final reason = claude != null
          ? (unsupportedEffortReason(
                  command: claude.command,
                  args: claude.args,
                  refusal: claude.refusal,
                ) ??
                refusal)
          : refusal;
      setState(() {
        _commandNoticeDraft = draft;
        _commandNoticeReason = reason;
      });
      return true;
    }
    // CLI 自行执行的纯 Claude 命令（如 /compact、/context）：直接发送。
    if (mapped == null) return false;

    // `/plan <message>` 为以 Plan 模式运行的那一轮保留消息。
    final keptDraft = mapped is CodexSettingsAction ? mapped.draft : null;
    switch (mapped) {
      case CodexSendAction(:final prompt):
        unawaited(_sendCommandPrompt(prompt));
      case AgentKibSettingsCommand(:final model, :final effort):
        unawaited(
          _runControlAction('settings', {
            'model': ?model,
            'effort': ?effort,
          }, keptDraft),
        );
      case CodexSettingsAction(:final mode, :final model):
        unawaited(
          _runControlAction('settings', {
            'mode': ?mode,
            'model': ?model,
          }, keptDraft),
        );
      case AgentKibRenameCommand(:final name):
        unawaited(_runControlAction('rename', {'name': name}, keptDraft));
      case CodexRenameAction(:final name):
        unawaited(_runControlAction('rename', {'name': name}, keptDraft));
      case AgentKibGoalSetCommand(:final objective):
        unawaited(
          _runControlAction('goal-set', {
            'objective': objective,
            'intent': 'start',
          }, keptDraft),
        );
      case CodexGoalSetAction(:final objective):
        unawaited(
          _runControlAction('goal-set', {
            'objective': objective,
            'intent': 'start',
          }, keptDraft),
        );
      case CodexForkAction():
        unawaited(_runControlAction('fork', const {}, keptDraft));
      case CodexCompactAction():
        unawaited(_runCommandAction('compact', keptDraft));
      case CodexTerminalsCleanAction():
        unawaited(_runCommandAction('terminals-clean', keptDraft));
    }
    return true;
  }

  /// 打开无参命令映射到的 AgentKib 控制面板，然后清空草稿。
  Future<void> _openCommandPanel(String panel, BuildContext anchor) async {
    _afterCommand(null);
    switch (panel) {
      case 'settings':
        await controls.openSettings(context);
      case 'goal':
        await controls.openGoal(context);
      case 'actions':
        await showConversationMenu(
          context,
          anchorContext: anchor,
          controls: controls,
        );
      case 'files':
        if (!mounted) return;
        await Navigator.of(context).push<void>(
          MaterialPageRoute(
            builder: (_) => FilesScreen(
              host: controller.host,
              workspaceId: widget.session.workspaceId,
              sessionId: widget.session.id,
            ),
          ),
        );
    }
  }

  /// 执行一个 AgentKib 会话动作（分派前再次校验），执行成功后清空草稿，
  /// 若携带了 `/plan` 消息则保留它。
  Future<void> _runControlAction(
    String action,
    JsonMap parameters,
    String? keptDraft,
  ) async {
    final result = await controls.run(
      context, action, parameters: parameters, composerCommand: true,
    );
    if (result != null) _afterCommand(keptDraft);
  }

  /// 分派一个无参 Codex 命令动作（`/compact`、`/stop`）；未知结果由 controller
  /// 记录，绝不自动重放。
  Future<void> _runCommandAction(String action, String? keptDraft) async {
    final result = await _performControl(
      context,
      () => controller.commandAction(action),
    );
    if (!mounted || !controller.valid || result?.accepted != true) return;
    _afterCommand(keptDraft);
  }

  /// 以 AgentKib 为 `/review` 或 `/init` 写好的消息发送它。
  Future<void> _sendCommandPrompt(CodexCommandPrompt prompt) async {
    final text = codexCommandPrompt(context.strings, prompt);
    final result = await _performControl(
      context,
      () => controller.send(text),
      showError: false,
    );
    if (!mounted || !controller.valid || result?.accepted != true) return;
    _afterCommand(null);
    _bottom();
  }

  /// 把命令草稿清空为 [keptDraft]（除非携带了 `/plan` 消息，否则为空），
  /// 并关闭所有拒绝提示。
  void _afterCommand(String? keptDraft) {
    if (!mounted) return;
    final text = keptDraft ?? '';
    setState(() {
      composer.value = TextEditingValue(
        text: text,
        selection: TextSelection.collapsed(offset: text.length),
      );
      _commandNoticeDraft = null;
      _commandNoticeReason = null;
      _slashDismissed = null;
    });
  }

  bool get _hasDraftContent =>
      composer.text.trim().isNotEmpty ||
      controller.attachments.isNotEmpty ||
      controller.references.isNotEmpty ||
      controller.resourceIds.isNotEmpty;

  /// Plan mode as Codex's and DeepSeek Harness's own composers show and
  /// switch it: their collaboration mode, and Claude Code's permission mode,
  /// for the next turn.
  ({bool on, bool available}) get _plan {
    try {
      final embedded = controller.live?.settings;
      return _planIn(
        embedded?.sessionId == controller.session.id
            ? embedded
            : controller.host.cachedSessionSettings(controller.session.id),
      );
    } on FormatException {
      return (on: false, available: false);
    } on TypeError {
      return (on: false, available: false);
    }
  }

  /// Plan mode in a full settings read, as on the desktop: a managed
  /// session's live state carries only the values in effect, and the model
  /// label's projection leaves the modes out. A read from an earlier
  /// revision still shows plan mode, but switching it waits for a new read.
  ({bool on, bool available}) _planIn(SessionSettings? settings) {
    if (settings == null || settings.sessionId != controller.session.id) {
      return (on: false, available: false);
    }
    final revision = controller.live?.revision;
    final current = revision == null || settings.revision == revision;
    final claude = controller.session.agent == 'claude-code';
    final selection = settings.selected ?? settings.current;
    final on = claude
        ? (settings.selected?.permissionMode ??
                  settings.current.permissionMode) ==
              'plan'
        : selection.mode == 'plan' || selection.permissionMode == 'plan';
    final available =
        current &&
        settings.available &&
        controller.valid &&
        !controller.acting &&
        controls.allowed('settings') &&
        (claude
            ? settings.writable['permissionMode']?.available == true &&
                  settings.options.permissionModes.any((m) => m.id == 'plan')
            : settings.writable['mode']?.available == true &&
                  settings.options.collaborationModes.any(
                    (m) => m.id == 'plan',
                  ));
    return (on: on, available: available);
  }

  Future<void> _setPlan(bool on) async {
    await controls.run(
      context,
      'settings',
      parameters: controller.session.agent == 'claude-code'
          ? {'permissionMode': on ? 'plan' : 'default'}
          : {'mode': on ? 'plan' : 'default'},
    );
  }

  /// Turns plan mode on from the `/` menu: the `/plan` typed for it leaves
  /// the draft, as in Codex's composer.
  void _enterPlan(String draft) {
    final rest = withoutPlanCommand(draft);
    composer.value = TextEditingValue(
      text: rest,
      selection: TextSelection.collapsed(offset: rest.length),
    );
    _slashDismissed = null;
    setState(() {});
    unawaited(_setPlan(true));
  }

  String? _claudePermissionMode() {
    if (controller.session.agent != 'claude-code') return null;
    final settings = controller.effectiveSettings;
    final live = controller.live;
    final settingsMode =
        settings?.selected?.permissionMode ?? settings?.current.permissionMode;
    if (isTerminalClaudeSession(controller)) {
      return live?.permission?.mode ?? settingsMode;
    }
    return settingsMode ??
        (live?.permission?.previous == true ? null : live?.permission?.mode);
  }

  bool _permissionRisky() {
    final settings = controller.effectiveSettings;
    final policy = settings?.selected?.policyId ?? settings?.current.policyId;
    final mode = controller.session.agent == 'claude-code'
        ? _claudePermissionMode()
        : settings?.selected?.permissionMode ?? settings?.current.permissionMode;
    return isRiskyPermission(controller.session.agent, policy ?? mode);
  }

  String? _permissionLabel(BuildContext context) {
    final settings = controller.effectiveSettings;
    final locale = Localizations.localeOf(context);
    final policy = settings?.selected?.policyId ?? settings?.current.policyId;
    if (policy != null && policy.isNotEmpty) {
      return composerPermissionShortLabel(policy, locale) ??
          policyLabel(policy, locale)?.name ??
          settings?.options.policies
              .where((item) => item.id == policy)
              .firstOrNull
              ?.name ??
          policy;
    }
    if (controller.session.agent == 'claude-code') {
      final mode = _claudePermissionMode();
      if (mode == null || mode.isEmpty) return null;
      if (mode == 'auto') return claudePermissionLabel('auto', locale);
      return composerPermissionShortLabel(mode, locale) ??
          claudePermissionLabel(mode, locale) ??
          settings?.options.permissionModes
              .where((item) => item.id == mode)
              .firstOrNull
              ?.name ??
          mode;
    }
    final mode =
        settings?.selected?.permissionMode ?? settings?.current.permissionMode;
    if (mode == null || mode.isEmpty) return null;
    final s = context.strings;
    return switch (controller.session.agent) {
      'antigravity' =>
        composerPermissionShortLabel(mode, locale) ??
            s.antigravityPermissionName(mode),
      'devin' =>
        composerPermissionShortLabel(mode, locale) ??
            s.devinPermissionName(mode),
      _ =>
        composerPermissionShortLabel(mode, locale) ??
            settings?.options.permissionModes
                .where((item) => item.id == mode)
                .firstOrNull
                ?.name ??
            mode,
    };
  }
}

String attachmentMime(String name) =>
    switch (name.split('.').last.toLowerCase()) {
      'png' => 'image/png',
      'jpg' || 'jpeg' => 'image/jpeg',
      'gif' => 'image/gif',
      'webp' => 'image/webp',
      'heic' => 'image/heic',
      'pdf' => 'application/pdf',
      'txt' || 'md' || 'log' => 'text/plain',
      'json' => 'application/json',
      'csv' => 'text/csv',
      'tsv' => 'text/tab-separated-values',
      'zip' => 'application/zip',
      'xml' => 'application/xml',
      'yaml' || 'yml' => 'application/x-yaml',
      'mp4' => 'video/mp4',
      'mp3' => 'audio/mpeg',
      _ => 'application/octet-stream',
    };

/// The conversation's own header: a glass back button, the title (up to
/// two lines) over "Agent · computer", and the glass capsule with files and
/// "More". It is part of the body rather than a fixed-height app bar, so it
/// grows with the text instead of cutting it. [actions] receives the
/// capsule's context so menus can anchor to it.
/// 一条转录条目：要么是一组渲染为消息卡片或折叠工具组的条目，
/// 要么是某一轮的文件汇总。
class _TranscriptBlock {
  _TranscriptBlock.row(this.items)
    : files = false,
      process = null,
      anchor = null;
  _TranscriptBlock.process(this.items, this.process, {this.anchor})
    : files = false;
  _TranscriptBlock.files(this.items)
    : files = true,
      process = null,
      anchor = null;

  final List<ConversationItem> items;
  final bool files;
  final ProcessTurn? process;
  final ConversationItem? anchor;
}

class SafeMarkdown extends StatefulWidget {
  const SafeMarkdown(this.text, {super.key, this.onOpenFile});
  final String text;

  /// Opens a file the text refers to, by a Markdown link to a local path or
  /// a path in a code span. Without it, file references stay plain text.
  final ValueChanged<String>? onOpenFile;
  @override
  State<SafeMarkdown> createState() => _SafeMarkdownState();
}

class _SafeMarkdownState extends State<SafeMarkdown> {
  static final _fileSyntaxes = [FileCodeSyntax()];
  ValueChanged<String?>? _readLink;
  ValueChanged<String>? get onOpenFile => widget.onOpenFile;

  void _tapLink(String? href) {
    final readLink = _readLink;
    if (readLink != null) {
      readLink(href);
      return;
    }
    final openFile = onOpenFile;
    final reference = openFile == null ? null : fileReference(href);
    if (reference != null) {
      openFile!(reference);
      return;
    }
    final uri = Uri.tryParse(href ?? '');
    if (uri != null) unawaited(openWebPage(context, uri));
  }

  Uri? _selectedLoopback(EditableTextState editor) {
    final selection = editor.textEditingValue.selection;
    if (!selection.isValid || selection.isCollapsed) return null;
    final text = editor.renderEditable.text;
    TapGestureRecognizer? linkAt(int offset) {
      final span = text?.getSpanForPosition(TextPosition(offset: offset));
      final link = span is TextSpan ? span.recognizer : null;
      return link is TapGestureRecognizer ? link : null;
    }

    final link = linkAt(selection.start);
    if (link == null || !identical(link, linkAt(selection.end - 1))) {
      return null;
    }

    // Markdown exposes the href through onTapLink, not through its text span.
    // For this synchronous lookup, capture the href before routing any action.
    String? href;
    _readLink = (value) => href = value;
    try {
      link.onTap?.call();
    } finally {
      _readLink = null;
    }
    final uri = Uri.tryParse(href ?? '');
    return uri != null && isWebPage(uri) && isComputerLoopback(uri) ? uri : null;
  }

  Widget _selectionMenu(BuildContext context, EditableTextState editor) {
    final loopback = _selectedLoopback(editor);
    return AdaptiveTextSelectionToolbar.buttonItems(
      anchors: editor.contextMenuAnchors,
      buttonItems: [
        ...editor.contextMenuButtonItems,
        if (loopback != null)
          ContextMenuButtonItem(
            label: context.strings.copyLink,
            onPressed: () {
              editor.hideToolbar();
              unawaited(
                Clipboard.setData(ClipboardData(text: loopback.toString())),
              );
            },
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => MarkdownOverflowHints(
    child: MarkdownBody(
      // The text is parsed again only when it changes; a new key parses it
      // again when file links come or go.
      key: ValueKey(onOpenFile != null),
      data: widget.text,
      selectable: true,
      contextMenuBuilder: _selectionMenu,
      inlineSyntaxes: onOpenFile == null ? null : _fileSyntaxes,
      onTapLink: (_, href, _) {
        _tapLink(href);
      },
      imageBuilder: (uri, _, alt) {
        final label = alt?.trim().isNotEmpty == true
            ? alt!
            : context.strings.photo;
        if (uri.scheme == 'https' && uri.userInfo.isEmpty) {
          return ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 280),
            child: Image.network(
              uri.toString(),
              semanticLabel: alt,
              errorBuilder: (_, _, _) => Text(label),
            ),
          );
        }
        final local =
            !uri.hasAuthority || uri.scheme == 'file' && uri.host.isEmpty;
        final reference = local ? fileReference(uri.toString()) : null;
        final openFile = onOpenFile;
        if (reference == null || openFile == null) return Text(label);
        return Semantics(
          link: true,
          child: InkWell(
            onTap: () => openFile(reference),
            child: Text(label, style: appMarkdownStyle(context).a),
          ),
        );
      },
      styleSheet: appMarkdownStyle(context),
  ),
  );
}

class MessageCard extends StatelessWidget {
  const MessageCard({
    super.key,
    required this.item,
    this.presentationId,
    this.controller,
    this.contentKey,
    this.paneWidth,
  });
  final ConversationItem item;
  final String? presentationId;
  final ConversationController? controller;
  final Key? contentKey;
  final double? paneWidth;
  void _details(BuildContext context) =>
      showMessageDetails(context, item, controller: controller);
  @override
  Widget build(BuildContext context) {
    if (item.isCompactionBoundary) {
      return CompactionBoundaryDivider(item: item);
    }
    final user = item.kind == 'user-message';
    final workerReports = item.workerReports;
    if (user && workerReports != null && workerReports.parts.isNotEmpty) {
      return WorkerReportCard(
        item: item,
        report: workerReports,
        controller: controller,
        teamMembers: controller?.projectAgentTeamMembers,
      );
    }
    final colors = Theme.of(context).colorScheme;
    final conversation = controller;
    final sentAttachments = !isToolItem(item) || item.questionnaire != null
        ? item.attachments
        : const <ConversationSentAttachment>[];
    final sentImageIds = {
      for (final attachment in sentAttachments)
        if (attachment.imageId != null) attachment.imageId!,
    };
    final nativeImages = item.images;
    final nativeImageIds = {for (final image in nativeImages) image.id};
    final images = conversation == null
        ? const <ConversationImage>[]
        : [
            for (final image in nativeImages)
              if (!sentImageIds.contains(image.id)) image,
          ];
    final totalAttachments = math.max(
      0,
      math.max(
        item.attachmentCount,
        nativeImages.length +
            sentAttachments
                .where(
                  (attachment) =>
                      attachment.imageId == null ||
                      !nativeImageIds.contains(attachment.imageId),
                )
                .length,
      ),
    );
    final otherAttachments = math.max(
      0,
      totalAttachments - images.length - sentAttachments.length,
    );
    if (item.questionnaire case final questionnaire?) {
      final Widget? attachments =
          images.isEmpty && sentAttachments.isEmpty && otherAttachments <= 0
          ? null
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (images.isNotEmpty)
                  MessageImages(
                    client: conversation!.client,
                    sessionId: conversation.session.id,
                    images: images,
                    alignEnd: false,
                  ),
                if (sentAttachments.isNotEmpty)
                  Padding(
                    padding: EdgeInsets.only(top: images.isNotEmpty ? 6 : 0),
                    child: SentAttachmentStrip(
                      attachments: sentAttachments,
                      client: conversation?.client,
                      sessionId: conversation?.session.id,
                      alignEnd: false,
                    ),
                  ),
                if (otherAttachments > 0)
                  Padding(
                    padding: EdgeInsets.only(
                      top: images.isNotEmpty || sentAttachments.isNotEmpty
                          ? 6
                          : 0,
                    ),
                    child: Text(
                      '📎 $otherAttachments',
                      style: Theme.of(context).textTheme.labelSmall,
                    ),
                  ),
              ],
            );
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: HistoryQuestionCard(
          key: ValueKey('history-question:${item.id}'),
          questionnaire: questionnaire,
          attachments: attachments,
        ),
      );
    }
    if (isToolItem(item)) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: ToolDetailRow(item: item),
      );
    }
    // Native images (e.g. Codex image blocks) render above the bubble; structured
    // sent attachments render below the message bubble (or right-aligned alone
    // with no empty bubble when the message has no text).
    final text = user
        ? displayUserMessageText(item.content, item.images)
        : item.content;
    final bubble =
        text.trim().isNotEmpty || otherAttachments > 0 || item.truncated;
    if (!bubble && images.isEmpty && sentAttachments.isEmpty) {
      return const SizedBox.shrink();
    }
    final displayText = text.length > 40000
        ? String.fromCharCodes(text.runes.take(40000))
        : text;
    final body = SafeMarkdown(
      key: text.trim().isEmpty ? null : contentKey,
      displayText,
      onOpenFile: conversation == null || conversation.host.access?.device?.files != true
          ? null
          : (reference) => openFileReference(context, conversation, reference),
    );
    const receiptSpace = 14.0;
    final message = Padding(
      padding: EdgeInsets.fromLTRB(0, user ? 14 : 12, 0, user ? receiptSpace : 16),
      child: Align(
        alignment: user ? Alignment.centerRight : Alignment.centerLeft,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth:
                (paneWidth ?? MediaQuery.sizeOf(context).width) *
                (user ? .83 : 1),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: user
                ? CrossAxisAlignment.end
                : CrossAxisAlignment.start,
            children: [
              if (images.isNotEmpty)
                MessageImages(
                  key: bubble || sentAttachments.isNotEmpty ? null : contentKey,
                  client: conversation!.client,
                  sessionId: conversation.session.id,
                  images: images,
                  alignEnd: user,
                ),
              if (images.isNotEmpty && bubble) const SizedBox(height: 8),
              if (bubble)
                DecoratedBox(
                  key: user
                      ? ValueKey(
                          'user-message-bubble:${presentationId ?? item.id}',
                        )
                      : null,
                  decoration: BoxDecoration(
                    color: user
                        ? colors.surfaceContainerHigh
                        : Colors.transparent,
                    borderRadius: BorderRadius.circular(AppRadius.lg),
                  ),
                  child: Padding(
                    padding: EdgeInsets.all(user ? 16 : 4),
                    child: Column(
                      key: text.trim().isEmpty ? contentKey : null,
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (item.cliOutput)
                          Container(
                            key: text.trim().isEmpty ? null : contentKey,
                            width: double.infinity,
                            padding: const EdgeInsets.all(10),
                            decoration: BoxDecoration(
                              color: AppColors.of(context).surface2,
                              border: Border.all(
                                color: AppColors.of(context).separator,
                              ),
                              borderRadius: BorderRadius.circular(AppRadius.sm),
                            ),
                            child: SelectableText(
                              text.length > 40000
                                  ? String.fromCharCodes(text.runes.take(40000))
                                  : text,
                              style: appMono.copyWith(
                                fontSize: 12,
                                height: 1.45,
                                color: AppColors.of(context).textPrimary,
                              ),
                            ),
                          )
                        else
                          if (user) UserMessageFold(child: body) else body,
                        if (text.length > 40000)
                          TextButton(
                            onPressed: () => _details(context),
                            child: Text(context.strings.details),
                          ),
                        if (otherAttachments > 0)
                          Padding(
                            padding: const EdgeInsets.only(top: 8),
                            child: Text(
                              '📎 $otherAttachments',
                              style: Theme.of(context).textTheme.labelSmall,
                            ),
                          ),
                        if (item.truncated)
                          Text(
                            context.strings.truncated,
                            style: Theme.of(context).textTheme.labelSmall,
                          ),
                      ],
                    ),
                  ),
                ),
              if (sentAttachments.isNotEmpty) ...[
                if (bubble || images.isNotEmpty) const SizedBox(height: 8),
                SentAttachmentStrip(
                  key: bubble ? null : contentKey,
                  attachments: sentAttachments,
                  client: conversation?.client,
                  sessionId: conversation?.session.id,
                  alignEnd: user,
                ),
              ],
            ],
          ),
        ),
      ),
    );
    if (!user) return message;
    final receiptDeadline = conversation?.messageReceiptDeadline(item);
    final sending = conversation?.draftSendingFor(item) == true;
    final failed = conversation?.draftFailedFor(item) == true;
    final canRestoreDraft = failed && conversation?.hasDraft == false;
    return Stack(
      children: [
        message,
        if (sending || failed)
          PositionedDirectional(
            end: 0,
            bottom: 0,
            height: receiptSpace,
            child: sending
                ? SizedBox.square(
                    dimension: receiptSpace,
                    child: DelayedSpinner(
                      key: const ValueKey('message-send-spinner'),
                      size: 12,
                      delay: conversation!.draftWaitingForSettings(item)
                          ? Duration.zero
                          : const Duration(milliseconds: 300),
                    ),
                  )
                : GestureDetector(
                    onTap: canRestoreDraft
                        ? () => conversation!.recoverDraft(item)
                        : item.content.isEmpty
                        ? null
                        : () => unawaited(
                            Clipboard.setData(ClipboardData(text: item.content)),
                          ),
                    child: Text(
                      canRestoreDraft
                          ? context.strings.restoreMessageDraft
                          : context.strings.copy,
                      style: Theme.of(context).textTheme.labelSmall,
                    ),
                  ),
          )
        else if (receiptDeadline != null)
          PositionedDirectional(
            end: 0,
            bottom: 0,
            // Use the row's existing bottom gap so settling never shifts history.
            height: receiptSpace,
            child: _MessageReceiptStatus(
              key: ValueKey(receiptDeadline),
              messageId: presentationId ?? item.id,
              deadline: receiptDeadline,
            ),
          ),
      ],
    );
  }
}

class _MessageReceiptStatus extends StatefulWidget {
  const _MessageReceiptStatus({
    super.key,
    required this.messageId,
    required this.deadline,
  });

  final String messageId;
  final DateTime deadline;

  @override
  State<_MessageReceiptStatus> createState() => _MessageReceiptStatusState();
}

class _MessageReceiptStatusState extends State<_MessageReceiptStatus> {
  late final Timer _reveal;
  Timer? _grace;
  bool _visible = false;
  bool _unconfirmed = false;

  @override
  void initState() {
    super.initState();
    _reveal = Timer(const Duration(milliseconds: 300), () {
      setState(() => _visible = true);
    });
    final remaining = widget.deadline.difference(DateTime.now());
    if (remaining <= Duration.zero) {
      _unconfirmed = true;
    } else {
      _grace = Timer(remaining, () => setState(() => _unconfirmed = true));
    }
  }

  @override
  void dispose() {
    _reveal.cancel();
    _grace?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_visible) return const SizedBox.shrink();
    final theme = Theme.of(context);
    return IgnorePointer(
      child: Semantics(
        liveRegion: true,
        child: FittedBox(
          fit: BoxFit.scaleDown,
          alignment: AlignmentDirectional.centerEnd,
          child: Text(
            key: ValueKey('message-receipt:${widget.messageId}'),
            _unconfirmed
                ? context.strings.reasonControlOutcomeUnconfirmed
                : context.strings.statusChecking,
            style: theme.textTheme.labelSmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      ),
    );
  }
}

/// The full content of a message or tool call on its own page. A tool call
/// shows its name, status and duration above its output; when the computer
/// sends no output the page says so rather than showing an empty box.
Future<void> showMessageDetails(
  BuildContext context,
  ConversationItem item, {
  ConversationController? controller,
}) => Navigator.push<void>(
  context,
  MaterialPageRoute(
    builder: (_) => _MessageDetails(item: item, controller: controller),
  ),
);

class _MessageDetails extends StatelessWidget {
  const _MessageDetails({required this.item, this.controller});
  final ConversationItem item;
  final ConversationController? controller;
  @override
  Widget build(BuildContext context) {
    Widget page() {
      final s = context.strings, colors = AppColors.of(context);
      final valid = controller?.valid != false;
      final tool = isToolItem(item);
      final session = controller?.session;
      final content = item.content;
      final copy = content.trim().isNotEmpty
          ? content
          : structuredToolCopy(item.tool);
      return Scaffold(
        appBar: appNavigationBar(
          context,
          title: !valid
              ? s.details
              : tool
              ? s.toolOutput
              : s.details,
          subtitle: valid && session != null
              ? [
                  if (session.title.trim().isNotEmpty) session.title.trim(),
                  agentName(session.agent),
                ].join(' · ')
              : null,
          actions: [
            if (valid && copy.isNotEmpty)
              LiquidGlassAction(
                id: 'details-copy',
                label: s.copy,
                icon: Icons.copy_outlined,
                sfSymbol: 'doc.on.doc',
                onPressed: () async {
                  await Clipboard.setData(ClipboardData(text: copy));
                  if (context.mounted) showAppToast(context, s.copied);
                },
              ),
          ],
        ),
        body: !valid
            ? const HostChangedState()
            : ListView(
                padding: const EdgeInsets.fromLTRB(
                  AppSpace.gutter,
                  8,
                  AppSpace.gutter,
                  32,
                ),
                children: [
                  if (tool) ...[
                    _ToolHeader(item: item),
                    const SizedBox(height: 12),
                  ],
                  if (item.truncated) ...[
                    InlineNotice(
                      key: const ValueKey('details-truncated'),
                      icon: Icons.content_cut,
                      text: s.truncated,
                    ),
                    const SizedBox(height: 12),
                  ],
                  if (tool && item.tool != null)
                    Container(
                      key: const ValueKey('details-tool'),
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: colors.surface,
                        borderRadius: BorderRadius.circular(AppRadius.lg),
                      ),
                      child: ToolDetailBody(
                        tool: item.tool!,
                        scrollable: false,
                      ),
                    )
                  else if (content.trim().isEmpty)
                    Container(
                      key: const ValueKey('details-empty'),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 24,
                        vertical: 32,
                      ),
                      decoration: BoxDecoration(
                        color: colors.surface,
                        borderRadius: BorderRadius.circular(AppRadius.lg),
                      ),
                      child: Column(
                        children: [
                          Icon(
                            tool ? Icons.terminal : Icons.notes,
                            size: 32,
                            color: colors.textTertiary,
                          ),
                          const SizedBox(height: 12),
                          Text(
                            tool ? s.noToolOutput : s.empty,
                            textAlign: TextAlign.center,
                            style: AppText.rowTitle.copyWith(
                              fontWeight: FontWeight.w400,
                              color: colors.textSecondary,
                            ),
                          ),
                        ],
                      ),
                    )
                  else
                    Container(
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: colors.surface,
                        borderRadius: BorderRadius.circular(AppRadius.lg),
                      ),
                      child: SelectableText(
                        content,
                        key: const ValueKey('details-content'),
                        style: appMono.copyWith(
                          fontSize: 13,
                          height: 1.5,
                          color: colors.textPrimary,
                        ),
                      ),
                    ),
                ],
              ),
      );
    }

    return controller == null
        ? page()
        : ListenableBuilder(listenable: controller!, builder: (_, _) => page());
  }
}

/// A tool call's name, how long it took and its status, above its output.
class _ToolHeader extends StatelessWidget {
  const _ToolHeader({required this.item});
  final ConversationItem item;

  @override
  Widget build(BuildContext context) {
    final s = context.strings, colors = AppColors.of(context);
    final status = item.toolStatus;
    final tone = switch (status) {
      'completed' || 'success' || 'succeeded' => AppStatus.completed,
      'failed' || 'error' || 'declined' => AppStatus.failed,
      'running' ||
      'in_progress' ||
      'inProgress' ||
      'pending' => AppStatus.running,
      _ => AppStatus.idle,
    };
    final duration = item.durationMs;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(AppRadius.lg),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) => Row(
          children: [
            ExcludeSemantics(
              child: Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: colors.surface2,
                  borderRadius: BorderRadius.circular(AppRadius.md),
                ),
                child: Icon(
                  switch (toolKind(item)) {
                    ToolKind.command => Icons.terminal,
                    ToolKind.fileChange => Icons.edit_note,
                    ToolKind.other => Icons.build_outlined,
                  },
                  size: AppIconSize.regular,
                  color: colors.textPrimary,
                ),
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    item.tool != null
                        ? toolDetailTitle(s, item, item.tool!)
                        : item.toolName ?? item.kind,
                    style: appMono.copyWith(
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                      color: colors.textPrimary,
                    ),
                  ),
                  if (duration != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Text(
                        s.turnTook(toolDuration(s, duration)),
                        style: AppText.rowSubtitle.copyWith(
                          color: colors.textSecondary,
                        ),
                      ),
                    ),
                ],
              ),
            ),
            if (status != null) ...[
              const SizedBox(width: 8),
              // Stays at the trailing edge; yields to the name at large text.
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: constraints.maxWidth * .4,
                ),
                child: StatusTag(tone, label: s.toolStatusLabel(status)),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Workspace files to send with the next message, a folder at a time with
/// the path above it. Choices stay here until "Add" hands them to the
/// composer; leaving without adding changes nothing.
class ResourcePicker extends StatefulWidget {
  const ResourcePicker({super.key, required this.controller});
  final ConversationController controller;
  @override
  State<ResourcePicker> createState() => _ResourcePickerState();
}

class _ResourcePickerState extends State<ResourcePicker> {
  /// The folders entered from the workspace root, for the path.
  final _path = <({String id, String name})>[];
  String? _directory;
  late final Set<String> _chosen = {...widget.controller.resourceIds};
  final _names = <String, String>{};
  late Future<SessionResources> data = _load();

  Future<SessionResources> _load() => widget.controller.client.sessionResources(
    widget.controller.session.id,
    agent: widget.controller.session.agent,
    directoryId: _directory,
  );

  void _go(void Function() change) => setState(() {
    change();
    data = _load();
  });

  /// Hands the choices to the composer; each change is checked there again.
  void _add() {
    final c = widget.controller, current = {...c.resourceIds};
    for (final id in [
      ...current.difference(_chosen),
      ..._chosen.difference(current),
    ]) {
      c.toggleResource(id);
    }
    Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.controller,
    builder: (context, _) {
      final s = context.strings, c = widget.controller;
      final workspace = c.host.catalog?.workspaces
          ?.where((value) => value.id == c.session.workspaceId)
          .firstOrNull
          ?.name;
      final branch = c.session.gitBranch;
      final allowed =
          c.canControl && c.capabilities?.allows('resources') == true;
      final changed =
          _chosen.length != c.resourceIds.length ||
          !_chosen.containsAll(c.resourceIds);
      final names = [for (final id in _chosen) ?_names[id]];
      return Scaffold(
        extendBody: c.valid,
        extendBodyBehindAppBar: true,
        appBar: appNavigationBar(
          context,
          title: s.resources,
          subtitle: [
            ?workspace,
            if (branch != null && branch.isNotEmpty) branch,
          ].join(' · ').ifEmpty,
        ),
        bottomNavigationBar: !c.valid
            ? null
            : SelectionBar(
                title: s.selectedCount(_chosen.length),
                detail: names.isEmpty ? null : names.join('、'),
                actionLabel: s.add,
                actionId: 'resources-add',
                onAction: allowed && changed ? _add : null,
              ),
        body: Builder(
          builder: (context) {
            final bodyPadding = MediaQuery.paddingOf(context);
            final topClearance = bodyPadding.top;
            final bottomClearance = c.valid ? bodyPadding.bottom : 0.0;
            if (!c.valid) {
              return Padding(
                padding: EdgeInsets.only(top: topClearance),
                child: const HostChangedState(),
              );
            }
            return FutureBuilder<SessionResources>(
              future: data,
              builder: (context, snapshot) {
                if (snapshot.hasError) {
                  return AppScrollEdgeEffect(
                    top: topClearance,
                    bottom: bottomClearance + 12,
                    child: ListView(
                      padding: EdgeInsets.fromLTRB(
                        AppSpace.gutter,
                        topClearance + 12,
                        AppSpace.gutter,
                        bottomClearance + 24,
                      ),
                      children: [
                        ErrorNotice(
                          snapshot.error!,
                          retry: () => setState(() => data = _load()),
                        ),
                      ],
                    ),
                  );
                }
                final value = snapshot.data;
                if (value == null) {
                  return Padding(
                    padding: EdgeInsets.only(
                      top: topClearance,
                      bottom: bottomClearance,
                    ),
                    child: const DelayedSpinner(),
                  );
                }
                final root = workspace ?? s.resources;
                final parentName = _path.length > 1
                    ? _path[_path.length - 2].name
                    : root;
                return AppScrollEdgeEffect(
                  top: topClearance,
                  bottom: bottomClearance + 12,
                  child: ListView(
                    padding: EdgeInsets.fromLTRB(
                      AppSpace.gutter,
                      topClearance + 4,
                      AppSpace.gutter,
                      bottomClearance + 24,
                    ),
                    children: [
                      Breadcrumb(
                        parts: [root, for (final part in _path) part.name],
                        onSelect: (index) => _go(() {
                          _directory = index == 0
                              ? null
                              : _path[index - 1].id;
                          _path.removeRange(index, _path.length);
                        }),
                      ),
                      const SizedBox(height: 8),
                      AppGroup(
                        separatorIndent: FileEntryRow.textInset,
                        children: [
                          if (value.parentId != null)
                            FileEntryRow(
                              key: const ValueKey('resource-parent'),
                              icon: Icons.subdirectory_arrow_left,
                              name: s.parent,
                              detail: parentName,
                              onTap: () => _go(() {
                                _directory = value.parentId;
                                if (_path.isNotEmpty) _path.removeLast();
                              }),
                            ),
                          for (final item in value.resources)
                            if (item.navigationId != null)
                              FileEntryRow(
                                key: ValueKey('resource-${item.id}'),
                                icon: Icons.folder_outlined,
                                name: item.name,
                                chevron: true,
                                onTap: () => _go(() {
                                  _directory = item.navigationId;
                                  _path.add((
                                    id: item.navigationId!,
                                    name: item.name,
                                  ));
                                }),
                              )
                            else
                              FileEntryRow(
                                key: ValueKey('resource-${item.id}'),
                                icon: fileIcon(item.name),
                                name: item.name,
                                selected: _chosen.contains(item.id),
                                enabled: allowed && item.available,
                                onTap: () => setState(() {
                                  _names[item.id] = item.name;
                                  if (!_chosen.remove(item.id)) {
                                    _chosen.add(item.id);
                                  }
                                }),
                              ),
                        ],
                      ),
                    ],
                  ),
                );
              },
            );
          },
        ),
      );
    },
  );
}

extension on String {
  /// Null instead of an empty line.
  String? get ifEmpty => isEmpty ? null : this;
}
