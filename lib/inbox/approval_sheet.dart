import 'dart:convert';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';

import '../conversations/approval_choices.dart';
import '../conversations/conversation_controller.dart';
import '../conversations/request_presentation.dart';
import '../core/strings.dart';
import '../ui/agent_identity.dart';
import '../ui/app_theme.dart';
import '../ui/approval_card.dart';
import '../ui/approval_file_changes.dart' show ApprovalFileChanges;
import '../ui/common.dart';
import '../ui/form_fields.dart' show InlineNotice;
import '../ui/sheets.dart';
import '../ui/status_tag.dart';
import '../ui/tokens.dart';

/// The label of a refusal or of a grant's scope, or the computer's own label
/// when the app does not know what the choice does.
String approvalChoiceLabel(BuildContext context, ApprovalChoice choice) {
  final s = context.strings;
  if (choice.interactionDecision?.label case final label?) return label;
  if (choice.plainDeny) return s.deny;
  final scope = switch (choice.scope) {
    'once' => s.scopeOnce,
    'session' => s.scopeSession,
    'persistent' => s.scopePersistent,
    _ => null,
  };
  final decision =
      choice.label ??
      s.decisionLabel(choice.interactionDecision?.kind.name ?? choice.id);
  return switch (choice.role) {
    ApprovalDecisionRole.allow ||
    ApprovalDecisionRole.allowBroad => scope ?? decision,
    _ => choice.broad && scope != null ? '$decision · $scope' : decision,
  };
}

/// Asks before a grant beyond this request is sent. Returns false when the
/// person cancels.
Future<bool> confirmBroadGrant(BuildContext context, ApprovalChoice choice) {
  final s = context.strings;
  if (choice.role != ApprovalDecisionRole.allowBroad) {
    final scope = choice.scope == 'persistent'
        ? s.scopePersistent
        : s.scopeSession;
    return confirmAction(
      context,
      s.confirm,
      '${approvalChoiceLabel(context, choice)} · $scope',
    );
  }
  final scope = s.scopeHint(choice.scope);
  return confirmAction(
    context,
    s.broadenTitle,
    '${approvalChoiceLabel(context, choice)}\n$scope',
  );
}

String _approvalSheetTitle(AppLocalizations s, Approval approval) =>
    switch (approval.method) {
      'item/commandExecution/requestApproval' => s.requestCommand,
      'item/fileChange/requestApproval' => s.requestFileChange,
      _ => approval.toolName ?? approval.method,
    };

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
    title: _approvalSheetTitle(context.strings, approval),
    builder: (_) => _ApprovalSheet(controller: controller, approval: approval),
  );
  if (choice == null || !context.mounted) return null;
  if (choice.broad && !await confirmBroadGrant(context, choice)) {
    return null;
  }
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
  PendingInteraction? _initialInteraction;
  bool _ended = false;
  @override
  void initState() {
    super.initState();
    // Capture the version when the sheet opens, before a live update.
    _initialInteraction = widget.controller.approvalInteraction(
      widget.approval,
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.controller,
    builder: (context, _) {
      final s = context.strings, colors = AppColors.of(context);
      final controller = widget.controller, approval = widget.approval;
      if (!controller.valid) {
        return AppSheetPage(
          actions: [
            LiquidGlassAction(
              id: 'approval-close',
              label: s.close,
              onPressed: () => Navigator.pop(context),
            ),
          ],
          children: [Text(s.hostChanged)],
        );
      }
      final interaction = controller.approvalInteraction(approval);
      final choices = choicesForApproval(controller, approval);
      final fresh = approvalCardState(controller, approval, choices);
      if (fresh == RequestCardState.expired ||
          controller.approvalResolved(approval) ||
          !sameJson(
            _initialInteraction?.binding.json,
            interaction?.binding.json,
          )) {
        _ended = true;
      }
      final state = _ended ? RequestCardState.expired : fresh;
      final current =
          state == RequestCardState.pending &&
          controller.approvalCurrent(approval);
      final grants = [?choices.once, ...choices.broader];
      final selected =
          grants.where((v) => v.id == _selected).firstOrNull ??
          grants.where((v) => v.available).firstOrNull ??
          grants.firstOrNull;
      final summary =
          interactionOperation(interaction) ?? approvalSummary(approval);
      final explanation = interactionSummary(interaction);
      final risk = interactionRiskTag(context, interaction);
      final reason = interactionRiskReason(s, interaction);
      final files = approvalFileChanges(approval);
      final persistent = grants.any((v) => v.scope == 'persistent');
      void choose(ApprovalChoice choice) {
        if (current && choice.available) Navigator.pop(context, choice);
      }

      return AppSheetPage(
        title: _approvalSheetTitle(s, approval),
        actions: [
          for (final (index, deny) in choices.deny.indexed)
            LiquidGlassAction(
              id: index == 0 ? 'approval-deny' : 'approval-deny-$index',
              label: approvalChoiceLabel(context, deny),
              onPressed: current && deny.available ? () => choose(deny) : null,
            ),
          for (final (index, native) in choices.native.indexed)
            LiquidGlassAction(
              id: 'approval-native-$index',
              label: approvalChoiceLabel(context, native),
              onPressed: current && native.available
                  ? () => choose(native)
                  : null,
            ),
          if (selected != null)
            LiquidGlassAction(
              id: 'approval-allow',
              label: s.allow,
              onPressed: current && selected.available
                  ? () => choose(selected)
                  : null,
            ),
          if (!current)
            LiquidGlassAction(
              id: 'approval-close',
              label: s.close,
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
              StatusTag(
                switch (state) {
                  RequestCardState.pending => AppStatus.waiting,
                  RequestCardState.checking => AppStatus.verify,
                  _ => AppStatus.idle,
                },
                label: switch (state) {
                  RequestCardState.pending => s.awaitingApproval,
                  RequestCardState.checking => s.statusVerify,
                  RequestCardState.expired => s.requestExpired,
                  RequestCardState.readOnly => s.readOnly,
                },
              ),
            ],
          ),
          if (risk != null) ...[
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                risk,
                if (reason != null)
                  Text(
                    reason,
                    style: AppText.meta.copyWith(color: colors.textSecondary),
                  ),
              ],
            ),
          ],
          if (explanation != null) ...[
            const SizedBox(height: 10),
            Text(explanation),
          ],
          if (summary != null && files.isEmpty) ...[
            const SizedBox(height: 14),
            CodeBox(summary, maxHeight: 200),
          ],
          if ((interaction?.cwd ?? approval.cwd) case final cwd?) ...[
            const SizedBox(height: 10),
            _Detail(label: s.workingDirectory, value: cwd, mono: true),
          ],
          if (files.isNotEmpty) ...[
            const SizedBox(height: 14),
            ApprovalFileChanges(files: files, expanded: true),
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
          if (state != RequestCardState.pending) ...[
            InlineNotice(
              icon: state == RequestCardState.expired
                  ? Icons.schedule
                  : Icons.lock_outline,
              text: switch (state) {
                RequestCardState.expired => s.staleRevision,
                RequestCardState.checking => s.pendingHint,
                _
                    when choices.isEmpty &&
                        approval.decisionOptions.isNotEmpty &&
                        !controller.hasInteractionContract =>
                  s.extendedRequired,
                _ => s.approvalReadOnly,
              },
            ),
            const SizedBox(height: 10),
          ],
          if (current && grants.length > 1 && selected != null) ...[
            Text(
              s.grantScope,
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
              onChanged: (value) {
                if (grants.any(
                  (grant) => grant.id == value && grant.available,
                )) {
                  setState(() => _selected = value);
                }
              },
            ),
            const SizedBox(height: 8),
            Text(
              selected.broad ? s.scopeHint(selected.scope) : s.scopeOnceHint,
              style: AppText.rowSubtitle.copyWith(color: colors.textPrimary),
            ),
          ],
          if (current && grants.isNotEmpty && !persistent) ...[
            const SizedBox(height: 8),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.info_outline, size: 14, color: colors.textTertiary),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    s.persistentHidden,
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
                  s.fullRequest,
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
