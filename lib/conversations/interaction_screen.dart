import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import '../core/strings.dart';
import '../ui/agent_identity.dart';
import '../ui/app_theme.dart';
import '../ui/approval_card.dart';
import '../ui/chrome.dart';
import '../ui/common.dart';
import '../ui/form_fields.dart';
import '../ui/question_card.dart' show answerWithinLimits;
import '../ui/sheets.dart';
import '../ui/status_tag.dart';
import '../ui/tokens.dart';
import 'conversation_controller.dart';

/// Where to answer a request this app cannot, while the agent's own app runs
/// the conversation; null to say the host does not support it.
String? answerElsewhereText(AppLocalizations s, ConversationController c) =>
    c.live?.followsExternalTurn == true
    ? s.handleIn(agentName(c.session.agent))
    : null;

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
        appBar: appNavigationBar(context, title: s.approvals),
        body: !controller.valid
            ? const HostChangedState()
            : ListView(
                padding: const EdgeInsets.all(AppSpace.gutter),
                children: [
                  if (live?.approvals.isEmpty == true &&
                      live?.questions.isEmpty == true)
                    EmptyState(icon: Icons.done_all, message: s.empty),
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
                            ? Text(
                                answerElsewhereText(s, controller) ??
                                    s.unsupported,
                              )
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
                          '${option.label}\n${s.scopeHint(option.scope)}',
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
              s.decisionLabel(decision),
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
    unsupportedText: answerElsewhereText(context.strings, controller),
    showRequest: true,
  );
}

/// Opens the full answer form for [request]: several questions, single and
/// multiple choice, custom answers and secret input. Returns the answers by
/// question ID, or null when cancelled or when the question is no longer
/// current.
Future<Map<String, List<String>>?> showQuestionSheet(
  BuildContext context, {
  required ConversationController controller,
  required UserQuestionRequest request,
}) => showAppSheet<Map<String, List<String>>>(
  context,
  title: context.strings.answer,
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

  /// Questions whose custom answer is chosen.
  final customChosen = <String>{};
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
      // The question was answered elsewhere or expired: drop every choice,
      // including secret text, and keep only the explanation.
      ended = true;
      selected.clear();
      customChosen.clear();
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

  bool _usesCustom(UserQuestion q) =>
      q.allowCustom && (q.options.isEmpty || customChosen.contains(q.id));

  List<String> values(UserQuestion q) {
    final text = custom[q.id]!.text.trim();
    final own = _usesCustom(q) && text.isNotEmpty;
    if (!q.multiSelect && _usesCustom(q)) return [if (own) text];
    return [...?selected[q.id], if (own) text];
  }

  void _choose(UserQuestion q, String label) => setState(() {
    final previous = selected[q.id] ?? <String>{};
    if (q.multiSelect) {
      selected[q.id] = previous.contains(label)
          ? ({...previous}..remove(label))
          : {...previous, label};
      return;
    }
    selected[q.id] = previous.contains(label) ? {} : {label};
    customChosen.remove(q.id);
    custom[q.id]!.clear();
  });

  void _chooseCustom(UserQuestion q) => setState(() {
    if (customChosen.remove(q.id)) {
      custom[q.id]!.clear();
      return;
    }
    customChosen.add(q.id);
    if (!q.multiSelect) selected[q.id] = {};
  });

  @override
  Widget build(BuildContext context) {
    final s = context.strings, colors = AppColors.of(context);
    final session = widget.controller.session;
    final questions = widget.request.questions;
    final open = !ended && widget.controller.questionCurrent(widget.request);
    final answerable =
        open &&
        !questions.any(
          (q) =>
              values(q).isEmpty ||
              values(q).any((value) => !answerWithinLimits(value)),
        );
    return AppSheetPage(
      actions: [
        LiquidGlassAction(
          id: 'question-cancel',
          label: s.cancel,
          onPressed: () => Navigator.pop(context),
        ),
        LiquidGlassAction(
          id: 'question-submit',
          label: s.submit,
          onPressed: !answerable
              ? null
              : () => Navigator.pop(context, {
                  for (final q in questions) q.id: values(q),
                }),
        ),
      ],
      children: [
        AppSheetHeader(
          leading: SizedBox.square(
            dimension: 48,
            child: Center(
              child: Semantics(
                label: agentName(session.agent),
                child: AgentMark(agent: session.agent, size: 32),
              ),
            ),
          ),
          title: s.answer,
          subtitle: [
            if (session.title.trim().isNotEmpty) session.title.trim(),
            agentName(session.agent),
          ].join(' · '),
          trailing: ended
              ? null
              : StatusTag(AppStatus.waiting, label: s.awaitingAnswer),
        ),
        const SizedBox(height: 16),
        if (ended) ...[
          InlineNotice(
            key: const ValueKey('question-expired'),
            icon: Icons.schedule,
            // The agent's own app takes answers too; there the first wins.
            text: widget.controller.live?.followsExternalTurn == true
                ? s.answeredIn(agentName(session.agent))
                : s.staleRevision,
          ),
          const SizedBox(height: 16),
        ],
        for (final (index, q) in questions.indexed) ...[
          if (questions.length > 1 || q.options.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Wrap(
                spacing: 8,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (questions.length > 1)
                    Text(
                      s.questionNumber(index + 1, questions.length),
                      style: AppText.rowSubtitle.copyWith(
                        fontWeight: FontWeight.w600,
                        color: colors.textSecondary,
                      ),
                    ),
                  if (q.options.isNotEmpty)
                    StatusTag(
                      AppStatus.idle,
                      label: q.multiSelect ? s.multipleChoice : s.singleChoice,
                      mark: false,
                    ),
                ],
              ),
            ),
          Text(
            q.question,
            style: AppText.rowTitle.copyWith(
              fontSize: 17,
              color: colors.textPrimary,
            ),
          ),
          const SizedBox(height: 10),
          for (final option in q.options)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: ChoiceOption(
                label: option.label,
                description: option.description,
                multiSelect: q.multiSelect,
                selected: selected[q.id]?.contains(option.label) ?? false,
                onTap: open ? () => _choose(q, option.label) : null,
              ),
            ),
          if (q.allowCustom && q.options.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: ChoiceOption(
                key: ValueKey('question-custom-${q.id}'),
                label: s.customAnswer,
                multiSelect: q.multiSelect,
                selected: customChosen.contains(q.id),
                onTap: open ? () => _chooseCustom(q) : null,
              ),
            ),
          if (_usesCustom(q))
            AppTextField(
              fieldKey: ValueKey('question-text-${q.id}'),
              controller: custom[q.id]!,
              semanticLabel: s.customAnswer,
              hint: s.customAnswer,
              enabled: open,
              secret: q.isSecret,
              autocorrect: !q.isSecret,
              autofocus: q.options.isNotEmpty,
              maxLength: 4096,
              minLines: 1,
              maxLines: q.isSecret ? 1 : 4,
              textInputAction: TextInputAction.done,
              onChanged: (_) => setState(() {}),
            ),
          const SizedBox(height: 12),
        ],
      ],
    );
  }
}
