import 'dart:async';
import 'dart:convert';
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
import '../ui/common.dart';
import '../ui/agent_identity.dart';
import 'conversation_controller.dart';
import 'advanced_screen.dart';
import 'composer_strings.dart';
import 'conversation_state_store.dart';

class ConversationScreen extends ConsumerStatefulWidget {
  const ConversationScreen({super.key, required this.session});
  final SessionSummary session;
  @override
  ConsumerState<ConversationScreen> createState() => _ConversationScreenState();
}

class _ConversationScreenState extends ConsumerState<ConversationScreen>
    with WidgetsBindingObserver {
  late final ConversationController controller;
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
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    stateStore = ref.read(conversationStateProvider);
    controller = stateStore.acquire(widget.session);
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
      unawaited(resuming ? _resume() : controller.initialize());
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
        state == AppLifecycleState.detached) {
      controller.suspend();
    }
    if (state == AppLifecycleState.resumed) unawaited(_resume());
  }

  Future<void> _resume() async {
    try {
      await controller.host.refresh();
      if (mounted && controller.valid) await controller.initialize();
    } catch (e) {
      if (mounted && controller.valid) controller.reportResumeFailure(e);
    }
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
            context.strings(result.accepted ? 'accepted' : 'uncertain'),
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
          context.strings(result.accepted ? 'accepted' : 'uncertain'),
        ),
      ),
    );
  }

  Future<void> _attach() async {
    if (!controller.valid || !controller.canUpload) return;
    final action = await showLiquidGlassAlert<String>(
      context: context,
      useRootNavigator: true,
      style: LiquidGlassAlertStyle.actionSheet,
      title: Text(context.strings('attach')),
      actions: [
        LiquidGlassAlertAction(
          icon: Icons.insert_drive_file_outlined,
          label: context.strings('attach'),
          value: 'files',
        ),
        LiquidGlassAlertAction(
          icon: Icons.photo_outlined,
          label: context.strings('photo'),
          value: 'photo',
        ),
        LiquidGlassAlertAction(
          label: context.strings('cancel'),
          value: 'cancel',
          cancel: true,
        ),
      ],
    );
    if (!mounted || !controller.valid || !controller.canUpload) return;
    if (action == 'files') {
      final result = await perform(
        context,
        () => FilePicker.pickFiles(withReadStream: true, allowMultiple: false),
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
    } else if (action == 'photo') {
      final file = await perform(
        context,
        () => ImagePicker().pickImage(source: ImageSource.gallery),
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
    final canAttach = controller.canUpload;
    return Scaffold(
      appBar: PreferredSize(
        preferredSize: const Size.fromHeight(72),
        child: SafeArea(
          bottom: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
            child: Row(
              children: [
                LiquidGlassButton(
                  semanticLabel: MaterialLocalizations.of(
                    context,
                  ).backButtonTooltip,
                  sfSymbol: 'chevron.left',
                  icon: Icons.arrow_back_ios_new,
                  onPressed: () => Navigator.maybePop(context),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        widget.session.title.isEmpty
                            ? s('sessions')
                            : widget.session.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.titleMedium
                            ?.copyWith(fontWeight: FontWeight.w600),
                      ),
                      const SizedBox(height: 3),
                      Row(
                        children: [
                          AgentMark(agent: widget.session.agent, size: 16),
                          const SizedBox(width: 5),
                          Expanded(
                            child: Text(
                              '${agentName(widget.session.agent)} · ${controller.host.current?.name ?? ''}${live?.model == null ? '' : ' · ${live!.model}'}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(context).textTheme.labelSmall
                                  ?.copyWith(
                                    color: Theme.of(
                                      context,
                                    ).colorScheme.onSurfaceVariant,
                                  ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                LiquidGlassButtonGroup(
                  key: const ValueKey('conversation-actions'),
                  actions: [
                    if (controller.host.access?.historySearch == true)
                      LiquidGlassAction(
                        id: 'conversation-history',
                        label: s('historySearch'),
                        sfSymbol: 'magnifyingglass',
                        icon: Icons.manage_search,
                        onPressed: controller.valid ? _history : null,
                      ),
                    if (access?.files == true)
                      LiquidGlassAction(
                        id: 'conversation-files',
                        label: s('files'),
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
                      label: s('controls'),
                      sfSymbol: 'ellipsis',
                      icon: Icons.more_horiz,
                      onPressed: !controller.valid
                          ? null
                          : () => Navigator.push<void>(
                              context,
                              MaterialPageRoute(
                                builder: (_) =>
                                    AdvancedScreen(controller: controller),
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
      body: SafeArea(
        top: false,
        child: Column(
          children: [
            if (controller.valid)
              Align(
                alignment: Alignment.centerRight,
                child: ContextUsageIndicator(controller: controller),
              ),
            if (controller.loading ||
                controller.acting ||
                controller.resolvingReferences)
              const LinearProgressIndicator(minHeight: 2),
            if (!controller.valid)
              Expanded(
                child: EmptyState(
                  icon: Icons.link_off,
                  message: s('hostChanged'),
                ),
              )
            else ...[
              if (controller.error != null)
                ErrorNotice(
                  controller.error!,
                  retry: controller.acting
                      ? null
                      : () => perform(context, _resume),
                ),
              if (controller.pending.isNotEmpty || controller.hasUncertainSend)
                Card(
                  child: ListTile(
                    leading: const Icon(Icons.pending_actions),
                    title: Text(s('pendingRequests')),
                    subtitle: Text(s('pendingHint')),
                    trailing: IconButton(
                      tooltip: s('reconcile'),
                      onPressed: controller.acting
                          ? null
                          : () => perform(context, controller.reconcile),
                      icon: const Icon(Icons.sync),
                    ),
                  ),
                ),
              if ((live?.approvals.length ?? 0) +
                      (live?.questions.length ?? 0) >
                  0)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: FilledButton.tonalIcon(
                    icon: const Icon(Icons.pending_actions),
                    label: Text(
                      '${s('approvals')} (${live!.approvals.length + live.questions.length})',
                    ),
                    onPressed: () => Navigator.push<void>(
                      context,
                      MaterialPageRoute(
                        builder: (_) =>
                            InteractionScreen(controller: controller),
                      ),
                    ),
                  ),
                ),
              Expanded(
                child: Stack(
                  children: [
                    NotificationListener<ScrollMetricsNotification>(
                      onNotification: (_) {
                        // A lazy list refines its extent as rows are laid out;
                        // keyboard and status changes also resize its viewport.
                        if (_nearBottom && !_restoring) {
                          _bottom(animated: false);
                        }
                        return false;
                      },
                      child: ListView.builder(
                        key: _viewport,
                        controller: scroll,
                        padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                        itemCount: controller.items.length + 2,
                        itemBuilder: (context, index) {
                          if (index == 0) {
                            return controller.nextCursor == null
                                ? const SizedBox(height: 8)
                                : Center(
                                    child: TextButton(
                                      onPressed: controller.loadingMore
                                          ? null
                                          : _more,
                                      child: Text(s('loadMore')),
                                    ),
                                  );
                          }
                          if (index == controller.items.length + 1) {
                            return controller.visibleStreamText.isEmpty
                                ? const SizedBox.shrink()
                                : Padding(
                                    padding: const EdgeInsets.symmetric(
                                      vertical: 16,
                                    ),
                                    child: SafeMarkdown(
                                      controller.visibleStreamText,
                                    ),
                                  );
                          }
                          return MessageCard(
                            key: _messageKeys.putIfAbsent(
                              controller.items[index - 1].id,
                              GlobalKey.new,
                            ),
                            item: controller.items[index - 1],
                            controller: controller,
                          );
                        },
                      ),
                    ),
                    if (_hasNewMessages)
                      Positioned(
                        right: 8,
                        bottom: 8,
                        child: FloatingActionButton.small(
                          heroTag: 'latest',
                          tooltip: s('jumpLatest'),
                          onPressed: _bottom,
                          child: const Icon(Icons.arrow_downward),
                        ),
                      ),
                  ],
                ),
              ),
              if (controller.composerAvailability !=
                      ComposerAvailability.ready &&
                  controller.composerAvailability !=
                      ComposerAvailability.verifying)
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 4, 12, 6),
                  child: Semantics(
                    liveRegion: true,
                    child: Text(
                      ComposerStrings.of(
                        context,
                      ).status(controller.composerAvailability),
                      key: const ValueKey('composer-status'),
                      style: Theme.of(context).textTheme.labelSmall,
                    ),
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
                        tooltip: s('cancel'),
                        onPressed: controller.uploadCancellation?.cancel,
                        icon: const Icon(Icons.close),
                      ),
                    ],
                  ),
                ),
              if (controller.attachments.isNotEmpty ||
                  controller.references.isNotEmpty ||
                  controller.resourceIds.isNotEmpty)
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 100),
                  child: SingleChildScrollView(
                    child: Wrap(
                      spacing: 6,
                      children: [
                        for (final item in controller.attachments)
                          InputChip(
                            label: Text(item.name),
                            onDeleted: controller.acting
                                ? null
                                : () => perform(
                                    context,
                                    () => controller.removeAttachment(item),
                                  ),
                          ),
                        for (final item in controller.references)
                          InputChip(
                            label: Text(
                              '${s('reference')} · ${item.recordId}',
                              maxLines: 1,
                            ),
                            onDeleted: controller.acting
                                ? null
                                : () => controller.removeReference(item),
                          ),
                        for (final id in controller.resourceIds)
                          InputChip(
                            label: Text(s('resources')),
                            onDeleted: controller.acting
                                ? null
                                : () => controller.toggleResource(id),
                          ),
                      ],
                    ),
                  ),
                ),
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
                child: LiquidGlassSurface(
                  radius: 28,
                  padding: const EdgeInsets.all(8),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        child: TextField(
                          controller: composer,
                          style: Theme.of(context).textTheme.bodyLarge
                              ?.copyWith(fontSize: 17, height: 1.4),
                          minLines: 1,
                          maxLines: 6,
                          maxLength: 16000,
                          enabled: !controller.acting,
                          textInputAction: TextInputAction.newline,
                          decoration: InputDecoration(
                            hintText: s('message'),
                            counterText: '',
                            filled: false,
                            border: InputBorder.none,
                            enabledBorder: InputBorder.none,
                            focusedBorder: InputBorder.none,
                          ),
                          onChanged: (_) => setState(() {}),
                        ),
                      ),
                      if (controller.capabilities?.features.containsKey(
                            'settings',
                          ) ==
                          true)
                        Align(
                          alignment: Alignment.centerRight,
                          child: TextButton.icon(
                            key: const ValueKey('composer-model'),
                            onPressed: controller.valid && !controller.loading
                                ? () => showSessionSettings(context, controller)
                                : null,
                            icon: const Icon(Icons.expand_more, size: 16),
                            label: Text(
                              _modelLabel(context),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ),
                      Row(
                        children: [
                          if (access?.attachments == true ||
                              controller.capabilities?.allows('resources') ==
                                  true)
                            LiquidGlassButtonGroup(
                              key: const ValueKey('composer-actions'),
                              actions: [
                                if (access?.attachments == true)
                                  LiquidGlassAction(
                                    id: 'composer-attach',
                                    label: s('attach'),
                                    sfSymbol: 'plus',
                                    icon: Icons.add,
                                    onPressed: canAttach ? _attach : null,
                                  ),
                                if (controller.capabilities?.allows(
                                      'resources',
                                    ) ==
                                    true)
                                  LiquidGlassAction(
                                    id: 'composer-resources',
                                    label: s('resources'),
                                    sfSymbol: 'folder',
                                    icon: Icons.folder_open_outlined,
                                    onPressed: controller.canControl
                                        ? _resources
                                        : null,
                                  ),
                              ],
                            ),
                          const Spacer(),
                          if (['steer', 'queue-add'].any(
                            (action) =>
                                controller.capabilities?.features.containsKey(
                                  action,
                                ) ==
                                true,
                          ))
                            _draftActions()
                          else if (controller.canStop)
                            Tooltip(
                              message: s('stop'),
                              child: LiquidGlassButton(
                                key: const ValueKey('composer-stop'),
                                semanticLabel: s('stop'),
                                sfSymbol: 'stop.fill',
                                prominent: true,
                                onPressed: () => perform(
                                  context,
                                  () => controller.run(controller.client.stop),
                                ),
                                icon: Icons.stop,
                              ),
                            )
                          else
                            Tooltip(
                              message: s('send'),
                              child: LiquidGlassButton(
                                key: const ValueKey('composer-send'),
                                semanticLabel: s('send'),
                                sfSymbol: 'arrow.up',
                                prominent: true,
                                onPressed:
                                    controller.canSend &&
                                        controller.uploadCancellation == null &&
                                        controller.validDraft(composer.text) &&
                                        (composer.text.trim().isNotEmpty ||
                                            controller.attachments.isNotEmpty ||
                                            controller.references.isNotEmpty ||
                                            controller.resourceIds.isNotEmpty)
                                    ? _send
                                    : null,
                                icon: Icons.arrow_upward,
                              ),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  bool get _hasDraftContent =>
      composer.text.trim().isNotEmpty ||
      controller.attachments.isNotEmpty ||
      controller.references.isNotEmpty ||
      controller.resourceIds.isNotEmpty;

  Widget _draftActions() {
    final s = context.strings;
    final label = ComposerStrings.of(context)['draftActions'];
    return LiquidGlassMenuButton<String>(
      key: const ValueKey('composer-submit-menu'),
      semanticLabel: label,
      useRootNavigator: true,
      enabled: controller.valid,
      onSelected: _submitAlternative,
      onCanceled: () => _draftMenuSnapshot = null,
      items: [
        for (final action in ['steer', 'queue-add'])
          if (controller.capabilities?.features.containsKey(action) == true)
            LiquidGlassMenuItem(
              value: action,
              label: ComposerStrings.of(context)[action],
              enabled:
                  controller.canSubmitDraft(action) &&
                  controller.validDraft(composer.text) &&
                  _hasDraftContent,
            ),
      ],
      builder: (_, open) {
        void openMenu() {
          if (open == null || !controller.valid) return;
          _draftMenuSnapshot = (
            controller.host.generation,
            controller.live?.revision,
            controller.live?.turnId,
          );
          open();
        }

        return LiquidGlassButtonGroup(
          key: const ValueKey('composer-submit-actions'),
          actions: [
            LiquidGlassAction(
              id: 'composer-draft-actions',
              label: label,
              icon: Icons.expand_more,
              sfSymbol: 'chevron.down',
              onPressed: open == null ? null : openMenu,
              onLongPress: open == null ? null : openMenu,
              longPressSemanticLabel: label,
            ),
            if (controller.canStop)
              LiquidGlassAction(
                id: 'composer-stop',
                label: s('stop'),
                icon: Icons.stop,
                sfSymbol: 'stop.fill',
                onPressed: () => perform(
                  context,
                  () => controller.run(controller.client.stop),
                ),
              )
            else
              LiquidGlassAction(
                id: 'composer-send',
                label: s('send'),
                icon: Icons.arrow_upward,
                sfSymbol: 'arrow.up',
                onPressed:
                    controller.canSend &&
                        controller.uploadCancellation == null &&
                        controller.validDraft(composer.text) &&
                        _hasDraftContent
                    ? _send
                    : null,
              ),
          ],
        );
      },
    );
  }

  String _modelLabel(BuildContext context) {
    final s = ComposerStrings.of(context);
    final settings = controller.effectiveSettings;
    final current = settings?.current;
    return [
      current?.modelId ?? s['unknownModel'],
      if (current?.effort?.isNotEmpty == true) current!.effort!,
      if (settings?.applicationStatus == 'pending') s['pendingModel'],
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
              errorBuilder: (_, _, _) => Text(alt ?? context.strings('photo')),
            ),
          )
        : Text(alt ?? context.strings('photo')),
    styleSheet: MarkdownStyleSheet.fromTheme(Theme.of(context)).copyWith(
      p: Theme.of(
        context,
      ).textTheme.bodyLarge?.copyWith(fontSize: 17, height: 1.55),
      listBullet: Theme.of(
        context,
      ).textTheme.bodyLarge?.copyWith(fontSize: 17, height: 1.55),
      blockSpacing: 16,
      code: TextStyle(
        fontFamily: 'monospace',
        fontSize: 14,
        backgroundColor: Theme.of(context).colorScheme.surfaceContainerHighest,
      ),
    ),
  );
}

class ContextUsageIndicator extends StatefulWidget {
  const ContextUsageIndicator({super.key, required this.controller});
  final ConversationController controller;
  @override
  State<ContextUsageIndicator> createState() => _ContextUsageIndicatorState();
}

class _ContextUsageIndicatorState extends State<ContextUsageIndicator> {
  ContextUsage? usage, afterCompaction;
  LiveState? blockedLive;
  bool compacting = false;
  bool get authorized =>
      widget.controller.valid &&
      widget.controller.host.access?.device?.accessMode == 'full' &&
      widget.controller.host.access?.device?.advancedControl == true;
  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_changed);
    _observe();
  }

  @override
  void dispose() {
    widget.controller.removeListener(_changed);
    super.dispose();
  }

  bool _newer(ContextUsage next, ContextUsage old) =>
      next.reportGeneration != null &&
          (old.reportGeneration == null ||
              next.reportGeneration! > old.reportGeneration!) ||
      next.reportGeneration == old.reportGeneration &&
          next.reportId != null &&
          (old.reportId == null || next.reportId! > old.reportId!) ||
      next.reportId == null &&
          old.reportId == null &&
          next.json['updatedAt'] != null &&
          next.json['updatedAt'] != old.json['updatedAt'];
  void _observe() {
    final live = widget.controller.live;
    if (!authorized) {
      usage = afterCompaction = null;
      compacting = false;
      blockedLive = live;
      return;
    }
    if (identical(blockedLive, live)) return;
    final next = widget.controller.effectiveUsage;
    if (next != null) {
      final previous = usage;
      final olderGeneration =
          previous?.reportGeneration != null &&
          (next.reportGeneration == null ||
              next.reportGeneration! < previous!.reportGeneration!);
      final olderReport =
          next.reportGeneration == previous?.reportGeneration &&
          next.reportId != null &&
          previous?.reportId != null &&
          next.reportId! < previous!.reportId!;
      if (olderGeneration || olderReport) return;
      usage = next;
      compacting = live?.activity == 'compacting';
      if (compacting) {
        afterCompaction ??= next;
      } else if (afterCompaction != null &&
          next.state != 'pending' &&
          next.state != 'stale' &&
          _newer(next, afterCompaction!)) {
        afterCompaction = null;
      }
    } else {
      compacting = live?.activity == 'compacting';
    }
  }

  void _changed() {
    _observe();
    if (mounted) setState(() {});
  }

  double? get percent {
    final used = usage?.usedTokens, total = usage?.contextWindow;
    if (usage == null ||
        (!usage!.available && !{'pending', 'stale'}.contains(usage!.state)) ||
        used == null ||
        used < 0 ||
        total == null ||
        total <= 0) {
      return null;
    }
    return (used / total * 100).clamp(0, 100);
  }

  String get status => !authorized
      ? 'unavailable'
      : compacting
      ? 'compacting'
      : !widget.controller.connected || afterCompaction != null
      ? 'stale'
      : {'pending', 'stale', 'unavailable'}.contains(usage?.state)
      ? usage!.state!
      : percent != null && (usage?.state == null || usage?.state == 'ready')
      ? 'ready'
      : 'unavailable';
  String copy(String key, {BuildContext? from}) {
    final locale = Localizations.localeOf(from ?? context);
    final index = locale.languageCode == 'ja'
        ? 3
        : locale.languageCode == 'zh'
        ? (locale.scriptCode == 'Hant' ||
                  ['TW', 'HK', 'MO'].contains(locale.countryCode)
              ? 2
              : 1)
        : 0;
    return {
      'ready': ['Latest report', '最新报告', '最新報告', '最新のレポート'],
      'stale': ['Previous report', '历史报告', '歷史報告', '以前のレポート'],
      'pending': ['Waiting for report', '等待报告', '等待報告', 'レポート待ち'],
      'unavailable': ['Unavailable', '不可用', '不可用', '利用不可'],
      'compacting': ['Compacting', '正在压缩上下文', '正在壓縮上下文', 'コンテキストを圧縮中'],
      'offline': [
        'Disconnected. These values are from an earlier report',
        '连接已断开，以下数值来自历史报告',
        '連線已中斷，以下數值來自歷史報告',
        '切断されています。値は以前のレポートです',
      ],
      'tokens': [
        'Tokens used / context window',
        '已用 Token / 上下文窗口',
        '已用 Token / 上下文視窗',
        '使用トークン / コンテキスト上限',
      ],
    }[key]![index];
  }

  void details() => showDialog<void>(
    context: context,
    builder: (dialogContext) => ListenableBuilder(
      listenable: widget.controller,
      builder: (_, _) => AlertDialog(
        title: Text(dialogContext.strings('contextUsage')),
        content: !widget.controller.valid
            ? Text(dialogContext.strings('hostChanged'))
            : Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(copy(status, from: dialogContext)),
                  if (!widget.controller.connected && authorized)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text(copy('offline', from: dialogContext)),
                    ),
                  if (authorized && percent != null) ...[
                    const SizedBox(height: 16),
                    Text(copy('tokens', from: dialogContext)),
                    Text(
                      '${usage!.usedTokens} / ${usage!.contextWindow} (${percent!.round()}%)',
                    ),
                    const SizedBox(height: 8),
                    LinearProgressIndicator(value: percent! / 100),
                  ],
                  if (authorized && usage?.reason != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 12),
                      child: SelectableText(usage!.reason!),
                    ),
                ],
              ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: Text(
              MaterialLocalizations.of(dialogContext).closeButtonLabel,
            ),
          ),
        ],
      ),
    ),
  );
  @override
  Widget build(BuildContext context) => Tooltip(
    message: context.strings('contextUsage'),
    child: TextButton.icon(
      onPressed: widget.controller.valid ? details : null,
      icon: const Icon(Icons.speed_outlined, size: 15),
      label: Text(status == 'ready' ? '${percent!.round()}%' : copy(status)),
      style: TextButton.styleFrom(
        foregroundColor: Theme.of(context).colorScheme.onSurfaceVariant,
        textStyle: Theme.of(context).textTheme.labelSmall,
      ),
    ),
  );
}

class MessageCard extends StatelessWidget {
  const MessageCard({super.key, required this.item, this.controller});
  final ConversationItem item;
  final ConversationController? controller;
  void _details(BuildContext context) => Navigator.push<void>(
    context,
    MaterialPageRoute(
      builder: (_) => _MessageDetails(item: item, controller: controller),
    ),
  );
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
          borderRadius: BorderRadius.circular(10),
          onTap: () => _details(context),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 44),
            child: Row(
              children: [
                Icon(Icons.terminal, size: 19, color: colors.onSurfaceVariant),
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
                      context.strings(item.toolStatus!),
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
              color: user
                  ? (Theme.of(context).brightness == Brightness.dark
                        ? const Color(0xff242424)
                        : const Color(0xffeeeeee))
                  : Colors.transparent,
              borderRadius: BorderRadius.circular(26),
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
                      child: Text(context.strings('details')),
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
                      context.strings('truncated'),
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

class _MessageDetails extends StatelessWidget {
  const _MessageDetails({required this.item, this.controller});
  final ConversationItem item;
  final ConversationController? controller;
  @override
  Widget build(BuildContext context) {
    Widget page() => Scaffold(
      appBar: AppBar(
        title: Text(
          controller?.valid == false
              ? context.strings('details')
              : item.toolName ?? context.strings('details'),
        ),
      ),
      body: controller?.valid == false
          ? EmptyState(
              icon: Icons.lock_outline,
              message: context.strings('hostChanged'),
            )
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                if (item.truncated)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: Text(context.strings('truncated')),
                  ),
                SelectableText(
                  item.content,
                  style: const TextStyle(fontFamily: 'monospace'),
                ),
              ],
            ),
    );
    return controller == null
        ? page()
        : ListenableBuilder(listenable: controller!, builder: (_, _) => page());
  }
}

class InteractionScreen extends StatelessWidget {
  const InteractionScreen({super.key, required this.controller});
  final ConversationController controller;
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) {
      final s = context.strings, live = controller.live;
      return Scaffold(
        appBar: AppBar(title: Text(s('approvals'))),
        body: !controller.valid
            ? EmptyState(icon: Icons.link_off, message: s('hostChanged'))
            : ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  if (live?.approvals.isEmpty == true &&
                      live?.questions.isEmpty == true)
                    EmptyState(icon: Icons.done_all, message: s('empty')),
                  for (final approval in live?.approvals ?? <Approval>[])
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              approval.toolName ?? approval.method,
                              style: Theme.of(context).textTheme.titleMedium,
                            ),
                            if (approval.cwd != null)
                              SelectableText(approval.cwd!),
                            Padding(
                              padding: const EdgeInsets.symmetric(vertical: 12),
                              child: ConstrainedBox(
                                constraints: const BoxConstraints(
                                  maxHeight: 360,
                                ),
                                child: SingleChildScrollView(
                                  child: SelectableText(
                                    const JsonEncoder.withIndent(
                                      '  ',
                                    ).convert(approval.json),
                                    style: const TextStyle(
                                      fontFamily: 'monospace',
                                      fontSize: 13,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            if (!approvalRenderable(approval))
                              Text(s('unsupported'))
                            else
                              Wrap(
                                spacing: 8,
                                runSpacing: 8,
                                children: [
                                  if (approval.decisionOptions.isNotEmpty)
                                    for (final option
                                        in approval.decisionOptions)
                                      OutlinedButton(
                                        onPressed:
                                            !controller.approvalCurrent(
                                                  approval,
                                                ) ||
                                                controller
                                                        .host
                                                        .access
                                                        ?.device
                                                        ?.extendedApproval !=
                                                    true
                                            ? null
                                            : () async {
                                                final extended =
                                                    option.scope != 'once';
                                                if (extended &&
                                                    !await confirmAction(
                                                      context,
                                                      option.label,
                                                      '${option.label}\n${s('scope_${option.scope}')}',
                                                    )) {
                                                  return;
                                                }
                                                if (!context.mounted) return;
                                                await perform(
                                                  context,
                                                  () => controller.approve(
                                                    approval,
                                                    nativeDecision:
                                                        option.decision,
                                                    confirmExtendedScope:
                                                        extended,
                                                  ),
                                                );
                                              },
                                        child: Text(option.label),
                                      )
                                  else
                                    for (final decision
                                        in approval.availableDecisions)
                                      OutlinedButton(
                                        onPressed:
                                            !controller.approvalCurrent(
                                              approval,
                                            )
                                            ? null
                                            : () => perform(
                                                context,
                                                () => controller.approve(
                                                  approval,
                                                  decision: decision,
                                                ),
                                              ),
                                        child: Text(
                                          approval.options
                                                  .where(
                                                    (v) =>
                                                        v.optionId == decision,
                                                  )
                                                  .firstOrNull
                                                  ?.name ??
                                              s(decision),
                                        ),
                                      ),
                                ],
                              ),
                          ],
                        ),
                      ),
                    ),
                  for (final question
                      in live?.questions ?? <UserQuestionRequest>[])
                    Card(
                      child: ListTile(
                        title: Text(
                          question.questions.map((q) => q.question).join('\n'),
                        ),
                        subtitle: !questionRenderable(question)
                            ? Text(s('unsupported'))
                            : null,
                        trailing: const Icon(Icons.chevron_right),
                        onTap: controller.questionCurrent(question)
                            ? () async {
                                final answers =
                                    await showDialog<Map<String, List<String>>>(
                                      context: context,
                                      builder: (_) => _QuestionDialog(
                                        request: question,
                                        controller: controller,
                                      ),
                                    );
                                if (answers != null && context.mounted) {
                                  await perform(
                                    context,
                                    () => controller.answer(question, answers),
                                  );
                                }
                              }
                            : null,
                      ),
                    ),
                ],
              ),
      );
    },
  );
}

class _QuestionDialog extends StatefulWidget {
  const _QuestionDialog({required this.request, required this.controller});
  final UserQuestionRequest request;
  final ConversationController controller;
  @override
  State<_QuestionDialog> createState() => _QuestionDialogState();
}

class _QuestionDialogState extends State<_QuestionDialog> {
  final selected = <String, Set<String>>{};
  bool ended = false;
  late final custom = {
    for (final q in widget.request.questions) q.id: TextEditingController(),
  };
  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_changed);
  }

  void _changed() {
    if (!mounted) return;
    if (!widget.controller.valid ||
        widget.controller.live?.questions.any(
              (value) => sameJson(value.json, widget.request.json),
            ) !=
            true) {
      ended = true;
      selected.clear();
      for (final value in custom.values) {
        value.clear();
      }
    }
    setState(() {});
  }

  @override
  void dispose() {
    widget.controller.removeListener(_changed);
    for (final c in custom.values) {
      c.clear();
      c.dispose();
    }
    super.dispose();
  }

  List<String> values(UserQuestion q) {
    final text = custom[q.id]!.text.trim();
    return [
      if (q.multiSelect || text.isEmpty) ...?selected[q.id],
      if (q.allowCustom && text.isNotEmpty) text,
    ];
  }

  @override
  Widget build(BuildContext context) => ended
      ? AlertDialog(
          content: Text(context.strings('stale_revision')),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(context.strings('close')),
            ),
          ],
        )
      : AlertDialog(
          title: Text(context.strings('answer')),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final q in widget.request.questions) ...[
                  Text(
                    q.question,
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                  for (final option in q.options)
                    CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(option.label),
                      subtitle: option.description == null
                          ? null
                          : Text(option.description!),
                      value: selected[q.id]?.contains(option.label) ?? false,
                      onChanged: (value) => setState(() {
                        final previous = selected[q.id] ?? <String>{};
                        selected[q.id] = value == true
                            ? (q.multiSelect
                                  ? {...previous, option.label}
                                  : {option.label})
                            : (previous..remove(option.label));
                        if (!q.multiSelect) custom[q.id]!.clear();
                      }),
                    ),
                  if (q.allowCustom)
                    TextField(
                      controller: custom[q.id],
                      obscureText: q.isSecret,
                      autocorrect: !q.isSecret,
                      enableSuggestions: !q.isSecret,
                      maxLength: 4096,
                      decoration: InputDecoration(
                        labelText: context.strings('customAnswer'),
                      ),
                      onChanged: (_) => setState(() {
                        if (!q.multiSelect) selected[q.id] = {};
                      }),
                    ),
                  const SizedBox(height: 16),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(context.strings('cancel')),
            ),
            FilledButton(
              onPressed:
                  !widget.controller.questionCurrent(widget.request) ||
                      widget.request.questions.any(
                        (q) =>
                            values(q).isEmpty ||
                            values(q).any(
                              (value) =>
                                  value.length > 4096 ||
                                  utf8.encode(value).length > 8192,
                            ),
                      )
                  ? null
                  : () => Navigator.pop(context, {
                      for (final q in widget.request.questions) q.id: values(q),
                    }),
              child: Text(context.strings('answer')),
            ),
          ],
        );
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
    appBar: AppBar(title: Text(context.strings('resources'))),
    body: ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) => !widget.controller.valid
          ? EmptyState(
              icon: Icons.link_off,
              message: context.strings('hostChanged'),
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
                            ? Text(context.strings('unsupported'))
                            : null,
                        trailing: item.navigationId != null
                            ? const Icon(Icons.chevron_right)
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
