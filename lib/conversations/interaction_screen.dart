import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import '../core/strings.dart';
import '../ui/approval_card.dart';
import '../ui/chrome.dart';
import '../ui/common.dart';
import '../ui/question_card.dart' show answerWithinLimits;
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
                    _ApprovalEntry(controller: controller, approval: approval),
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
                        trailing: const Icon(
                          Icons.chevron_right,
                          size: AppIconSize.small,
                        ),
                        onTap: controller.questionCurrent(question)
                            ? () async {
                                final answers = await showQuestionSheet(
                                  context,
                                  controller: controller,
                                  request: question,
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

/// Builds the decisions of one approval from the controller's grants and
/// renders them on an [ApprovalCard] with the complete request.
class _ApprovalEntry extends StatelessWidget {
  const _ApprovalEntry({required this.controller, required this.approval});
  final ConversationController controller;
  final Approval approval;

  List<ApprovalDecision> _decisions(BuildContext context) {
    final s = context.strings;
    final current = controller.approvalCurrent(approval);
    if (approval.decisionOptions.isNotEmpty) {
      return [
        for (final option in approval.decisionOptions)
          ApprovalDecision(
            option.label,
            approvalOptionRole(option),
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
        ApprovalDecision(
          approval.options
                  .where((v) => v.optionId == decision)
                  .firstOrNull
                  ?.name ??
              s(decision),
          approvalDecisionRole(approval, decision),
          !current
              ? null
              : () => perform(
                  context,
                  () => controller.approve(approval, decision: decision),
                ),
        ),
    ];
  }

  @override
  Widget build(BuildContext context) => ApprovalCard(
    approval: approval,
    agent: controller.session.agent,
    decisions: _decisions(context),
    supported: approvalRenderable(approval),
    showRequest: true,
  );
}

/// Opens the full answer form for [request]: single and multiple choice,
/// custom answers and secret input. Returns the answers by question ID, or
/// null when cancelled or when the question is no longer current.
Future<Map<String, List<String>>?> showQuestionSheet(
  BuildContext context, {
  required ConversationController controller,
  required UserQuestionRequest request,
}) => showAppSheet<Map<String, List<String>>>(
  context,
  title: context.strings('answer'),
  builder: (_) => _QuestionSheet(request: request, controller: controller),
);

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
              values(q).any((value) => !answerWithinLimits(value)),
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
