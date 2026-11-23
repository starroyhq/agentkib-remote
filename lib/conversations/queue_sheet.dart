import 'package:agentkib_remote/ui/toast.dart';
import 'dart:async';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';

import '../core/strings.dart';
import '../ui/agent_identity.dart';
import '../ui/app_theme.dart';
import '../ui/common.dart';
import '../ui/form_fields.dart';
import '../ui/group.dart';
import '../ui/queue_item_row.dart';
import '../ui/sheets.dart';
import '../ui/tokens.dart';
import 'advanced_strings.dart';
import 'conversation_controls.dart';

/// The conversation's queue: the messages waiting for this turn to end, in
/// order, with edit, remove and move up; adding one; and starting, pausing or
/// resuming the queue. Each action carries the revision the queue was read
/// at and is refused when the conversation has changed since.
Future<void> showQueueSheet(
  BuildContext context,
  ConversationControls controls,
) {
  unawaited(controls.load());
  return showAppSheet<void>(
    context,
    title: context.strings.queue,
    builder: (_) => _QueueSheet(controls: controls),
  );
}

class _QueueSheet extends StatefulWidget {
  const _QueueSheet({required this.controls});
  final ConversationControls controls;

  @override
  State<_QueueSheet> createState() => _QueueSheetState();
}

class _QueueSheetState extends State<_QueueSheet> {
  final _draft = TextEditingController();

  /// The revision the new item was written against: read when typing
  /// starts, like the revision of an input dialog when it opens.
  int? _draftRevision;
  bool _adding = false;

  @override
  void dispose() {
    _draft.clear();
    _draft.dispose();
    super.dispose();
  }

  ConversationControls get controls => widget.controls;

  /// Queues the typed message if the conversation did not change while it
  /// was written; otherwise says so and keeps the text, so a second press
  /// sends it against the state now shown.
  Future<void> _add() async {
    final c = controls.c, text = _draft.text.trim();
    if (text.isEmpty || _adding) return;
    final revision = _draftRevision ?? c.live?.revision;
    if (revision == null ||
        !controls.allowed('queue-add', revision: revision)) {
      _draftRevision = c.live?.revision;
      showAppToast(context, context.strings.staleDraft, success: false);
      return;
    }
    setState(() => _adding = true);
    final result = await controls.run(
      context,
      'queue-add',
      revision: revision,
      parameters: {'text': text},
    );
    if (!mounted) return;
    setState(() {
      _adding = false;
      if (result != null) {
        _draft.clear();
        _draftRevision = null;
      }
    });
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controls,
    builder: (context, _) {
      final s = context.strings, colors = AppColors.of(context);
      final c = controls.c, q = controls.queue;
      final revision = controls.queueRevision, fresh = controls.queueFresh;
      final pending = controls.pendingQueue;
      final claude = c.session.agent == 'claude-code';
      final toggle = q != null && (q.paused || q.requiresResume)
          ? 'queue-resume'
          : 'queue-pause';
      bool can(String action) =>
          fresh && controls.allowed(action, revision: revision);
      Widget? control;
      if (c.session.agent == 'codex' && q?.items.isNotEmpty == true) {
        control = LiquidGlassButton(
          key: const ValueKey('queue-start'),
          id: 'queue-start',
          icon: Icons.play_arrow,
          sfSymbol: 'play',
          label: s.start,
          onPressed: c.live?.status == 'idle' && can('queue-start')
              ? () => controls.run(context, 'queue-start', revision: revision)
              : null,
        );
      } else if (claude &&
          q != null &&
          (q.paused || q.requiresResume || q.items.isNotEmpty)) {
        final resume = toggle == 'queue-resume';
        control = LiquidGlassButton(
          key: ValueKey(toggle),
          id: toggle,
          icon: resume ? Icons.play_arrow : Icons.pause,
          sfSymbol: resume ? 'play' : 'pause',
          label: resume ? s.resume : s.pause,
          onPressed: can(toggle)
              ? () => controls.run(context, toggle, revision: revision)
              : null,
        );
      }
      final items = q?.items ?? const <QueueItem>[];
      final canAdd = controls.allowed('queue-add');
      return AppSheetPage(
        actions: [
          LiquidGlassAction(
            id: 'queue-close',
            label: s.close,
            onPressed: () => Navigator.pop(context),
          ),
          LiquidGlassAction(
            id: 'queue-add',
            label: s.addQueue,
            onPressed: canAdd && !_adding && _draft.text.trim().isNotEmpty
                ? _add
                : null,
          ),
        ],
        children: [
          AppSheetHeader(
            // The sheet is titled Queue; its header counts the items.
            title: q == null ? s.queue : '${items.length}',
            subtitle: [
              if (c.title.trim().isNotEmpty) c.title.trim(),
              agentName(c.session.agent),
            ].join(' · '),
            trailing: control,
          ),
          const SizedBox(height: 16),
          if (c.acting)
            const Padding(
              padding: EdgeInsets.only(bottom: 12),
              child: LinearProgressIndicator(minHeight: 2),
            ),
          if (!c.valid)
            InlineNotice(icon: Icons.link_off, text: s.hostChanged)
          else ...[
            if (controls.error != null)
              ErrorNotice(controls.error!, retry: controls.load),
            if (q?.requiresResume == true || q?.paused == true)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: InlineNotice(
                  key: const ValueKey('queue-paused'),
                  tone: NoticeTone.warning,
                  icon: Icons.pause_circle_outline,
                  text: q!.requiresResume ? s.queueRecovery : s.queuePaused,
                ),
              ),
            if (q != null && !fresh)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: InlineNotice(
                  key: const ValueKey('queue-stale'),
                  tone: NoticeTone.warning,
                  text: s.staleDraft,
                  actionLabel: s.reloadDraft,
                  onAction: controls.loading ? null : controls.load,
                ),
              ),
            if (q != null && items.isEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Text(
                  s.empty,
                  style: AppText.rowSubtitle.copyWith(
                    color: colors.textSecondary,
                  ),
                ),
              ),
            if (items.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 16),
                child: AppGroup(
                  separatorIndent: 14,
                  children: [
                    for (final (index, item) in items.indexed)
                      QueueItemRow(
                        key: ValueKey('queue-item-${item.id}'),
                        position: index + 1,
                        text: item.text,
                        status: s.advancedStatus(item.status),
                        attachmentNote:
                            item.hasAttachments || item.attachmentIds.isNotEmpty
                            ? s.queueAttachments
                            : null,
                        editLabel: s.edit,
                        moveUpLabel: s.moveUp,
                        removeLabel: s.remove,
                        // Hosts that can move a waiting message into the
                        // running turn say so; the others show no button.
                        steerLabel: controls.has('queue-steer')
                            ? s.steer
                            : null,
                        onSteer:
                            controls.pendingItem(item) && can('queue-steer')
                            ? () => controls.run(
                                context,
                                'queue-steer',
                                revision: revision,
                                parameters: {'queuedSubmissionId': item.id},
                              )
                            : null,
                        onEdit:
                            controls.pendingItem(item) &&
                                !item.hasAttachments &&
                                item.attachmentIds.isEmpty &&
                                can('queue-update')
                            ? () => controls.textAction(
                                context,
                                'queue-update',
                                s.edit,
                                initial: item.text,
                                item: item,
                              )
                            : null,
                        onMoveUp:
                            pending.indexWhere((v) => v.id == item.id) > 0 &&
                                can('queue-reorder')
                            ? () {
                                final ids = pending.map((v) => v.id).toList(),
                                    index = pending.indexWhere(
                                      (v) => v.id == item.id,
                                    );
                                final previous = ids[index - 1];
                                ids[index - 1] = ids[index];
                                ids[index] = previous;
                                controls.run(
                                  context,
                                  'queue-reorder',
                                  revision: revision,
                                  parameters: {'queuedSubmissionIds': ids},
                                );
                              }
                            : null,
                        onRemove:
                            controls.pendingItem(item) && can('queue-delete')
                            ? () async {
                                if (await confirmAction(
                                      context,
                                      s.remove,
                                      s.deleteQueueHint,
                                      destructive: true,
                                      confirmLabel: s.remove,
                                    ) &&
                                    context.mounted) {
                                  await controls.run(
                                    context,
                                    'queue-delete',
                                    revision: revision,
                                    parameters: {'queuedSubmissionId': item.id},
                                  );
                                }
                              }
                            : null,
                      ),
                  ],
                ),
              ),
            AppTextField(
              fieldKey: const ValueKey('queue-draft'),
              controller: _draft,
              semanticLabel: s.addQueue,
              hint: s.queueHint,
              enabled: canAdd && !_adding,
              autocorrect: true,
              clearable: false,
              minLines: 1,
              maxLines: 4,
              textInputAction: TextInputAction.newline,
              onChanged: (value) => setState(() {
                if (value.trim().isEmpty) {
                  _draftRevision = null;
                } else {
                  _draftRevision ??= c.live?.revision;
                }
              }),
            ),
          ],
        ],
      );
    },
  );
}
