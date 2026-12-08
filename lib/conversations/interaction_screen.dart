import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import '../core/strings.dart';
import '../ui/agent_identity.dart';
import '../ui/app_theme.dart';
import '../ui/chrome.dart';
import '../ui/common.dart';
import '../ui/form_fields.dart';
import '../ui/question_card.dart'
    show QuestionNoteInput, QuestionPreviewBlock, answerWithinLimits;
import '../ui/request_card.dart';
import '../ui/sheets.dart';
import '../ui/status_tag.dart';
import '../ui/tokens.dart';
import 'conversation_controller.dart';
import 'request_presentation.dart';
import 'request_prompts.dart';

/// Pending approvals and agent questions for one conversation.
class InteractionScreen extends StatelessWidget {
  const InteractionScreen({super.key, required this.controller});
  final ConversationController controller;
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) {
      final s = context.strings, live = controller.live;
      final activeApprovals = activeLiveApprovals(controller);
      final activeApprovalKeys = {
        for (final item in activeApprovals) (item.requestId, item.turnId),
      };
      final approvals = [
        ...activeApprovals,
        for (final item in controller.retainedTerminalApprovals)
          if (!activeApprovalKeys.contains((item.requestId, item.turnId))) item,
      ];
      final activeQuestions = activeLiveQuestions(controller);
      final activeQuestionKeys = {
        for (final item in activeQuestions) (item.requestId, item.turnId),
      };
      final questions = [
        ...activeQuestions,
        for (final item in controller.retainedTerminalQuestions)
          if (!activeQuestionKeys.contains((item.requestId, item.turnId))) item,
      ];
      return Scaffold(
        appBar: appNavigationBar(context, title: s.approvals),
        body: !controller.valid
            ? const HostChangedState()
            : ListView(
                padding: const EdgeInsets.all(AppSpace.gutter),
                children: [
                  if (live != null && approvals.isEmpty && questions.isEmpty)
                    EmptyState(icon: Icons.done_all, message: s.empty),
                  for (final approval in approvals)
                    ApprovalPrompt(
                      key: ValueKey((
                        'approval',
                        approval.requestId,
                        approval.turnId,
                      )),
                      controller: controller,
                      approval: approval,
                      showRequest: true,
                      onDecide: (choice) => perform(
                        context,
                        () => controller.approve(
                          approval,
                          decision: choice.decision,
                          nativeDecision: choice.nativeDecision,
                          interactionDecision: choice.interactionDecision,
                          confirmExtendedScope: choice.broad,
                        ),
                      ),
                    ),
                  for (final question in questions)
                    if (isObservedTerminalQuestion(live, question) ||
                        controller.questionExpired(question) ||
                        controller.questionHandledElsewhere(question))
                      QuestionPrompt(
                        key: ValueKey((
                          'question',
                          question.requestId,
                          question.turnId,
                        )),
                        controller: controller,
                        question: question,
                        title: s.questionKind,
                        subtitle: agentName(controller.session.agent),
                        onAnswer: (answers, decision, {answerNotes}) => perform(
                          context,
                          () => controller.answer(
                            question,
                            answers,
                            answerNotes: answerNotes,
                            interactionDecision: decision,
                          ),
                        ),
                      )
                    else
                      Card(
                        child: ListTile(
                          title: Text(
                            question.questions
                                .map((q) => q.question)
                                .join('\n'),
                          ),
                          trailing: const Icon(
                            Icons.chevron_right,
                            size: AppIconSize.small,
                          ),
                          onTap: () async {
                            final decision = controller.questionDecision(
                              question,
                            );
                            final result = await showQuestionSheet(
                              context,
                              controller: controller,
                              request: question,
                              decision: decision,
                            );
                            if (result != null && context.mounted) {
                              await perform(
                                context,
                                () => controller.answer(
                                  question,
                                  result.answers,
                                  answerNotes: result.answerNotes,
                                  interactionDecision: decision,
                                ),
                              );
                            }
                          },
                        ),
                      ),
                ],
              ),
      );
    },
  );
}

/// Answer payload returned by [showQuestionSheet].
class QuestionSheetResult {
  const QuestionSheetResult({required this.answers, this.answerNotes});

  final Map<String, List<String>> answers;
  final Map<String, String>? answerNotes;
}

/// Opens the full answer form for [request]: several questions, single and
/// multiple choice, option previews with optional notes, custom answers and
/// secret input. Returns null when cancelled or when the question is no longer
/// current.
Future<QuestionSheetResult?> showQuestionSheet(
  BuildContext context, {
  required ConversationController controller,
  required UserQuestionRequest request,
  InteractionDecision? decision,
}) => showAppSheet<QuestionSheetResult>(
  context,
  title: context.strings.answer,
  builder: (_) => _QuestionSheet(
    request: request,
    controller: controller,
    decision: decision,
  ),
);

class _QuestionSheet extends StatefulWidget {
  const _QuestionSheet({
    required this.request,
    required this.controller,
    required this.decision,
  });
  final UserQuestionRequest request;
  final ConversationController controller;
  final InteractionDecision? decision;
  @override
  State<_QuestionSheet> createState() => _QuestionSheetState();
}

class _QuestionSheetState extends State<_QuestionSheet> {
  final selected = <String, Set<String>>{};

  /// Questions whose custom answer is chosen.
  final customChosen = <String>{};
  bool ended = false;
  bool _handledElsewhere = false;
  late final custom = {
    for (final q in widget.request.questions) q.id: TextEditingController(),
  };
  late final notes = {
    for (final q in widget.request.questions) q.id: TextEditingController(),
  };

  @override
  void initState() {
    super.initState();
    _handledElsewhere = widget.controller.questionHandledElsewhere(
      widget.request,
    );
    if (_handledElsewhere) ended = true;
    widget.controller.addListener(_changed);
  }

  bool get _bindingChanged {
    final controller = widget.controller;
    final decision = controller.questionDecision(widget.request);
    final presented = widget.decision;
    final decisionChanged = presented == null
        ? decision != null
        : decision == null || !presented.matches(decision);
    return controller.valid &&
        controller.live != null &&
        (decisionChanged ||
            !controller.questionPending(widget.request) ||
            controller.questionHandledElsewhere(widget.request) ||
            controller.questionExpired(widget.request) ||
            controller.questionResolved(widget.request));
  }

  void _changed() {
    if (!mounted) return;
    if (widget.controller.questionHandledElsewhere(widget.request)) {
      _handledElsewhere = true;
    }
    if (_bindingChanged) ended = true;
    if (ended || !widget.controller.questionCurrent(widget.request)) {
      // A stale or locked form must not retain a previous secret, selection, or note.
      selected.clear();
      customChosen.clear();
      for (final value in custom.values) {
        value.clear();
      }
      for (final value in notes.values) {
        value.clear();
      }
    } else if (!widget.controller.supportsAnswerNotes) {
      for (final value in notes.values) {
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
    for (final c in notes.values) {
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

  QuestionOption? _selectedPreviewOption(UserQuestion q) {
    if (q.multiSelect || _usesCustom(q)) return null;
    final chosen = selected[q.id];
    if (chosen == null || chosen.length != 1) return null;
    final label = chosen.first;
    final option = q.options.where((o) => o.label == label).firstOrNull;
    if (option == null || option.preview == null || option.preview!.isEmpty) {
      return null;
    }
    return option;
  }

  bool _noteTooLong(UserQuestion q, {required bool allowNotes}) {
    if (!allowNotes || _selectedPreviewOption(q) == null) return false;
    final text = notes[q.id]!.text;
    return text.trim().isNotEmpty && !answerNoteWithinLimits(text);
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
    notes[q.id]!.clear();
  });

  void _chooseCustom(UserQuestion q) => setState(() {
    if (customChosen.remove(q.id)) {
      custom[q.id]!.clear();
      return;
    }
    customChosen.add(q.id);
    if (!q.multiSelect) {
      selected[q.id] = {};
      notes[q.id]!.clear();
    }
  });

  @override
  Widget build(BuildContext context) {
    final s = context.strings, colors = AppColors.of(context);
    if (!widget.controller.valid) {
      return AppSheetPage(
        actions: [
          LiquidGlassAction(
            id: 'question-cancel',
            label: s.close,
            onPressed: () => Navigator.pop(context),
          ),
        ],
        children: [Text(s.hostChanged)],
      );
    }
    final session = widget.controller.session;
    final questions = widget.request.questions;
    final liveState = questionCardState(widget.controller, widget.request);
    final handledElsewhere =
        _handledElsewhere || liveState == RequestCardState.handledElsewhere;
    final locked = ended || _bindingChanged;
    final state = handledElsewhere
        ? RequestCardState.handledElsewhere
        : locked
        ? RequestCardState.expired
        : liveState;
    final open =
        !locked &&
        (state == RequestCardState.pending ||
            state == RequestCardState.notDelivered) &&
        widget.controller.questionCurrent(widget.request);
    final allowNotes = open && widget.controller.supportsAnswerNotes;
    final interaction = widget.controller.questionInteraction(widget.request);
    final explanation = interactionSummary(interaction);
    final risk = interactionRiskTag(context, interaction);
    final answerable =
        open &&
        !questions.any(
          (q) =>
              values(q).isEmpty ||
              values(q).any((value) => !answerWithinLimits(value)) ||
              _noteTooLong(q, allowNotes: allowNotes),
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
              : () {
                  final answers = {
                    for (final q in questions) q.id: values(q),
                  };
                  final cleanNotes = allowNotes
                      ? sanitizeAnswerNotes(widget.request, answers, {
                          for (final entry in notes.entries)
                            entry.key: entry.value.text,
                        })
                      : null;
                  Navigator.pop(
                    context,
                    QuestionSheetResult(
                      answers: answers,
                      answerNotes: cleanNotes,
                    ),
                  );
                },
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
          trailing: StatusTag(
            switch (state) {
              RequestCardState.pending ||
              RequestCardState.notDelivered => AppStatus.waiting,
              RequestCardState.checking => AppStatus.verify,
              _ => AppStatus.idle,
            },
            label: switch (state) {
              RequestCardState.pending ||
              RequestCardState.notDelivered => s.awaitingAnswer,
              RequestCardState.readOnly => s.readOnly,
              RequestCardState.expired => s.requestExpired,
              RequestCardState.handledElsewhere => s.questionHandledElsewhere,
              RequestCardState.checking =>
                widget.controller.questionUnconfirmed(widget.request)
                    ? s.outcomeUnconfirmed
                    : s.statusChecking,
            },
          ),
        ),
        const SizedBox(height: 16),
        if (explanation != null) ...[
          Text(explanation),
          const SizedBox(height: 10),
        ],
        if (risk != null) ...[
          Align(alignment: AlignmentDirectional.centerStart, child: risk),
          const SizedBox(height: 10),
        ],
        if (state == RequestCardState.handledElsewhere ||
            state == RequestCardState.expired ||
            state == RequestCardState.checking) ...[
          if (state == RequestCardState.handledElsewhere)
            InlineNotice(
              key: const ValueKey('question-handled-elsewhere'),
              icon: Icons.check_circle_outline,
              text: s.questionHandledElsewhere,
            )
          else if (state == RequestCardState.expired)
            InlineNotice(
              key: const ValueKey('question-expired'),
              icon: Icons.schedule,
              text: s.staleRevision,
            )
          else
            RequestCardNotice(
              state: state,
              message: widget.controller.questionUnconfirmed(widget.request)
                  ? s.outcomeUnconfirmed
                  : s.statusChecking,
            ),
          const SizedBox(height: 16),
        ],
        for (final (index, q) in questions.indexed) ...[
          if (questions.length > 1 || q.options.isNotEmpty || q.isSecret)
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
                  if (q.isSecret)
                    StatusTag(
                      AppStatus.idle,
                      label: s.secretAnswer,
                      mark: false,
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
          if (open)
            if (_selectedPreviewOption(q) case final selectedPreview?) ...[
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: QuestionPreviewBlock(
                key: ValueKey(
                  'question-sheet-preview-${q.id}-${selectedPreview.label}',
                ),
                label: selectedPreview.label,
                preview: selectedPreview.preview!,
                footer: allowNotes
                    ? QuestionNoteInput(
                        questionId: q.id,
                        questionText: q.question,
                        controller: notes[q.id]!,
                        enabled: open,
                        onChanged: (_) => setState(() {}),
                      )
                    : null,
              ),
            ),
            if (_noteTooLong(q, allowNotes: allowNotes))
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(
                  s.questionNoteTooLong,
                  key: ValueKey('question-sheet-note-error-${q.id}'),
                  style: AppText.meta.copyWith(color: colors.failed.text),
                ),
              ),
          ],
          if (open && q.multiSelect)
            for (final option in q.options)
              if (option.preview != null &&
                  option.preview!.isNotEmpty &&
                  (selected[q.id]?.contains(option.label) ?? false))
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: QuestionPreviewBlock(
                    key: ValueKey(
                      'question-sheet-preview-${q.id}-${option.label}',
                    ),
                    label: option.label,
                    preview: option.preview!,
                  ),
                ),
          if (!open)
            for (final option in q.options)
              if (option.preview != null && option.preview!.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: QuestionPreviewBlock(
                    key: ValueKey(
                      'question-sheet-preview-readonly-${q.id}-${option.label}',
                    ),
                    label: option.label,
                    preview: option.preview!,
                    dimmed: true,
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
          if (open && _usesCustom(q))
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
