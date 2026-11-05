import 'dart:convert';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/material.dart';

import '../core/strings.dart';
import 'agent_identity.dart';
import 'app_theme.dart';
import 'status_tag.dart';
import 'tokens.dart';

/// What a decision does, which decides where an [ApprovalCard] places it.
enum ApprovalDecisionRole { allow, allowBroad, deny }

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
    this.unsupportedText,
    this.showRequest = false,
    this.onMoreOptions,
    this.explanation,
    this.risk,
  });
  final Approval approval;
  final List<ApprovalDecision> decisions;

  /// Defaults to the tool or method name the computer reports.
  final String? title;
  final String? subtitle;

  /// Agent ID shown as a mark before the title. Hidden when null.
  final String? agent;

  /// Text of the waiting tag; defaults to "Awaiting approval".
  final String? statusLabel;

  /// False when the app cannot render this request's decisions; the card
  /// then explains that instead of offering buttons.
  final bool supported;

  /// Where to answer instead, such as the agent's own app; defaults to the
  /// host not supporting the request.
  final String? unsupportedText;

  /// Shows the complete request below the summary.
  final bool showRequest;

  /// Opens the full decision sheet. When set, broader grants stay off the
  /// card.
  final VoidCallback? onMoreOptions;

  /// One-line explanation provided by the computer. Reserved for host
  /// protocol support; hidden when null.
  final String? explanation;

  /// Risk tag provided by the computer. Reserved for host protocol support;
  /// hidden when null.
  final Widget? risk;

  @override
  Widget build(BuildContext context) {
    final s = context.strings, colors = AppColors.of(context);
    final theme = Theme.of(context);
    final summary = approvalSummary(approval);
    final cwd = approval.cwd;
    final main = [
      ...decisions.where((d) => d.role == ApprovalDecisionRole.deny),
      ...decisions.where((d) => d.role == ApprovalDecisionRole.allow),
    ];
    final broad = onMoreOptions != null
        ? const <ApprovalDecision>[]
        : decisions.where((d) => d.role == ApprovalDecisionRole.allowBroad);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            LayoutBuilder(
              builder: (context, constraints) => Row(
                children: [
                  if (agent != null) ...[
                    SizedBox.square(
                      dimension: 32,
                      child: Center(
                        child: Semantics(
                          label: agentName(agent),
                          child: AgentMark(agent: agent),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                  ],
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title ?? approval.toolName ?? approval.method,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: AppText.rowTitle.copyWith(
                            color: colors.textPrimary,
                          ),
                        ),
                        if (subtitle != null)
                          Padding(
                            padding: const EdgeInsets.only(top: 1),
                            child: Text(
                              subtitle!,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: AppText.meta.copyWith(
                                color: colors.textSecondary,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  // A long label yields to the title, as in a list row.
                  ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: constraints.maxWidth * .45,
                    ),
                    child: StatusTag(
                      AppStatus.waiting,
                      label: statusLabel ?? s.awaitingApproval,
                    ),
                  ),
                ],
              ),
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
            if (cwd != null || risk != null)
              Padding(
                padding: const EdgeInsets.only(top: 5),
                child: Row(
                  children: [
                    if (risk != null) ...[risk!, const SizedBox(width: 6)],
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
                    const JsonEncoder.withIndent('  ').convert(approval.json),
                    style: appMono.copyWith(
                      fontSize: 12,
                      color: colors.textSecondary,
                    ),
                  ),
                ),
              ),
            ],
            const SizedBox(height: 10),
            if (!supported)
              Text(
                unsupportedText ?? s.unsupported,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: colors.textSecondary,
                ),
              )
            else ...[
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
                          Flexible(child: Text(s.moreOptions)),
                          const SizedBox(width: 2),
                          const Icon(
                            Icons.chevron_right,
                            size: AppIconSize.tiny,
                          ),
                        ],
                      ),
                    ),
                  OverflowBar(
                    spacing: 8,
                    overflowSpacing: 8,
                    overflowAlignment: OverflowBarAlignment.end,
                    children: [for (final d in main) _button(d)],
                  ),
                ],
              ),
              for (final decision in broad)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Align(
                    alignment: AlignmentDirectional.centerEnd,
                    child: _button(decision),
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _button(ApprovalDecision decision) =>
      decision.role == ApprovalDecisionRole.allow
      ? FilledButton(onPressed: decision.onPressed, child: Text(decision.label))
      : OutlinedButton(
          onPressed: decision.onPressed,
          child: Text(decision.label),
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
