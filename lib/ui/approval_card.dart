import 'dart:convert';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/material.dart';

import '../core/strings.dart';
import 'approval_file_changes.dart';
import 'app_theme.dart';
import 'request_card.dart';
import 'status_tag.dart';
import 'tokens.dart';

export 'request_card.dart' show RequestCardState;

/// What a decision does, which decides where an [ApprovalCard] places it.
enum ApprovalDecisionRole { allow, allowBroad, deny, native }

/// One button of an [ApprovalCard]. A null [onPressed] shows it disabled.
@immutable
class ApprovalDecision {
  const ApprovalDecision(this.label, this.role, this.onPressed);
  final String label;
  final ApprovalDecisionRole role;
  final VoidCallback? onPressed;
}

const _denyWords = ['decline', 'deny', 'denied', 'cancel', 'reject', 'abort'];

bool _isDeny(String key) => _denyWords.any(key.toLowerCase().contains);

/// The role of a native decision option: a refusal, a one-time grant, or a
/// grant beyond this request. A refusal is named by its decision, such as
/// `decline` or `{"decline": {}}`, or by its option ID.
ApprovalDecisionRole approvalOptionRole(DecisionOption option) {
  final decision = option.decision;
  final name = decision is String
      ? decision
      : decision is Map &&
            decision.length == 1 &&
            decision.keys.single is String
      ? decision.keys.single as String
      : '';
  if (_isDeny('$name ${option.id}')) {
    return ApprovalDecisionRole.deny;
  }
  return option.scope == 'once'
      ? ApprovalDecisionRole.allow
      : ApprovalDecisionRole.allowBroad;
}

/// The role of one of [approval]'s `availableDecisions`.
ApprovalDecisionRole approvalDecisionRole(Approval approval, String id) {
  final kind =
      approval.options.where((v) => v.optionId == id).firstOrNull?.kind ?? '';
  final key = '$id $kind'.toLowerCase();
  if (_isDeny(key)) return ApprovalDecisionRole.deny;
  return key.contains('always') || key.contains('session')
      ? ApprovalDecisionRole.allowBroad
      : ApprovalDecisionRole.allow;
}

/// Category copy for both new hosts and older hosts that report only a method.
String approvalRequestTitle(AppLocalizations s, Approval approval) {
  final kind =
      approval.json['presentation'] ??
      switch (approval.method) {
        'item/commandExecution/requestApproval' => 'command',
        'item/fileChange/requestApproval' => 'files',
        'item/permissions/requestApproval' => 'permissions',
        'mcpServer/elicitation/request' => 'mcp',
        'claude/can_use_tool' ||
        'dsh/approval' ||
        'session/request_permission' => 'tool',
        _ => null,
      };
  return switch (kind) {
    'command' || 'network' => s.requestCommand,
    'files' => s.requestFileChange,
    'permissions' => s.permission,
    'mcp' || 'tool' => s.requestTool,
    _ => s.approvalKind,
  };
}

/// Keep parameters and offered decisions visible without the RPC routing key.
String approvalRequestDetails(Approval approval) =>
    const JsonEncoder.withIndent('  ').convert({
      for (final entry in approval.json.entries)
        if (entry.key != 'method') entry.key: entry.value,
    });

/// The one line a person must read before approving: the command, a tool
/// input or the files about to change. The complete request stays available;
/// this only keeps the decisive part from being buried in it.
String? approvalSummary(Approval approval) {
  String? text(Object? value) {
    final joined = value is String
        ? value
        : value is List && value.every((item) => item is String)
        ? value.join(' ')
        : null;
    return joined == null || joined.trim().isEmpty ? null : joined;
  }

  final command = text(approval.command);
  if (command != null) return command;
  final input = approval.input;
  if (input is Map) {
    for (final key in const ['command', 'cmd', 'file_path', 'path', 'url']) {
      final value = text(input[key]);
      if (value != null) return value;
    }
  }
  final changes = approval.changes;
  if (changes is Map && changes.isNotEmpty) {
    return changes.keys.map((key) => key.toString()).join('\n');
  }
  if (changes is List) {
    final paths = [
      for (final change in changes)
        if (change is Map && change['path'] is String) change['path'] as String,
    ];
    if (paths.isNotEmpty) return paths.join('\n');
  }
  return null;
}

/// A pending approval: who asks, the command or files at stake, where it
/// runs, and the decisions. A refusal sits beside the one-time grant, which
/// is the solid button; grants beyond this request each get their own row,
/// unless [onMoreOptions] moves them into a separate sheet.
class ApprovalCard extends StatelessWidget {
  const ApprovalCard({
    super.key,
    required this.approval,
    required this.decisions,
    this.title,
    this.subtitle,
    this.agent,
    this.statusLabel,
    this.supported = true,
    this.showRequest = false,
    this.onMoreOptions,
    this.explanation,
    this.risk,
    this.state = RequestCardState.pending,
    this.stateMessage,
    this.onCheck,
    this.operation,
    this.workingDirectory,
    this.footer,
  });
  final Approval approval;
  final List<ApprovalDecision> decisions;

  /// Defaults to the approval category.
  final String? title;
  final String? subtitle;

  /// Agent ID shown as a mark before the title. Hidden when null.
  final String? agent;

  /// Text of the waiting tag; defaults to "Awaiting approval".
  final String? statusLabel;

  /// False when the app cannot render this request's decisions.
  final bool supported;

  /// Shows the complete request below the summary.
  final bool showRequest;

  /// Opens the full decision sheet. When set, broader grants stay off the
  /// card.
  final VoidCallback? onMoreOptions;

  /// One-line explanation provided by the computer. Reserved for host
  /// protocol support; hidden when null.
  final String? explanation;

  /// Risk tag provided by the computer. Hidden when null.
  final Widget? risk;

  final RequestCardState state;
  final String? stateMessage;
  final VoidCallback? onCheck;

  /// Display overrides from the host's optional interaction metadata.
  final String? operation, workingDirectory;

  /// Optional footer action block, e.g. terminal handover when occupied.
  final Widget? footer;

  @override
  Widget build(BuildContext context) {
    final s = context.strings, colors = AppColors.of(context);
    final theme = Theme.of(context);
    final files = approvalFileChanges(approval);
    final summary =
        operation ?? (files.isEmpty ? approvalSummary(approval) : null);
    final cwd = workingDirectory ?? approval.cwd;
    final displayState = !supported && state == RequestCardState.pending
        ? RequestCardState.readOnly
        : state;
    final enabled =
        supported &&
        (displayState == RequestCardState.pending ||
            displayState == RequestCardState.notDelivered);
    final showDecisions =
        supported && displayState != RequestCardState.checking;
    final main = [
      ...decisions.where((d) => d.role == ApprovalDecisionRole.deny),
      ...decisions.where((d) => d.role == ApprovalDecisionRole.allow),
    ];
    final broad = onMoreOptions != null
        ? const <ApprovalDecision>[]
        : decisions.where(
            (d) =>
                d.role == ApprovalDecisionRole.allowBroad ||
                d.role == ApprovalDecisionRole.native,
          );
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            RequestCardHeader(
              state: displayState,
              awaitingLabel: s.awaitingApproval,
              statusLabel: statusLabel,
              title: title ?? approvalRequestTitle(s, approval),
              subtitle: subtitle,
              agent: agent,
            ),
            if (explanation != null)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Text(
                  explanation!,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: colors.textPrimary,
                  ),
                ),
              ),
            if (summary != null)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: CodeBox(summary, maxHeight: 160),
              ),
            if (files.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: ApprovalFileChanges(files: files),
              ),
            if (cwd != null || risk != null)
              Padding(
                padding: const EdgeInsets.only(top: 5),
                child: Row(
                  children: [
                    if (risk != null) Flexible(child: risk!),
                    if (risk != null && cwd != null) const SizedBox(width: 6),
                    if (cwd != null) ...[
                      Icon(
                        Icons.folder_outlined,
                        size: 14,
                        color: colors.textTertiary,
                        semanticLabel: s.workingDirectory,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: SelectableText(
                          cwd,
                          style: appMono.copyWith(
                            fontSize: 12,
                            color: colors.textSecondary,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            if (showRequest) ...[
              Padding(
                padding: const EdgeInsets.only(top: 14, bottom: 4),
                child: Text(
                  s.details,
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: colors.textSecondary,
                  ),
                ),
              ),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 240),
                child: SingleChildScrollView(
                  child: SelectableText(
                    approvalRequestDetails(approval),
                    style: appMono.copyWith(
                      fontSize: 12,
                      color: colors.textSecondary,
                    ),
                  ),
                ),
              ),
            ],
            if (displayState == RequestCardState.expired ||
                displayState == RequestCardState.checking ||
                stateMessage != null)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: RequestCardNotice(
                  state: displayState,
                  message: stateMessage,
                  onCheck: onCheck,
                ),
              ),
            if (showDecisions || onMoreOptions != null) ...[
              const SizedBox(height: 10),
              // Side by side when they fit; otherwise stacked at the end.
              OverflowBar(
                alignment: onMoreOptions == null
                    ? MainAxisAlignment.end
                    : MainAxisAlignment.spaceBetween,
                overflowSpacing: 8,
                overflowAlignment: OverflowBarAlignment.end,
                children: [
                  if (onMoreOptions != null)
                    TextButton(
                      onPressed: onMoreOptions,
                      style: TextButton.styleFrom(
                        foregroundColor: colors.textSecondary,
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Flexible(
                            child: Text(enabled ? s.moreOptions : s.details),
                          ),
                          const SizedBox(width: 2),
                          const Icon(
                            Icons.chevron_right,
                            size: AppIconSize.tiny,
                          ),
                        ],
                      ),
                    ),
                  if (showDecisions && main.isNotEmpty)
                    OverflowBar(
                      spacing: 8,
                      overflowSpacing: 8,
                      overflowAlignment: OverflowBarAlignment.end,
                      children: [for (final d in main) _button(d, enabled)],
                    ),
                ],
              ),
              if (showDecisions)
                for (final decision in broad)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Align(
                      alignment: AlignmentDirectional.centerEnd,
                      child: _button(decision, enabled),
                    ),
                  ),
            ],
            if (footer != null) ...[const SizedBox(height: 12), footer!],
          ],
        ),
      ),
    );
  }

  Widget _button(ApprovalDecision decision, bool enabled) {
    final onPressed = enabled ? decision.onPressed : null;
    return decision.role == ApprovalDecisionRole.allow
        ? FilledButton(onPressed: onPressed, child: Text(decision.label))
        : OutlinedButton(onPressed: onPressed, child: Text(decision.label));
  }
}

/// The host's reported risk. Only a high-risk notice uses a red tone.
class ApprovalRiskTag extends StatelessWidget {
  const ApprovalRiskTag({
    super.key,
    required this.label,
    required this.highRisk,
  });

  final String label;
  final bool highRisk;

  @override
  Widget build(BuildContext context) => StatusTag(
    highRisk ? AppStatus.failed : AppStatus.idle,
    label: label,
    mark: false,
  );
}

/// Monospaced, selectable block for commands and paths, on the secondary
/// fill of a card.
class CodeBox extends StatelessWidget {
  const CodeBox(this.text, {super.key, this.maxHeight});
  final String text;
  final double? maxHeight;
  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    return Container(
      width: double.infinity,
      constraints: BoxConstraints(maxHeight: maxHeight ?? double.infinity),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: colors.surface2,
        borderRadius: BorderRadius.circular(AppRadius.md),
      ),
      child: SingleChildScrollView(
        child: SelectableText(
          text,
          style: appMono.copyWith(
            fontSize: 13,
            height: 1.5,
            color: colors.textPrimary,
          ),
        ),
      ),
    );
  }
}
