import 'dart:async';
import 'dart:math' as math;
import 'package:agentkib_client/agentkib_client.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:url_launcher/url_launcher.dart';
import '../core/strings.dart';
import '../files/files_screen.dart';
import '../history/history_search_screen.dart';
import '../ui/chrome.dart';
import '../ui/common.dart';
import '../ui/markdown.dart';
import '../ui/agent_identity.dart';
import '../ui/popover_menu.dart';
import '../ui/tool_activity.dart';
import '../ui/verify_card.dart';
import 'conversation_controller.dart';
import 'chat_composer.dart';
import 'conversation_controls.dart';
import 'conversation_menu.dart';
import 'conversation_status.dart';
import 'request_prompts.dart';
import 'conversation_state_store.dart';
import '../ui/tokens.dart';
import 'interaction_screen.dart';
export 'interaction_screen.dart';

class ConversationScreen extends ConsumerStatefulWidget {
  const ConversationScreen({super.key, required this.session});
  final SessionSummary session;
  @override
  ConsumerState<ConversationScreen> createState() => _ConversationScreenState();
}

class _ConversationScreenState extends ConsumerState<ConversationScreen>
    with WidgetsBindingObserver {
  late final ConversationController controller;
  late final ConversationControls controls;
  late final ConversationStateStore stateStore;
  final composer = TextEditingController();
  late final ScrollController scroll;
  final _viewport = GlobalKey();
  final _messageKeys = <String, GlobalKey>{};
  bool _restoring = false, _adjustingScroll = false;
  bool _captureScheduled = false, _bottomScheduled = false;
  bool _nearBottom = true, _hasNewMessages = false;
  int _itemCount = 0;
  int _acknowledgement = 0;
  Map<String, String> _content = {};
  String _stream = '';
  (int, int?, String?)? _draftMenuSnapshot;

  /// Folded tool runs the person opened, by the first call's ID.
  final _expandedTools = <String>{};
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    stateStore = ref.read(conversationStateProvider);
    controller = stateStore.acquire(widget.session);
    controls = ConversationControls(controller);
    scroll = ScrollController(
      initialScrollOffset: controller.readingPosition.followLatest
          ? 0
          : controller.readingPosition.scrollOffset,
    );
    composer.text = controller.draftText;
    _nearBottom = controller.readingPosition.followLatest;
    _restoring = !_nearBottom && controller.items.isNotEmpty;
    _itemCount = controller.items.length;
    _acknowledgement = controller.draftAcknowledgement;
    final resuming = controller.suspended;
    controller.addListener(_changed);
    composer.addListener(() => controller.updateDraft(composer.text));
    scroll.addListener(() {
      if (scroll.hasClients && !_adjustingScroll && !_restoring) {
        _nearBottom = scroll.position.extentAfter < 100;
        _scheduleCapture();
      }
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _restoreReading(initial: true);
      // The queue's length shows in the "More" menu; the capabilities it
      // depends on arrive with the conversation.
      unawaited(
        (resuming ? _resume() : controller.initialize()).then(
          (_) => mounted ? controls.load(capabilities: false) : null,
        ),
      );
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
    final viewport = _viewport.currentContext?.findRenderObject();
    if (viewport is! RenderBox || !viewport.attached || !viewport.hasSize) {
      return;
    }
    final top = viewport.localToGlobal(Offset.zero).dy;
    for (final item in controller.items) {
      final render = _messageKeys[item.id]?.currentContext?.findRenderObject();
      if (render is! RenderBox || !render.hasSize) continue;
      final offset = render.localToGlobal(Offset.zero).dy - top;
      if (offset + render.size.height > 0 && offset < viewport.size.height) {
        position.itemId = item.id;
        position.viewportOffset = offset;
        break;
      }
    }
  }

  void _restoreReading({bool initial = false}) {
    if (!mounted || !scroll.hasClients || !controller.valid) return;
    final position = controller.readingPosition;
    if (position.historyCacheEpoch != null &&
            position.historyCacheEpoch !=
                controller.history.historyCacheEpoch ||
        position.itemId != null &&
            !controller.items.any((item) => item.id == position.itemId)) {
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
    final render = _messageKeys[position.itemId]?.currentContext
        ?.findRenderObject();
    final viewport = _viewport.currentContext?.findRenderObject();
    if (render is RenderBox &&
        viewport is RenderBox &&
        render.hasSize &&
        viewport.hasSize) {
      final actual =
          render.localToGlobal(Offset.zero).dy -
          viewport.localToGlobal(Offset.zero).dy;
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

  void _changed() {
    if (!mounted) return;
    if (!_nearBottom) _captureReading();
    if (!controller.valid) composer.clear();
    if (_acknowledgement != controller.draftAcknowledgement) {
      _acknowledgement = controller.draftAcknowledgement;
      if (composer.text == controller.acknowledgedDraft) composer.clear();
    }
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
    setState(() {
      if (newContent && !_nearBottom) _hasNewMessages = true;
    });
    if (newContent && _nearBottom && !_restoring && !controller.loadingMore) {
      _bottom(animated: false);
    } else if (!_nearBottom) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _restoreReading());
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
      if (!mounted || !scroll.hasClients) return;
      if (animated && !MediaQuery.disableAnimationsOf(context)) {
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
      setState(() => _hasNewMessages = false);
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached ||
        state == AppLifecycleState.hidden) {
      controller.suspend();
    }
    if (state == AppLifecycleState.resumed) unawaited(_resume());
  }

  Future<void> _resume() => controller.resume();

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

  Future<void> _send() async {
    final text = composer.text;
    final result = await perform(context, () => controller.send(text));
    if (!mounted || !controller.valid) return;
    if (result?.accepted == true) {
      if (composer.text == text) composer.clear();
      _bottom();
    }
    if (result != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            result.accepted
                ? context.strings.accepted
                : context.strings.uncertain,
          ),
        ),
      );
    }
  }

  Future<void> _submitAlternative(String operation) async {
    final text = composer.text;
    final snapshot = _draftMenuSnapshot;
    _draftMenuSnapshot = null;
    if (!mounted || !controller.valid) return;
    final result = await perform(context, () {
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
      return controller.submitDraft(operation, text);
    });
    if (!mounted || !controller.valid || result == null) return;
    if (result.accepted && composer.text == text) composer.clear();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          result.accepted
              ? context.strings.accepted
              : context.strings.uncertain,
        ),
      ),
    );
  }

  /// The "+" menu: a file, a photo or a new one from the camera, workspace
  /// resources and a history reference. What the computer has not granted
  /// stays in the menu, disabled with the reason.
  Future<void> _add(BuildContext anchor) async {
    final s = context.strings, device = controller.host.access?.device;
    final uploadReason = device?.attachments != true
        ? s.enableOnComputer
        : controller.capabilities?.allows('attachments') != true
        ? s.unsupported
        : null;
    final upload = controller.valid && controller.canUpload;
    final resources = controller.capabilities?.allows('resources') == true;
    final history = controller.host.access?.historySearch == true;
    final choice = await showPopoverMenu<String>(
      context,
      anchorContext: anchor,
      semanticLabel: s.attach,
      sections: [
        [
          PopoverMenuItem(
            id: 'add-file',
            value: 'file',
            label: s.pickFile,
            icon: Icons.insert_drive_file_outlined,
            enabled: upload,
            reason: uploadReason,
          ),
          PopoverMenuItem(
            id: 'add-photo',
            value: 'photo',
            label: s.photo,
            icon: Icons.image_outlined,
            enabled: upload,
            reason: uploadReason,
          ),
          PopoverMenuItem(
            id: 'add-camera',
            value: 'camera',
            label: s.takePhoto,
            icon: Icons.photo_camera_outlined,
            enabled: upload,
            reason: uploadReason,
          ),
        ],
        [
          PopoverMenuItem(
            id: 'add-resources',
            value: 'resources',
            label: s.workspaceResources,
            icon: Icons.account_tree_outlined,
            enabled: resources && controller.canControl,
            reason: resources ? null : s.unsupported,
          ),
          PopoverMenuItem(
            id: 'add-history',
            value: 'history',
            label: s.referenceHistory,
            icon: Icons.history,
            enabled: history && controller.valid,
            reason: history ? null : s.enableOnComputer,
          ),
        ],
      ],
    );
    if (!mounted || !controller.valid || choice == null) return;
    switch (choice) {
      case 'file':
        if (!controller.canUpload) return;
        final result = await perform(
          context,
          () =>
              FilePicker.pickFiles(withReadStream: true, allowMultiple: false),
        );
        if (!mounted || !controller.valid || result == null) return;
        for (final file in result.files) {
          if (file.readStream != null) {
            await perform(
              context,
              () => controller.upload(
                file.name,
                attachmentMime(file.name),
                file.readStream!,
                file.size,
              ),
            );
          }
        }
      case 'photo' || 'camera':
        if (!controller.canUpload) return;
        final file = await perform(
          context,
          () => ImagePicker().pickImage(
            source: choice == 'camera'
                ? ImageSource.camera
                : ImageSource.gallery,
          ),
        );
        if (!mounted || !controller.valid || file == null) return;
        final length = await file.length();
        if (!mounted || !controller.valid) return;
        await perform(
          context,
          () => controller.upload(
            file.name,
            file.mimeType ?? attachmentMime(file.name),
            file.openRead(),
            length,
          ),
        );
      case 'resources':
        await _resources();
      case 'history':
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

  @override
  void dispose() {
    _captureReading();
    WidgetsBinding.instance.removeObserver(this);
    controller.removeListener(_changed);
    controls.dispose();
    stateStore.release(controller);
    composer.dispose();
    scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = context.strings,
        live = controller.live,
        access = controller.host.access?.device;
    final title = widget.session.title.isEmpty
        ? s.sessions
        : widget.session.title;
    final computer = controller.host.current?.name;
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            _ConversationHeader(
              title: title,
              detail: [
                agentName(widget.session.agent),
                if (computer != null && computer.isNotEmpty) computer,
              ].join(' · '),
              actions: (anchor) => [
                if (access?.files == true)
                  LiquidGlassAction(
                    id: 'conversation-files',
                    label: s.files,
                    sfSymbol: 'folder',
                    icon: Icons.folder_open_outlined,
                    onPressed: !controller.valid
                        ? null
                        : () => Navigator.push<void>(
                            context,
                            MaterialPageRoute(
                              builder: (_) => FilesScreen(
                                host: controller.host,
                                workspaceId: widget.session.workspaceId,
                                sessionId: widget.session.id,
                              ),
                            ),
                          ),
                  ),
                LiquidGlassAction(
                  id: 'conversation-controls',
                  label: s.controls,
                  sfSymbol: 'ellipsis',
                  icon: Icons.more_horiz,
                  onPressed: !controller.valid
                      ? null
                      : () => showConversationMenu(
                          context,
                          anchorContext: anchor,
                          controls: controls,
                        ),
                ),
              ],
            ),
            ConversationStatusStrip(
              controller: controller,
              onOpenRequests: _openRequests,
            ),
            if (!controller.valid)
              Expanded(
                child: EmptyState(icon: Icons.link_off, message: s.hostChanged),
              )
            else ...[
              // An outcome the computer did not confirm is shown by the
              // verify card above the composer, with its own action.
              if (controller.error != null &&
                  !(controller.error is ApiException &&
                      (controller.error as ApiException).outcomeUnknown &&
                      controller.composerAvailability ==
                          ComposerAvailability.verifying))
                ErrorNotice(
                  controller.error!,
                  retry: controller.acting
                      ? null
                      : () => perform(context, _resume),
                ),
              // The request card shares the space between the strip and the
              // composer with the conversation. A decision comes first: the
              // conversation keeps about 160 points, or more than half of a
              // small space, and a taller card scrolls.
              Expanded(
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final height = constraints.maxHeight;
                    final requests = _requests(
                      context,
                      live,
                      maxHeight: math.max(height * .45, height - 160),
                    );
                    return Column(
                      children: [
                        Expanded(child: _messages(context)),
                        ?requests,
                      ],
                    );
                  },
                ),
              ),
              if (controller.uploadProgress != null)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Row(
                    children: [
                      Expanded(
                        child: LinearProgressIndicator(
                          value: controller.uploadProgress,
                        ),
                      ),
                      IconButton(
                        tooltip: s.cancel,
                        onPressed: controller.uploadCancellation?.cancel,
                        icon: const Icon(Icons.close),
                      ),
                    ],
                  ),
                ),
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
                child: _composer(context),
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// The conversation, with each run of consecutive tool calls folded into
  /// one row.
  Widget _messages(BuildContext context) {
    final s = context.strings;
    final rows = <List<ConversationItem>>[];
    for (final item in controller.items) {
      final tool = isToolItem(item);
      if (tool && rows.isNotEmpty && isToolItem(rows.last.first)) {
        rows.last.add(item);
      } else {
        rows.add([item]);
      }
    }
    return Stack(
      children: [
        NotificationListener<ScrollMetricsNotification>(
          onNotification: (_) {
            // A lazy list refines its extent as rows are laid out; keyboard
            // and status changes also resize its viewport.
            if (_nearBottom && !_restoring) _bottom(animated: false);
            return false;
          },
          child: ListView.builder(
            key: _viewport,
            controller: scroll,
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
            itemCount: rows.length + 2,
            itemBuilder: (context, index) {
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
              if (index == rows.length + 1) {
                return controller.visibleStreamText.isEmpty
                    ? const SizedBox.shrink()
                    : Padding(
                        padding: const EdgeInsets.symmetric(vertical: 16),
                        child: SafeMarkdown(controller.visibleStreamText),
                      );
              }
              final row = rows[index - 1], first = row.first;
              final key = _messageKeys.putIfAbsent(first.id, GlobalKey.new);
              if (row.length == 1) {
                return MessageCard(
                  key: key,
                  item: first,
                  controller: controller,
                );
              }
              return ToolActivityGroup(
                key: key,
                items: row,
                expanded: _expandedTools.contains(first.id),
                onExpandedChanged: (value) => setState(
                  () => value
                      ? _expandedTools.add(first.id)
                      : _expandedTools.remove(first.id),
                ),
                onOpen: (item) =>
                    showMessageDetails(context, item, controller: controller),
              );
            },
          ),
        ),
        if (_hasNewMessages)
          Positioned(
            right: 8,
            bottom: 8,
            child: Tooltip(
              message: s.jumpLatest,
              child: LiquidGlassButton.icon(
                icon: Icons.arrow_downward,
                sfSymbol: 'arrow.down',
                semanticLabel: s.jumpLatest,
                onPressed: _bottom,
              ),
            ),
          ),
      ],
    );
  }

  void _openRequests() => Navigator.push<void>(
    context,
    MaterialPageRoute(
      builder: (_) => InteractionScreen(controller: controller),
    ),
  );

  /// What needs the person before the next message, above the composer: an
  /// operation to verify, else the first approval or question. The full
  /// list stays a tap away on the status strip. Up to [maxHeight] high; a
  /// taller card scrolls.
  Widget? _requests(
    BuildContext context,
    LiveState? live, {
    required double maxHeight,
  }) {
    final s = context.strings;
    final verifying =
        controller.pending.isNotEmpty || controller.hasUncertainSend;
    final approval = live?.approvals.firstOrNull;
    final question = live?.questions.firstOrNull;
    final count = (live?.approvals.length ?? 0) + (live?.questions.length ?? 0);
    final Widget? card = verifying
        ? VerifyCard(
            key: const ValueKey('conversation-verify'),
            title: controller.hasUncertainSend ? s.uncertainSendTitle : null,
            message: controller.hasUncertainSend ? s.uncertainSendHint : null,
            onVerify: controller.acting
                ? null
                : () => perform(context, controller.reconcile),
          )
        : approval != null
        ? ApprovalPrompt(
            key: ValueKey(('approval', approval.requestId)),
            controller: controller,
            approval: approval,
            title: approvalRequestTitle(s, approval),
            subtitle: approval.toolName ?? approval.method,
            onDecide: (choice) => perform(
              context,
              () => controller.approve(
                approval,
                decision: choice.decision,
                nativeDecision: choice.nativeDecision,
                confirmExtendedScope: choice.broad,
              ),
            ),
          )
        : question != null
        ? QuestionPrompt(
            key: ValueKey(('question', question.requestId)),
            controller: controller,
            question: question,
            title: s.questionKind,
            subtitle: agentName(widget.session.agent),
            onAnswer: (answers) =>
                perform(context, () => controller.answer(question, answers)),
          )
        : null;
    if (card == null) return null;
    final theme = Theme.of(context);
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: maxHeight),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            card,
            if (verifying)
              Padding(
                padding: const EdgeInsets.fromLTRB(4, 8, 4, 0),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(
                      Icons.lock_outline,
                      size: AppIconSize.tiny,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                    const SizedBox(width: 6),
                    Flexible(
                      child: Text(
                        s.verifying,
                        textAlign: TextAlign.center,
                        style: theme.textTheme.labelSmall,
                      ),
                    ),
                  ],
                ),
              )
            else if (count > 1)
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

  Widget _composer(BuildContext context) {
    final s = context.strings;
    final alternatives = [
      for (final op in ['steer', 'queue-add'])
        if (controller.capabilities?.features.containsKey(op) == true) op,
    ];
    final sendable =
        controller.uploadCancellation == null &&
        controller.validDraft(composer.text) &&
        _hasDraftContent &&
        (controller.canSend || alternatives.any(controller.canSubmitDraft));
    return ChatComposer(
      text: composer,
      hint: s.composerHint,
      enabled: controller.valid && !controller.acting,
      attachments: [
        for (final item in controller.attachments)
          uploadedAttachment(
            s,
            item,
            onRemove: controller.acting
                ? null
                : () =>
                      perform(context, () => controller.removeAttachment(item)),
          ),
        for (final item in controller.references)
          ComposerAttachment(
            label: s.reference,
            detail: item.recordId,
            icon: Icons.format_quote_outlined,
            onRemove: controller.acting
                ? null
                : () => controller.removeReference(item),
          ),
        for (final id in controller.resourceIds)
          ComposerAttachment(
            label: s.resources,
            icon: Icons.account_tree_outlined,
            onRemove: controller.acting
                ? null
                : () => controller.toggleResource(id),
          ),
      ],
      onChanged: (_) => setState(() {}),
      onAdd: controller.client.supportsControl ? _add : null,
      model: controller.capabilities?.features.containsKey('settings') == true
          ? _modelLabel(context)
          : null,
      onModel: controller.valid && !controller.loading
          ? () => controls.openSettings(context)
          : null,
      showStop: controller.client.supportsControl,
      onStop: controller.canStop
          ? () => perform(context, () => controller.run(controller.client.stop))
          : null,
      onSend: sendable ? _sendPressed : null,
    );
  }

  /// Sends now, or, while the agent is running, offers to insert the
  /// message into the current turn or to queue it for after the turn.
  Future<void> _sendPressed(BuildContext anchor) async {
    if (controller.canSend) return _send();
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
    final op = await showPopoverMenu<String>(
      context,
      anchorContext: anchor,
      semanticLabel: s.draftActions,
      sections: [
        [
          if (features.containsKey('steer'))
            PopoverMenuItem(
              id: 'composer-steer',
              value: 'steer',
              label: s.steer,
              icon: Icons.subdirectory_arrow_right,
              subtitle: s.steerHint,
              enabled: ready('steer'),
            ),
          if (features.containsKey('queue-add'))
            PopoverMenuItem(
              id: 'composer-queue-add',
              value: 'queue-add',
              label: s.queueAdd,
              icon: Icons.playlist_add,
              subtitle: queued == null || queued == 0
                  ? s.queueHint
                  : s.queueHintCount(queued),
              enabled: ready('queue-add'),
            ),
        ],
      ],
    );
    if (op == null) {
      _draftMenuSnapshot = null;
      return;
    }
    await _submitAlternative(op);
  }

  bool get _hasDraftContent =>
      composer.text.trim().isNotEmpty ||
      controller.attachments.isNotEmpty ||
      controller.references.isNotEmpty ||
      controller.resourceIds.isNotEmpty;

  String _modelLabel(BuildContext context) {
    final s = context.strings;
    final settings = controller.effectiveSettings;
    final current = settings?.current;
    final effort = current?.effort;
    return [
      current?.modelId ?? s.unknownModel,
      if (effort != null && effort.isNotEmpty) s.effortLabel(effort),
      if (settings?.applicationStatus == 'pending') s.pendingModel,
    ].join(' · ');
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
      'mp4' => 'video/mp4',
      'mp3' => 'audio/mpeg',
      _ => 'application/octet-stream',
    };

/// The conversation's own header: a glass back button, the title (up to
/// two lines) over "Agent · computer", and the glass capsule with files and
/// "More". It is part of the body rather than a fixed-height app bar, so it
/// grows with the text instead of cutting it. [actions] receives the
/// capsule's context so menus can anchor to it.
class _ConversationHeader extends StatelessWidget {
  const _ConversationHeader({
    required this.title,
    required this.detail,
    required this.actions,
  });
  final String title, detail;
  final List<LiquidGlassAction> Function(BuildContext anchor) actions;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
      child: Row(
        children: [
          LiquidGlassButton(
            semanticLabel: MaterialLocalizations.of(context).backButtonTooltip,
            sfSymbol: 'chevron.left',
            icon: Icons.arrow_back_ios_new,
            onPressed: () => Navigator.maybePop(context),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Semantics(
                  header: true,
                  child: Text(
                    title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  detail,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Builder(
            builder: (anchor) => LiquidGlassButtonGroup(
              key: const ValueKey('conversation-actions'),
              actions: actions(anchor),
            ),
          ),
        ],
      ),
    );
  }
}

class SafeMarkdown extends StatelessWidget {
  const SafeMarkdown(this.text, {super.key});
  final String text;
  @override
  Widget build(BuildContext context) => MarkdownBody(
    data: text,
    selectable: true,
    onTapLink: (_, href, _) async {
      final uri = Uri.tryParse(href ?? '');
      if (uri != null &&
          ['https', 'http'].contains(uri.scheme) &&
          uri.host.isNotEmpty &&
          uri.userInfo.isEmpty) {
        await perform(
          context,
          () => launchUrl(uri, mode: LaunchMode.externalApplication),
        );
      }
    },
    imageBuilder: (uri, title, alt) =>
        uri.scheme == 'https' && uri.userInfo.isEmpty
        ? ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 280),
            child: Image.network(
              uri.toString(),
              semanticLabel: alt,
              errorBuilder: (_, _, _) => Text(alt ?? context.strings.photo),
            ),
          )
        : Text(alt ?? context.strings.photo),
    styleSheet: appMarkdownStyle(context),
  );
}

class MessageCard extends StatelessWidget {
  const MessageCard({super.key, required this.item, this.controller});
  final ConversationItem item;
  final ConversationController? controller;
  void _details(BuildContext context) =>
      showMessageDetails(context, item, controller: controller);
  @override
  Widget build(BuildContext context) {
    final user = item.kind == 'user-message';
    final colors = Theme.of(context).colorScheme;
    if (item.toolName != null || item.kind.contains('tool')) {
      final summary = String.fromCharCodes(
        item.content.runes.take(240),
      ).split('\n').first;
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: InkWell(
          borderRadius: BorderRadius.circular(AppRadius.sm),
          onTap: () => _details(context),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 44),
            child: Row(
              children: [
                Icon(
                  Icons.terminal,
                  size: AppIconSize.small,
                  color: colors.onSurfaceVariant,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    '${item.toolName ?? item.kind}${summary.isEmpty ? '' : ' · $summary'}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                ),
                if (item.toolStatus != null)
                  Padding(
                    padding: const EdgeInsets.only(left: 6),
                    child: Text(
                      context.strings.toolStatusLabel(item.toolStatus!),
                      style: Theme.of(context).textTheme.labelSmall?.copyWith(
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  ),
                Icon(
                  Icons.chevron_right,
                  size: 18,
                  color: colors.onSurfaceVariant,
                ),
              ],
            ),
          ),
        ),
      );
    }
    return Padding(
      padding: EdgeInsets.fromLTRB(0, user ? 14 : 12, 0, user ? 14 : 16),
      child: Align(
        alignment: user ? Alignment.centerRight : Alignment.centerLeft,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: MediaQuery.sizeOf(context).width * (user ? .83 : 1),
          ),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: user ? colors.surfaceContainerHigh : Colors.transparent,
              borderRadius: BorderRadius.circular(AppRadius.lg),
            ),
            child: Padding(
              padding: EdgeInsets.all(user ? 16 : 4),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SafeMarkdown(
                    item.content.length > 40000
                        ? String.fromCharCodes(item.content.runes.take(40000))
                        : item.content,
                  ),
                  if (item.content.length > 40000)
                    TextButton(
                      onPressed: () => _details(context),
                      child: Text(context.strings.details),
                    ),
                  if (item.attachmentCount > 0)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text(
                        '📎 ${item.attachmentCount}',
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
        ),
      ),
    );
  }
}

/// The full content of a message or tool call on its own page.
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
    Widget page() => Scaffold(
      appBar: appNavigationBar(
        context,
        title: controller?.valid == false
            ? context.strings.details
            : item.toolName ?? context.strings.details,
      ),
      body: controller?.valid == false
          ? EmptyState(
              icon: Icons.lock_outline,
              message: context.strings.hostChanged,
            )
          : ListView(
              padding: const EdgeInsets.all(AppSpace.gutter),
              children: [
                if (item.truncated)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: Text(context.strings.truncated),
                  ),
                SelectableText(item.content, style: appMono),
              ],
            ),
    );
    return controller == null
        ? page()
        : ListenableBuilder(listenable: controller!, builder: (_, _) => page());
  }
}

class ResourcePicker extends StatefulWidget {
  const ResourcePicker({super.key, required this.controller});
  final ConversationController controller;
  @override
  State<ResourcePicker> createState() => _ResourcePickerState();
}

class _ResourcePickerState extends State<ResourcePicker> {
  String? directory;
  late Future<SessionResources> data = _load();
  Future<SessionResources> _load() => widget.controller.client.sessionResources(
    widget.controller.session.id,
    agent: widget.controller.session.agent,
    directoryId: directory,
  );
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: appNavigationBar(context, title: context.strings.resources),
    body: ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) => !widget.controller.valid
          ? EmptyState(
              icon: Icons.link_off,
              message: context.strings.hostChanged,
            )
          : FutureBuilder<SessionResources>(
              future: data,
              builder: (context, snapshot) {
                if (snapshot.hasError) {
                  return ErrorNotice(
                    snapshot.error!,
                    retry: () => setState(() => data = _load()),
                  );
                }
                final value = snapshot.data;
                if (value == null) {
                  return const Center(child: CircularProgressIndicator());
                }
                return ListView(
                  children: [
                    if (value.parentId != null)
                      ListTile(
                        leading: const Icon(Icons.arrow_upward),
                        title: const Text('..'),
                        onTap: () => setState(() {
                          directory = value.parentId;
                          data = _load();
                        }),
                      ),
                    for (final item in value.resources)
                      ListTile(
                        leading: Icon(
                          item.navigationId == null
                              ? Icons.insert_drive_file_outlined
                              : Icons.folder_outlined,
                        ),
                        title: Text(item.name),
                        subtitle: !item.available
                            ? Text(context.strings.unsupported)
                            : null,
                        trailing: item.navigationId != null
                            ? const Icon(
                                Icons.chevron_right,
                                size: AppIconSize.small,
                              )
                            : Checkbox(
                                value: widget.controller.resourceIds.contains(
                                  item.id,
                                ),
                                onChanged: item.available
                                    ? (_) => widget.controller.toggleResource(
                                        item.id,
                                      )
                                    : null,
                              ),
                        onTap: item.navigationId == null
                            ? null
                            : () => setState(() {
                                directory = item.navigationId;
                                data = _load();
                              }),
                      ),
                  ],
                );
              },
            ),
    ),
  );
}
