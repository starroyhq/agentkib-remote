import 'dart:convert';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';

import '../conversations/approval_choices.dart';
import '../conversations/conversation_controller.dart';
import '../core/strings.dart';
import '../ui/agent_identity.dart';
import '../ui/app_theme.dart';
import '../ui/approval_card.dart';
import '../ui/common.dart';
import '../ui/sheets.dart';
import '../ui/status_tag.dart';
import '../ui/tokens.dart';

/// The label of a refusal or of a grant's scope, or the computer's own label
/// when the app does not know what the choice does.
String approvalChoiceLabel(BuildContext context, ApprovalChoice choice) {
  final s = context.strings;
  if (choice.role == ApprovalDecisionRole.deny) {
    return choice.plainDeny ? s('deny') : choice.label ?? s(choice.id);
  }
  return switch (choice.scope) {
    'once' => s('scopeOnce'),
    'session' => s('scopeSession'),
    'persistent' => s('scopePersistent'),
    _ => choice.label ?? s(choice.id),
  };
}

/// Asks before a grant beyond this request is sent. Returns false when the
/// person cancels.
Future<bool> confirmBroadGrant(BuildContext context, ApprovalChoice choice) {
  final s = context.strings;
  final scope = switch (choice.scope) {
    'session' || 'persistent' => s('scope_${choice.scope}'),
    _ => s('broadenHint'),
  };
  return confirmAction(
    context,
    s('broadenTitle'),
    '${approvalChoiceLabel(context, choice)}\n$scope',
  );
}

/// The details of one approval with its full request and the scope of the
/// grant, which starts at this request only. Returns the chosen decision; a
/// broader grant is confirmed before it is returned.
Future<ApprovalChoice?> showApprovalSheet(
  BuildContext context, {
  required ConversationController controller,
  required Approval approval,
}) async {
  final choice = await showAppSheet<ApprovalChoice>(
    context,
    title: approval.toolName ?? approval.method,
    builder: (_) => _ApprovalSheet(controller: controller, approval: approval),
  );
  if (choice == null || !context.mounted) return null;
  if (choice.broad && !await confirmBroadGrant(context, choice)) return null;
  return choice;
}

class _ApprovalSheet extends StatefulWidget {
  const _ApprovalSheet({required this.controller, required this.approval});
  final ConversationController controller;
  final Approval approval;

  @override
  State<_ApprovalSheet> createState() => _ApprovalSheetState();
}

class _ApprovalSheetState extends State<_ApprovalSheet> {
  String? _selected;
  bool _requestOpen = false;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.controller,
    builder: (context, _) {
      final s = context.strings, colors = AppColors.of(context);
      final controller = widget.controller, approval = widget.approval;
      final current = controller.approvalCurrent(approval);
      final choices = ApprovalChoices.of(
        approval,
        extended: controller.host.access?.device?.extendedApproval == true,
      );
      final grants = [?choices.once, ...choices.broader];
      final selected =
          grants.where((v) => v.id == _selected).firstOrNull ??
          grants.firstOrNull;
      final deny = choices.deny.firstOrNull;
      final summary = approvalSummary(approval);
      final files = approvalFileChanges(approval);
      final persistent = grants.any((v) => v.scope == 'persistent');
      void choose(ApprovalChoice choice) => Navigator.pop(context, choice);
      return AppSheetPage(
        title: approval.toolName ?? approval.method,
        actions: [
          if (deny != null)
            LiquidGlassAction(
              id: 'approval-deny',
              label: approvalChoiceLabel(context, deny),
              onPressed: current ? () => choose(deny) : null,
            ),
          if (selected != null)
            LiquidGlassAction(
              id: 'approval-allow',
              label: s('allow'),
              onPressed: current ? () => choose(selected) : null,
            ),
          if (deny == null && selected == null)
            LiquidGlassAction(
              id: 'approval-close',
              label: s('close'),
              onPressed: () => Navigator.pop(context),
            ),
        ],
        children: [
          Row(
            children: [
              SizedBox.square(
                dimension: 32,
                child: Center(
                  child: Semantics(
                    label: agentName(controller.session.agent),
                    child: AgentMark(agent: controller.session.agent),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  controller.session.title.isEmpty
                      ? controller.session.id
                      : controller.session.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: AppText.rowSubtitle.copyWith(
                    color: colors.textSecondary,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              StatusTag(AppStatus.waiting, label: s('awaitingApproval')),
            ],
          ),
          if (summary != null && files.isEmpty) ...[
            const SizedBox(height: 14),
            CodeBox(summary, maxHeight: 200),
          ],
          if (approval.cwd case final cwd?) ...[
            const SizedBox(height: 10),
            _Detail(label: s('workingDirectory'), value: cwd, mono: true),
          ],
          if (files.isNotEmpty) ...[
            const SizedBox(height: 14),
            _FileList(files),
          ],
          const SizedBox(height: 14),
          _RequestToggle(
            open: _requestOpen,
            onToggle: () => setState(() => _requestOpen = !_requestOpen),
          ),
          if (_requestOpen)
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 280),
              child: SingleChildScrollView(
                child: SelectableText(
                  const JsonEncoder.withIndent('  ').convert(approval.json),
                  style: appMono.copyWith(
                    fontSize: 12,
                    color: colors.textSecondary,
                  ),
                ),
              ),
            ),
          const SizedBox(height: 18),
          if (choices.isEmpty)
            Text(
              approval.decisionOptions.isNotEmpty
                  ? s('extendedRequired')
                  : s('unsupported'),
              style: AppText.rowSubtitle.copyWith(color: colors.textSecondary),
            )
          else if (!current)
            Text(
              s('stale_revision'),
              style: AppText.rowSubtitle.copyWith(color: colors.textSecondary),
            ),
          if (grants.length > 1 && selected != null) ...[
            Text(
              s('grantScope'),
              style: AppText.meta.copyWith(color: colors.textSecondary),
            ),
            const SizedBox(height: 8),
            LiquidGlassSegmentedControl<String>(
              segments: [
                for (final grant in grants)
                  LiquidGlassSegment(
                    value: grant.id,
                    label: approvalChoiceLabel(context, grant),
                  ),
              ],
              selected: selected.id,
              onChanged: (value) => setState(() => _selected = value),
            ),
            const SizedBox(height: 8),
            Text(
              selected.broad
                  ? (selected.scope == 'session' ||
                            selected.scope == 'persistent'
                        ? s('scope_${selected.scope}')
                        : s('broadenHint'))
                  : s('scopeOnceHint'),
              style: AppText.rowSubtitle.copyWith(color: colors.textPrimary),
            ),
          ],
          if (grants.isNotEmpty && !persistent) ...[
            const SizedBox(height: 8),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.info_outline, size: 14, color: colors.textTertiary),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    s('persistentHidden'),
                    style: AppText.meta.copyWith(color: colors.textTertiary),
                  ),
                ),
              ],
            ),
          ],
          const SizedBox(height: 8),
        ],
      );
    },
  );
}

class _Detail extends StatelessWidget {
  const _Detail({required this.label, required this.value, this.mono = false});
  final String label, value;
  final bool mono;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: AppText.meta.copyWith(color: colors.textSecondary)),
        const SizedBox(width: 12),
        Expanded(
          child: SelectableText(
            value,
            style: mono
                ? appMono.copyWith(fontSize: 12, color: colors.textPrimary)
                : AppText.rowSubtitle.copyWith(color: colors.textPrimary),
          ),
        ),
      ],
    );
  }
}

class _RequestToggle extends StatelessWidget {
  const _RequestToggle({required this.open, required this.onToggle});
  final bool open;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    final s = context.strings, colors = AppColors.of(context);
    return Semantics(
      button: true,
      expanded: open,
      child: InkWell(
        onTap: onToggle,
        borderRadius: BorderRadius.circular(AppRadius.sm),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  s('fullRequest'),
                  style: AppText.rowTitle.copyWith(color: colors.textPrimary),
                ),
              ),
              Text(
                'JSON',
                style: appMono.copyWith(
                  fontSize: 12,
                  color: colors.textTertiary,
                ),
              ),
              const SizedBox(width: 4),
              Icon(
                open ? Icons.expand_less : Icons.expand_more,
                size: AppIconSize.small,
                color: colors.textSecondary,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The files an approval would change, with their kind and folder. Inline
/// diffs need the content from the computer and are not shown here.
class _FileList extends StatelessWidget {
  const _FileList(this.files);
  final List<ApprovalFileChange> files;

  @override
  Widget build(BuildContext context) {
    final s = context.strings, colors = AppColors.of(context);
    String mark(String? kind) => switch (kind) {
      'add' || 'added' || 'create' => 'A',
      'delete' || 'deleted' || 'remove' => 'D',
      'update' || 'modify' || 'modified' || 'edit' => 'M',
      _ => '·',
    };
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(AppRadius.md),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              s('filesCount').replaceAll('{n}', '${files.length}'),
              style: AppText.meta.copyWith(color: colors.textSecondary),
            ),
            for (final file in files)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Row(
                  children: [
                    SizedBox.square(
                      dimension: 28,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: colors.surface2,
                          borderRadius: BorderRadius.circular(AppRadius.sm),
                        ),
                        child: Center(
                          child: Text(
                            mark(file.kind),
                            semanticsLabel: file.kind,
                            style: appMono.copyWith(
                              fontSize: 12,
                              color: colors.textSecondary,
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(child: _Path(file.path)),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _Path extends StatelessWidget {
  const _Path(this.path);
  final String path;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final slash = path.lastIndexOf('/');
    final name = slash < 0 ? path : path.substring(slash + 1);
    final folder = slash <= 0 ? null : path.substring(0, slash);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          name.isEmpty ? path : name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: AppText.rowTitle.copyWith(color: colors.textPrimary),
        ),
        if (folder != null)
          Text(
            folder,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AppText.meta.copyWith(color: colors.textSecondary),
          ),
      ],
    );
  }
}
