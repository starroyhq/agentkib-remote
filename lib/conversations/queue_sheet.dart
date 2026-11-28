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
import '../ui/verify_card.dart';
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
  bool _draftStale = false;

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
      setState(() {
        _draftRevision = c.live?.revision;
        _draftStale = true;
      });
      return;
    }
    setState(() {
      _adding = true;
      _draftStale = false;
    });
    controls.clearStaleAction();
    final result = await controls.run(
      context,
      'queue-add',
      revision: revision,
      parameters: {'text': text},
    );
    if (!mounted) return;
    setState(() {
      _adding = false;
      if (result?.accepted == true) {
        _draft.clear();
        _draftRevision = null;
      }
    });
  }

  Widget _itemRow(
    BuildContext context,
    SessionQueue queue,
    QueueItem item,
    int index,
    bool Function(String) can,
  ) {
    final s = context.strings;
    final order = can('queue-reorder')
        ? controls.moveUpOrder(queue, item.id)
        : const <String>[];
    final itemParameters = {'queuedSubmissionId': item.id};
    return QueueItemRow(
      key: ValueKey('queue-item-${item.id}'),
      position: index + 1,
      text: item.text.isNotEmpty || !item.containsAttachments
          ? item.text
          : s.permAttachments,
      status: switch (item.status) {
        'claimed' => s.running,
        'dispatched' || 'unknown' => s.statusVerify,
        _ => s.advancedStatus(item.status),
      },
      attachmentNote: item.containsAttachments ? s.queueAttachments : null,
      editLabel: s.edit,
      moveUpLabel: s.moveUp,
      removeLabel: s.remove,
      steerLabel: controls.queueOffers('steer') ? s.steer : null,
      onSteer: can('queue-steer') && controls.queueItemAllows(item, 'steer')
          ? () => controls.runQueue(
              context,
              queue,
              'queue-steer',
              parameters: itemParameters,
            )
          : null,
      onEdit: can('queue-update') && controls.queueItemAllows(item, 'update')
          ? () => controls.textAction(
              context,
              'queue-update',
              s.edit,
              initial: item.text,
              item: item,
            )
          : null,
      onMoveUp: order.isNotEmpty
          ? () => controls.runQueue(
              context,
              queue,
              'queue-reorder',
              parameters: {'queuedSubmissionIds': order},
            )
          : null,
      onRemove: can('queue-delete') && controls.queueItemAllows(item, 'delete')
          ? () async {
              if (await confirmAction(
                    context,
                    s.remove,
                    s.deleteQueueHint,
                    destructive: true,
                    confirmLabel: s.remove,
                  ) &&
                  context.mounted) {
                await controls.runQueue(
                  context,
                  queue,
                  'queue-delete',
                  parameters: itemParameters,
                );
              }
            }
          : null,
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controls,
    builder: (context, _) {
      final s = context.strings, colors = AppColors.of(context);
      final c = controls.c, q = controls.queue;
      final fresh = controls.queueFresh;
      final paused = q?.paused == true || q?.requiresResume == true;
      final toggle = paused ? 'resume' : 'pause';
      bool can(String action) =>
          fresh && controls.allowed(action, revision: controls.queueRevision);
      final items = q?.items ?? const <QueueItem>[];
      final canAdd = controls.allowed('queue-add');
      final verifying = c.pending.any((item) => item.kind.startsWith('queue-'));
      Widget? control;
      if (controls.queueOffers(toggle)) {
        final id = 'queue-$toggle';
        control = LiquidGlassButton(
          key: ValueKey(id),
          id: id,
          icon: paused ? Icons.play_arrow : Icons.pause,
          sfSymbol: paused ? 'play' : 'pause',
          label: paused ? s.resume : s.pause,
          onPressed: q != null && (paused || items.isNotEmpty) && can(id)
              ? () => controls.runQueue(context, q, id)
              : null,
        );
      } else if (controls.queueOffers('start') && items.isNotEmpty) {
        control = LiquidGlassButton(
          key: const ValueKey('queue-start'),
          id: 'queue-start',
          icon: Icons.play_arrow,
          sfSymbol: 'play',
          label: s.start,
          onPressed: q != null && c.live?.status == 'idle' && can('queue-start')
              ? () => controls.runQueue(context, q, 'queue-start')
              : null,
        );
      }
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
            title: q == null ? s.queue : '${s.queue} · ${items.length}',
            subtitle: [
              if (c.title.trim().isNotEmpty) c.title.trim(),
              agentName(c.session.agent),
            ].join(' · '),
            trailing: control,
          ),
          const SizedBox(height: 16),
          if (controls.loading || c.acting)
            const DelayedSpinner(padding: EdgeInsets.only(bottom: 12)),
          if (!c.valid)
            InlineNotice(icon: Icons.link_off, text: s.hostChanged)
          else ...[
            if (controls.error != null)
              ErrorNotice(controls.error!, retry: controls.load),
            if (verifying)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: VerifyCard(
                  key: const ValueKey('queue-verify'),
                  onVerify: c.acting
                      ? null
                      : () async {
                          await perform(context, c.reconcile);
                          if (context.mounted) await controls.load();
                        },
                ),
              ),
            if (paused)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: InlineNotice(
                  key: const ValueKey('queue-paused'),
                  tone: NoticeTone.warning,
                  icon: Icons.pause_circle_outline,
                  text: q!.requiresResume ? s.queueRecovery : s.queuePaused,
                ),
              ),
            if (((q != null && !fresh && !controls.loading) ||
                    _draftStale ||
                    controls.staleAction) &&
                controls.error == null)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: InlineNotice(
                  key: const ValueKey('queue-stale'),
                  tone: NoticeTone.warning,
                  text: s.staleDraft,
                  actionLabel: s.reloadDraft,
                  onAction: controls.loading
                      ? null
                      : () {
                          setState(() => _draftStale = false);
                          controls.load();
                        },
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
                      _itemRow(context, q!, item, index, can),
                  ],
                ),
              ),
            AppTextField(
              fieldKey: const ValueKey('queue-draft'),
              controller: _draft,
              semanticLabel: s.addQueue,
              hint: s.addQueue,
              enabled: canAdd && !_adding,
              autocorrect: true,
              clearable: false,
              minLines: 1,
              maxLines: 4,
              textInputAction: TextInputAction.newline,
              onChanged: (value) => setState(() {
                _draftStale = false;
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
