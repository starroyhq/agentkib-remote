import 'dart:async';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';

import '../core/strings.dart';
import '../ui/app_theme.dart';
import '../ui/common.dart';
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

class _QueueSheet extends StatelessWidget {
  const _QueueSheet({required this.controls});
  final ConversationControls controls;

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
      Widget button(
        String action,
        String label, {
        required bool enabled,
        required VoidCallback onPressed,
      }) => OutlinedButton(
        onPressed: enabled && controls.allowed(action, revision: revision)
            ? onPressed
            : null,
        child: Text(label),
      );
      return AppSheetPage(
        title: s.queue,
        actions: [
          LiquidGlassAction(
            id: 'queue-close',
            label: s.close,
            onPressed: () => Navigator.pop(context),
          ),
          if (c.session.agent == 'codex' && q?.items.isNotEmpty == true)
            LiquidGlassAction(
              id: 'queue-start',
              label: s.start,
              onPressed:
                  fresh &&
                      c.live?.status == 'idle' &&
                      controls.allowed('queue-start', revision: revision)
                  ? () =>
                        controls.run(context, 'queue-start', revision: revision)
                  : null,
            ),
          if (claude &&
              q != null &&
              (q.paused || q.requiresResume || q.items.isNotEmpty))
            LiquidGlassAction(
              id: toggle,
              label: toggle == 'queue-resume' ? s.resume : s.pause,
              onPressed: fresh && controls.allowed(toggle, revision: revision)
                  ? () => controls.run(context, toggle, revision: revision)
                  : null,
            ),
          LiquidGlassAction(
            id: 'queue-add',
            label: s.addQueue,
            onPressed: controls.allowed('queue-add')
                ? () => controls.textAction(context, 'queue-add', s.addQueue)
                : null,
          ),
        ],
        children: [
          if (controls.loading || c.acting) const LinearProgressIndicator(),
          if (!c.valid)
            Text(s.hostChanged)
          else ...[
            if (controls.error != null)
              ErrorNotice(controls.error!, retry: controls.load),
            if (q?.requiresResume == true)
              Text(s.queueRecovery)
            else if (q?.paused == true)
              Text(s.queuePaused),
            if (q != null && q.items.isEmpty)
              Text(
                s.empty,
                style: AppText.rowSubtitle.copyWith(
                  color: colors.textSecondary,
                ),
              ),
            if (q != null && !fresh) Text(s.staleDraft),
            for (final item in q?.items ?? const <QueueItem>[])
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(item.text, softWrap: true),
                    Text(
                      s.advancedStatus(item.status),
                      style: AppText.meta.copyWith(color: colors.textSecondary),
                    ),
                    if (item.hasAttachments) Text(s.queueAttachments),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        button(
                          'queue-update',
                          s.edit,
                          enabled:
                              fresh &&
                              controls.pendingItem(item) &&
                              !item.hasAttachments &&
                              item.attachmentIds.isEmpty,
                          onPressed: () => controls.textAction(
                            context,
                            'queue-update',
                            s.edit,
                            initial: item.text,
                            item: item,
                          ),
                        ),
                        button(
                          'queue-delete',
                          s.remove,
                          enabled: fresh && controls.pendingItem(item),
                          onPressed: () async {
                            if (await confirmAction(
                                  context,
                                  s.remove,
                                  s.deleteQueueHint,
                                ) &&
                                context.mounted) {
                              await controls.run(
                                context,
                                'queue-delete',
                                revision: revision,
                                parameters: {'queuedSubmissionId': item.id},
                              );
                            }
                          },
                        ),
                        if (pending.indexWhere((v) => v.id == item.id) > 0)
                          button(
                            'queue-reorder',
                            s.moveUp,
                            enabled: fresh,
                            onPressed: () {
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
                            },
                          ),
                      ],
                    ),
                  ],
                ),
              ),
          ],
        ],
      );
    },
  );
}
