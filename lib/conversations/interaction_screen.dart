import 'dart:convert';
import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import '../core/strings.dart';
import '../ui/chrome.dart';
import '../ui/common.dart';
import '../ui/sheets.dart';
import '../ui/tokens.dart';
import 'conversation_controller.dart';

/// Pending approvals and agent questions for one conversation.
class InteractionScreen extends StatelessWidget {
  const InteractionScreen({super.key, required this.controller});
  final ConversationController controller;
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) {
      final s = context.strings, live = controller.live;
      return Scaffold(
        appBar: appNavigationBar(context, title: s('approvals')),
        body: !controller.valid
            ? EmptyState(icon: Icons.link_off, message: s('hostChanged'))
            : ListView(
                padding: const EdgeInsets.all(AppSpace.gutter),
                children: [
                  if (live?.approvals.isEmpty == true &&
                      live?.questions.isEmpty == true)
                    EmptyState(icon: Icons.done_all, message: s('empty')),
                  for (final approval in live?.approvals ?? <Approval>[])
                    _ApprovalCard(controller: controller, approval: approval),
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
                        trailing: const Icon(Icons.chevron_right, size: AppIconSize.small),
                        onTap: controller.questionCurrent(question)
                            ? () async {
                                final answers =
                                    await showAppSheet<
                                      Map<String, List<String>>
                                    >(
                                      context,
                                      title: s('answer'),
                                      builder: (_) => _QuestionSheet(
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

enum _DecisionRole { allow, allowBroad, deny }

const _denyWords = ['decline', 'deny', 'denied', 'cancel', 'reject', 'abort'];

bool _isDeny(String key) => _denyWords.any(key.toLowerCase().contains);

_DecisionRole _roleOfOption(DecisionOption option) {
  final decision = option.decision;
  if (_isDeny(decision is String ? decision : option.id)) {
    return _DecisionRole.deny;
  }
  return option.scope == 'once'
      ? _DecisionRole.allow
      : _DecisionRole.allowBroad;
}

_DecisionRole _roleOfDecision(Approval approval, String id) {
  final kind =
      approval.options.where((v) => v.optionId == id).firstOrNull?.kind ?? '';
  final key = '$id $kind'.toLowerCase();
  if (_isDeny(key)) return _DecisionRole.deny;
  return key.contains('always') || key.contains('session')
      ? _DecisionRole.allowBroad
      : _DecisionRole.allow;
}

class _Decision {
  const _Decision(this.label, this.role, this.onPressed);
  final String label;
  final _DecisionRole role;
  final VoidCallback? onPressed;
}

/// The one line a person must read before approving: the command, a tool
/// input or the files about to change. The complete request stays visible
/// below it; this only keeps the decisive part from being buried in it.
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

class _ApprovalCard extends StatelessWidget {
  const _ApprovalCard({required this.controller, required this.approval});
  final ConversationController controller;
  final Approval approval;

  List<_Decision> _decisions(BuildContext context) {
    final s = context.strings;
    final current = controller.approvalCurrent(approval);
    if (approval.decisionOptions.isNotEmpty) {
      return [
        for (final option in approval.decisionOptions)
          _Decision(
            option.label,
            _roleOfOption(option),
            !current || controller.host.access?.device?.extendedApproval != true
                ? null
                : () async {
                    final extended = option.scope != 'once';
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
                        nativeDecision: option.decision,
                        confirmExtendedScope: extended,
                      ),
                    );
                  },
          ),
      ];
    }
    return [
      for (final decision in approval.availableDecisions)
        _Decision(
          approval.options
                  .where((v) => v.optionId == decision)
                  .firstOrNull
                  ?.name ??
              s(decision),
          _roleOfDecision(approval, decision),
          !current
              ? null
              : () => perform(
                  context,
                  () => controller.approve(approval, decision: decision),
                ),
        ),
    ];
  }

  Widget _button(_Decision decision) => decision.role == _DecisionRole.allow
      ? FilledButton(onPressed: decision.onPressed, child: Text(decision.label))
      : OutlinedButton(
          onPressed: decision.onPressed,
          child: Text(decision.label),
        );

  @override
  Widget build(BuildContext context) {
    final s = context.strings, theme = Theme.of(context);
    final summary = approvalSummary(approval);
    final decisions = _decisions(context);
    final main = [
      ...decisions.where((d) => d.role == _DecisionRole.deny),
      ...decisions.where((d) => d.role == _DecisionRole.allow),
    ];
    final broad = decisions.where((d) => d.role == _DecisionRole.allowBroad);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(AppSpace.gutter - 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              approval.toolName ?? approval.method,
              style: theme.textTheme.titleMedium,
            ),
            if (approval.cwd != null)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: SelectableText(
                  approval.cwd!,
                  style: appMono.copyWith(
                    fontSize: 12,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            if (summary != null)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: CodeBox(summary, maxHeight: 160),
              ),
            Padding(
              padding: const EdgeInsets.only(top: 16, bottom: 4),
              child: Text(
                s('details'),
                style: theme.textTheme.labelMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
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
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 16),
            if (!approvalRenderable(approval))
              Text(s('unsupported'))
            else ...[
              if (main.isNotEmpty)
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [for (final decision in main) _button(decision)],
                ),
              for (final decision in broad)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: _button(decision),
                ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Monospaced, selectable block for commands and paths.
class CodeBox extends StatelessWidget {
  const CodeBox(this.text, {super.key, this.maxHeight});
  final String text;
  final double? maxHeight;
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Container(
      width: double.infinity,
      constraints: BoxConstraints(maxHeight: maxHeight ?? double.infinity),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: colors.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(AppRadius.sm),
      ),
      child: SingleChildScrollView(
        child: SelectableText(
          text,
          style: appMono.copyWith(fontSize: 13, height: 1.4),
        ),
      ),
    );
  }
}

class _QuestionSheet extends StatefulWidget {
  const _QuestionSheet({required this.request, required this.controller});
  final UserQuestionRequest request;
  final ConversationController controller;
  @override
  State<_QuestionSheet> createState() => _QuestionSheetState();
}

class _QuestionSheetState extends State<_QuestionSheet> {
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
  Widget build(BuildContext context) {
    final s = context.strings;
    if (ended) {
      return AppSheetPage(
        actions: [
          LiquidGlassAction(
            id: 'question-close',
            label: s('close'),
            onPressed: () => Navigator.pop(context),
          ),
        ],
        children: [Text(s('stale_revision'))],
      );
    }
    final answerable =
        widget.controller.questionCurrent(widget.request) &&
        !widget.request.questions.any(
          (q) =>
              values(q).isEmpty ||
              values(q).any(
                (value) =>
                    value.length > 4096 || utf8.encode(value).length > 8192,
              ),
        );
    return AppSheetPage(
      title: s('answer'),
      actions: [
        LiquidGlassAction(
          id: 'question-cancel',
          label: s('cancel'),
          onPressed: () => Navigator.pop(context),
        ),
        LiquidGlassAction(
          id: 'question-submit',
          label: s('answer'),
          onPressed: !answerable
              ? null
              : () => Navigator.pop(context, {
                  for (final q in widget.request.questions) q.id: values(q),
                }),
        ),
      ],
      children: [
        for (final q in widget.request.questions) ...[
          Text(q.question, style: Theme.of(context).textTheme.titleSmall),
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
              decoration: InputDecoration(labelText: s('customAnswer')),
              onChanged: (_) => setState(() {
                if (!q.multiSelect) selected[q.id] = {};
              }),
            ),
          const SizedBox(height: 16),
        ],
      ],
    );
  }
}
