import 'dart:convert';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/material.dart';

import '../core/strings.dart';
import 'app_theme.dart';
import 'form_fields.dart';
import 'request_card.dart';
import 'status_tag.dart';
import 'tokens.dart';

export 'request_card.dart' show RequestCardState;

/// The host's limit for one answer value: 4096 characters and 8 KiB.
bool answerWithinLimits(String value) =>
    value.length <= 4096 && utf8.encode(value).length <= 8192;

/// An agent's question with its options inline. The selection stays on the
/// card until [onSubmit]; free text goes through [onCustomAnswer], which
/// opens the full answer sheet. A new [request] clears the selection.
class QuestionCard extends StatefulWidget {
  const QuestionCard({
    super.key,
    required this.request,
    this.title,
    this.subtitle,
    this.agent,
    this.statusLabel,
    this.enabled = true,
    this.supported = true,
    this.viewable,
    this.terminalOwned = false,
    this.allowAnswerNotes = false,
    this.onSubmit,
    this.onSubmitWithNotes,
    this.onCustomAnswer,
    this.explanation,
    this.risk,
    this.state = RequestCardState.pending,
    this.stateMessage,
    this.onCheck,
    this.onDetails,
    this.footer,
  });
  final UserQuestionRequest request;

  /// Usually the conversation title. The header shows only the status
  /// without it.
  final String? title;
  final String? subtitle;

  /// Agent ID shown as a mark before the title. Hidden when null.
  final String? agent;

  /// Text of the waiting tag; defaults to "Awaiting answer".
  final String? statusLabel;

  /// False while the question cannot be answered, for example when the
  /// computer has not granted sending; options and submit are disabled.
  final bool enabled;

  /// False when the app cannot answer this request directly; unless [viewable]
  /// is true (e.g. an observed terminal question), the card hides options.
  final bool supported;

  /// Whether the question prompt, options, and pagination can be viewed even
  /// when [supported] is false. Defaults to [supported].
  final bool? viewable;

  /// Independent state indicating the session is currently owned by a terminal
  /// process; does not couple answerability to terminal ownership.
  final bool terminalOwned;

  /// True only when this session's host advertised `answerNotesVersion: 1` on
  /// `GET /api/web/v1/access`. Controls visibility and submission of optional
  /// notes beneath single-choice option previews.
  final bool allowAnswerNotes;

  /// Receives the chosen option labels by question ID.
  final ValueChanged<Map<String, List<String>>>? onSubmit;

  /// Receives the chosen option labels and optional sanitized preview notes
  /// (null when no non-empty note applies or notes are unsupported).
  final void Function(
    Map<String, List<String>> answers,
    Map<String, String>? answerNotes,
  )?
  onSubmitWithNotes;
  final VoidCallback? onCustomAnswer;
  final String? explanation;
  final Widget? risk;
  final RequestCardState state;
  final String? stateMessage;
  final VoidCallback? onCheck, onDetails;
  final Widget? footer;

  @override
  State<QuestionCard> createState() => _QuestionCardState();
}

class _QuestionCardState extends State<QuestionCard> {
  final selected = <String, Set<String>>{};
  final _noteControllers = <String, TextEditingController>{};
  int _pageIndex = 0;

  TextEditingController _noteControllerFor(String questionId) =>
      _noteControllers.putIfAbsent(questionId, TextEditingController.new);

  void _clearNote(String questionId) {
    final controller = _noteControllers[questionId];
    if (controller != null && controller.text.isNotEmpty) {
      controller.clear();
    }
  }

  void _clearAllNotes() {
    for (final controller in _noteControllers.values) {
      controller.clear();
    }
  }

  Map<String, String> get _rawNotes => {
    for (final entry in _noteControllers.entries) entry.key: entry.value.text,
  };

  @override
  void dispose() {
    for (final controller in _noteControllers.values) {
      controller.clear();
      controller.dispose();
    }
    super.dispose();
  }

  @override
  void didUpdateWidget(QuestionCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    final wasInteractive =
        oldWidget.enabled &&
        oldWidget.supported &&
        oldWidget.state == RequestCardState.pending;
    if (!sameJson(oldWidget.request.json, widget.request.json) ||
        widget.state == RequestCardState.expired) {
      selected.clear();
      _clearAllNotes();
      _pageIndex = 0;
    } else {
      if ((wasInteractive && !_interactive) ||
          (oldWidget.allowAnswerNotes && !widget.allowAnswerNotes)) {
        _clearAllNotes();
      }
      if (_pageIndex >= widget.request.questions.length) {
        _pageIndex = widget.request.questions.isEmpty
            ? 0
            : widget.request.questions.length - 1;
      }
    }
  }

  bool get _viewable => widget.viewable ?? widget.supported;

  bool get _interactive =>
      widget.enabled &&
      widget.supported &&
      widget.state == RequestCardState.pending;

  bool get _canSubmitCallback =>
      widget.onSubmitWithNotes != null || widget.onSubmit != null;

  bool _noteTooLongFor(UserQuestion question) {
    if (!widget.allowAnswerNotes || question.multiSelect) return false;
    final option = _selectedPreviewOption(question);
    if (option == null) return false;
    final note = _noteControllers[question.id]?.text ?? '';
    return note.trim().isNotEmpty && !answerNoteWithinLimits(note);
  }

  QuestionOption? _selectedPreviewOption(UserQuestion question) {
    if (question.multiSelect) return null;
    final chosen = selected[question.id];
    if (chosen == null || chosen.length != 1) return null;
    final label = chosen.first;
    final option = question.options.where((o) => o.label == label).firstOrNull;
    if (option == null || option.preview == null || option.preview!.isEmpty) {
      return null;
    }
    return option;
  }

  bool get _answerable =>
      _interactive &&
      _canSubmitCallback &&
      widget.request.questions.every((q) {
        final values = selected[q.id] ?? const <String>{};
        return values.isNotEmpty &&
            values.every(answerWithinLimits) &&
            !_noteTooLongFor(q);
      });

  void _toggle(UserQuestion question, String label) => setState(() {
    final previous = selected[question.id] ?? <String>{};
    if (question.multiSelect) {
      selected[question.id] = previous.contains(label)
          ? ({...previous}..remove(label))
          : {...previous, label};
      return;
    }
    if (previous.contains(label)) {
      selected[question.id] = {};
      _clearNote(question.id);
    } else {
      selected[question.id] = {label};
      _clearNote(question.id);
    }
  });

  void _submit() {
    if (!_answerable) return;
    final answers = {
      for (final q in widget.request.questions) q.id: [...?selected[q.id]],
    };
    final notes = widget.allowAnswerNotes
        ? sanitizeAnswerNotes(widget.request, answers, _rawNotes)
        : null;
    if (widget.onSubmitWithNotes != null) {
      widget.onSubmitWithNotes!(answers, notes);
    } else {
      widget.onSubmit?.call(answers);
    }
    if (widget.request.questions.any((q) => q.isSecret)) {
      setState(() {
        selected.clear();
        _clearAllNotes();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = context.strings, colors = AppColors.of(context);
    final displayState =
        !widget.supported && widget.state == RequestCardState.pending
        ? RequestCardState.readOnly
        : widget.state;
    final questions = widget.request.questions;
    final multiPage = _viewable && questions.length > 1;
    final page = questions.isEmpty
        ? 0
        : _pageIndex.clamp(0, questions.length - 1);
    final activeQuestion = questions.isEmpty ? null : questions[page];
    final lastPage = !multiPage || page >= questions.length - 1;
    final selectedPreview =
        _viewable && _interactive && activeQuestion != null
        ? _selectedPreviewOption(activeQuestion)
        : null;
    final multiSelectPreviews =
        _viewable &&
            _interactive &&
            activeQuestion != null &&
            activeQuestion.multiSelect
        ? [
            for (final option in activeQuestion.options)
              if (option.preview != null &&
                  option.preview!.isNotEmpty &&
                  (selected[activeQuestion.id]?.contains(option.label) ??
                      false))
                option,
          ]
        : const <QuestionOption>[];
    final readOnlyPreviews =
        _viewable && !_interactive && activeQuestion != null
        ? [
            for (final option in activeQuestion.options)
              if (option.preview != null && option.preview!.isNotEmpty) option,
          ]
        : const <QuestionOption>[];
    final activeNoteTooLong =
        activeQuestion != null && _noteTooLongFor(activeQuestion);
    // Observed terminal questions report allowCustom=false even though Claude
    // Code offers a free-text option; render it dimmed alongside options.
    final showCustomRow =
        _viewable &&
        activeQuestion != null &&
        ((activeQuestion.allowCustom &&
                (widget.onCustomAnswer != null || !_interactive)) ||
            (widget.terminalOwned && !widget.supported));
    final showActionRow =
        _viewable &&
        activeQuestion != null &&
        displayState != RequestCardState.checking;
    // Paging a card that cannot be answered only reads it: the buttons stay
    // usable but carry no weight, so they do not look like a submission.
    final highContrast = MediaQuery.highContrastOf(context);
    final pageStyle = OutlinedButton.styleFrom(
      minimumSize: const Size(0, 38),
      padding: const EdgeInsets.symmetric(horizontal: 14),
      foregroundColor: _interactive ? null : colors.textSecondary,
      side: _interactive || highContrast ? null : BorderSide.none,
    );
    return Card(
      shape: widget.terminalOwned
          ? RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(AppRadius.lg),
              side: BorderSide(
                color: highContrast
                    ? colors.waiting.text
                    : colors.waiting.main.withValues(alpha: 0.45),
                width: highContrast ? 1.25 : 1,
              ),
            )
          : null,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            RequestCardHeader(
              state: displayState,
              awaitingLabel: s.awaitingAnswer,
              statusLabel: widget.statusLabel,
              title: widget.title,
              subtitle: widget.subtitle,
              agent: widget.agent,
            ),
            if (widget.explanation case final explanation?)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  explanation,
                  style: AppText.rowSubtitle.copyWith(
                    color: colors.textSecondary,
                  ),
                ),
              ),
            if (widget.risk case final risk?)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: risk,
                ),
              ),
            if (displayState == RequestCardState.expired ||
                displayState == RequestCardState.checking ||
                widget.stateMessage != null)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: RequestCardNotice(
                  state: displayState,
                  message: widget.stateMessage,
                  onCheck: widget.onCheck,
                ),
              ),
            if (activeQuestion != null) ...[
              const SizedBox(height: 10),
              if (multiPage || activeQuestion.isSecret)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      if (multiPage)
                        Container(
                          key: const ValueKey('question-page-indicator'),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 2,
                          ),
                          decoration: ShapeDecoration(
                            color: colors.surface2,
                            shape: const StadiumBorder(),
                          ),
                          child: Text(
                            '${page + 1}/${questions.length}',
                            style: AppText.meta.copyWith(
                              fontWeight: FontWeight.w600,
                              color: colors.textSecondary,
                            ),
                          ),
                        ),
                      if (activeQuestion.isSecret)
                        StatusTag(
                          AppStatus.idle,
                          label: s.secretAnswer,
                          mark: false,
                        ),
                    ],
                  ),
                ),
              _QuestionPromptText(
                header: activeQuestion.header,
                question: activeQuestion.question,
              ),
              if (_viewable && activeQuestion.options.isNotEmpty) ...[
                const SizedBox(height: 10),
                _Options(
                  question: activeQuestion,
                  selected: selected[activeQuestion.id] ?? const {},
                  onToggle: _interactive
                      ? (label) => _toggle(activeQuestion, label)
                      : null,
                ),
              ],
              if (selectedPreview != null) ...[
                const SizedBox(height: 10),
                QuestionPreviewBlock(
                  key: ValueKey(
                    'question-preview-${activeQuestion.id}-${selectedPreview.label}',
                  ),
                  label: selectedPreview.label,
                  preview: selectedPreview.preview!,
                  footer: widget.allowAnswerNotes
                      ? QuestionNoteInput(
                          questionId: activeQuestion.id,
                          questionText: activeQuestion.question,
                          controller: _noteControllerFor(activeQuestion.id),
                          enabled: _interactive,
                          onChanged: (_) => setState(() {}),
                          onSubmitted: (_) {
                            if (multiPage && !lastPage) {
                              if (!activeNoteTooLong) {
                                setState(() => _pageIndex = page + 1);
                              }
                            } else if (_answerable) {
                              _submit();
                            }
                          },
                        )
                      : null,
                ),
                if (activeNoteTooLong)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(
                      s.questionNoteTooLong,
                      key: ValueKey('question-note-error-${activeQuestion.id}'),
                      style: AppText.meta.copyWith(color: colors.failed.text),
                    ),
                  ),
              ],
              for (final option in multiSelectPreviews) ...[
                const SizedBox(height: 10),
                QuestionPreviewBlock(
                  key: ValueKey(
                    'question-preview-${activeQuestion.id}-${option.label}',
                  ),
                  label: option.label,
                  preview: option.preview!,
                ),
              ],
              for (final option in readOnlyPreviews) ...[
                const SizedBox(height: 10),
                QuestionPreviewBlock(
                  key: ValueKey(
                    'question-preview-readonly-${activeQuestion.id}-${option.label}',
                  ),
                  label: option.label,
                  preview: option.preview!,
                  dimmed: true,
                ),
              ],
              if (showCustomRow) ...[
                const SizedBox(height: 10),
                _CustomAnswerRow(
                  label: s.customAnswer,
                  onTap: _interactive
                      ? () {
                          setState(() => _clearNote(activeQuestion.id));
                          widget.onCustomAnswer?.call();
                        }
                      : null,
                ),
              ],
            ],
            if (!_interactive && widget.onDetails != null)
              Align(
                alignment: AlignmentDirectional.centerEnd,
                child: TextButton(
                  onPressed: widget.onDetails,
                  child: Text(s.details),
                ),
              ),
            if (showActionRow) ...[
              const SizedBox(height: 12),
              Row(
                children: [
                  if (multiPage) ...[
                    _PageDots(count: questions.length, active: page),
                    const Spacer(),
                  ] else
                    const Spacer(),
                  if (multiPage && page > 0) ...[
                    OutlinedButton(
                      key: const ValueKey('question-prev-page'),
                      onPressed: () => setState(() => _pageIndex = page - 1),
                      style: pageStyle,
                      child: Text(s.questionPrev),
                    ),
                    const SizedBox(width: 8),
                  ],
                  if (multiPage && !lastPage)
                    OutlinedButton(
                      key: const ValueKey('question-next-page'),
                      onPressed: activeNoteTooLong
                          ? null
                          : () => setState(() => _pageIndex = page + 1),
                      style: pageStyle,
                      child: Text(s.questionNext),
                    )
                  else
                    FilledButton(
                      key: const ValueKey('question-submit'),
                      onPressed: _answerable ? _submit : null,
                      child: Text(s.submit),
                    ),
                ],
              ),
            ],
            if (widget.footer != null) ...[
              const SizedBox(height: 12),
              widget.footer!,
            ],
          ],
        ),
      ),
    );
  }
}

/// Question heading with an optional muted header prefix (`header · question`).
class _QuestionPromptText extends StatelessWidget {
  const _QuestionPromptText({required this.question, this.header});

  final String? header;
  final String question;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final base = AppText.rowTitle.copyWith(
      fontSize: 15,
      height: 1.4,
      color: colors.textPrimary,
    );
    final prefix = header?.trim();
    if (prefix == null || prefix.isEmpty) {
      return Text(question, style: base);
    }
    return Text.rich(
      TextSpan(
        style: base,
        children: [
          TextSpan(
            text: '$prefix · ',
            style: TextStyle(color: colors.textSecondary),
          ),
          TextSpan(text: question),
        ],
      ),
    );
  }
}

/// Read-only questionnaire card for historical `AskUserQuestion` records and
/// observed terminal questions. Mirrors desktop `HistoryQuestionCard`:
/// single-select shows numbered options + check on selected, multi-select
/// shows checkboxes, selected items are softly highlighted, and custom replies
/// or previews appear inline below.
class HistoryQuestionCard extends StatelessWidget {
  const HistoryQuestionCard({
    super.key,
    required this.questionnaire,
    this.attachments,
    this.statusLabel,
    this.footer,
  });

  factory HistoryQuestionCard.fromRequest(
    UserQuestionRequest request, {
    Key? key,
    String status = 'pending',
    String? statusLabel,
    Widget? footer,
  }) => HistoryQuestionCard(
    key: key,
    statusLabel: statusLabel,
    footer: footer,
    questionnaire: ConversationQuestionnaire.fromJson({
      'status': status,
      'questions': [
        for (final q in request.questions)
          {
            'id': q.id,
            'question': q.question,
            if (q.header != null) 'header': q.header,
            'multiSelect': q.multiSelect,
            'options': [
              for (final o in q.options)
                {
                  'label': o.label,
                  if (o.description != null) 'description': o.description,
                  if (o.preview != null) 'preview': o.preview,
                },
            ],
          },
      ],
    }),
  );

  final ConversationQuestionnaire questionnaire;
  final Widget? attachments;
  final String? statusLabel;
  final Widget? footer;

  @override
  Widget build(BuildContext context) {
    final s = context.strings, colors = AppColors.of(context);
    final accent = Theme.of(context).colorScheme.primary;
    final heading = switch (questionnaire.status) {
      'answered' => s.questionAnswered,
      'pending' => s.questionWaiting,
      _ => s.questionKind,
    };
    final imageQuestionId = questionnaire.imageQuestionId;
    final matchedImageQuestion =
        imageQuestionId != null &&
        questionnaire.questions.any((q) => q.id == imageQuestionId);

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(
                  Icons.chat_bubble_outline,
                  size: AppIconSize.tiny,
                  color: colors.textSecondary,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    heading,
                    style: AppText.rowSubtitle.copyWith(
                      fontWeight: FontWeight.w500,
                      color: colors.textSecondary,
                    ),
                  ),
                ),
                if (statusLabel case final label?) ...[
                  const SizedBox(width: 8),
                  StatusTag(AppStatus.idle, label: label),
                ],
              ],
            ),
            for (final (qIndex, question) in questionnaire.questions.indexed) ...[
              SizedBox(height: qIndex == 0 ? 10 : 14),
              _QuestionPromptText(
                header: question.header,
                question: question.question,
              ),
              if (question.options.isNotEmpty) ...[
                const SizedBox(height: 8),
                for (final (optIndex, option) in question.options.indexed)
                  _HistoryOptionRow(
                    index: optIndex,
                    option: option,
                    multiSelect: question.multiSelect,
                    selected:
                        question.answer?.selected.contains(option.label) ??
                        false,
                    accent: accent,
                  ),
              ],
              if (question.answer?.custom case final custom?
                  when custom.isNotEmpty) ...[
                const SizedBox(height: 8),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: colors.surface2,
                    borderRadius: BorderRadius.circular(AppRadius.md),
                  ),
                  child: SelectableText(
                    custom,
                    style: AppText.rowSubtitle.copyWith(
                      color: colors.textPrimary,
                    ),
                  ),
                ),
              ],
              ..._buildHistoryPreviewAndNotes(context, question),
              if (matchedImageQuestion &&
                  imageQuestionId == question.id &&
                  attachments != null) ...[
                const SizedBox(height: 8),
                attachments!,
              ],
            ],
            if (!matchedImageQuestion && attachments != null) ...[
              const SizedBox(height: 8),
              attachments!,
            ],
            if (footer != null) ...[const SizedBox(height: 12), footer!],
          ],
        ),
      ),
    );
  }

  static List<Widget> _buildHistoryPreviewAndNotes(
    BuildContext context,
    QuestionnaireQuestion question,
  ) {
    final previews = _previewsFor(question);
    final rawNotes = question.answer?.notes?.trim();
    final hasNotes = rawNotes != null && rawNotes.isNotEmpty;
    if (previews.isEmpty && !hasNotes) return const [];
    final noteRow = hasNotes ? QuestionHistoryNoteRow(notes: rawNotes) : null;
    if (previews.isNotEmpty) {
      return [
        for (var i = 0; i < previews.length; i++) ...[
          const SizedBox(height: 8),
          QuestionPreviewBlock(
            preview: previews[i],
            footer: i == previews.length - 1 ? noteRow : null,
          ),
        ],
      ];
    }
    return [
      const SizedBox(height: 8),
      QuestionHistoryNoteRow(notes: rawNotes!, standalone: true),
    ];
  }

  static List<String> _previewsFor(QuestionnaireQuestion question) {
    final answer = question.answer;
    if (answer == null) return const [];
    final raw = <String>[
      if (answer.preview != null && answer.preview!.isNotEmpty) answer.preview!,
      if (answer.preview == null || answer.preview!.isEmpty)
        for (final option in question.options)
          if (option.preview != null &&
              option.preview!.isNotEmpty &&
              answer.selected.contains(option.label))
            option.preview!,
    ];
    return raw.toSet().toList();
  }
}

/// Untrusted plain-text preview panel for a question option. Preserves
/// newlines, indentation, and literal code/markup without parsing HTML or
/// rendering Markdown, bounds height with a dedicated scroll controller, and
/// optionally attaches a header label and bottom note slot.
class QuestionPreviewBlock extends StatefulWidget {
  const QuestionPreviewBlock({
    super.key,
    required this.preview,
    this.label,
    this.dimmed = false,
    this.maxHeight = 176,
    this.footer,
  });

  final String preview;
  final String? label;
  final bool dimmed;
  final double maxHeight;
  final Widget? footer;

  @override
  State<QuestionPreviewBlock> createState() => _QuestionPreviewBlockState();
}

class _QuestionPreviewBlockState extends State<QuestionPreviewBlock> {
  final ScrollController _scrollController = ScrollController();

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final label = widget.label?.trim();
    final textColor = widget.dimmed ? colors.textTertiary : colors.textPrimary;
    return Container(
      decoration: BoxDecoration(
        color: colors.surface2,
        borderRadius: BorderRadius.circular(AppRadius.md),
      ),
      foregroundDecoration: BoxDecoration(
        border: Border.all(color: colors.separator),
        borderRadius: BorderRadius.circular(AppRadius.md),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(AppRadius.md),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (label != null && label.isNotEmpty)
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 7,
                ),
                decoration: BoxDecoration(
                  color: colors.surface.withValues(alpha: 0.45),
                  border: Border(bottom: BorderSide(color: colors.separator)),
                ),
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppText.meta.copyWith(
                    fontWeight: FontWeight.w600,
                    color: widget.dimmed
                        ? colors.textTertiary
                        : colors.textSecondary,
                  ),
                ),
              ),
            ConstrainedBox(
              constraints: BoxConstraints(maxHeight: widget.maxHeight),
              child: Scrollbar(
                controller: _scrollController,
                child: SingleChildScrollView(
                  controller: _scrollController,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
                  child: SizedBox(
                    width: double.infinity,
                    child: SelectableText(
                      widget.preview,
                      style: appMono.copyWith(
                        fontSize: 12,
                        height: 1.5,
                        color: textColor,
                      ),
                    ),
                  ),
                ),
              ),
            ),
            if (widget.footer != null) ...[
              Divider(height: 1, thickness: 1, color: colors.separator),
              widget.footer!,
            ],
          ],
        ),
      ),
    );
  }
}

/// Optional inline note row rendered inside the footer of [QuestionPreviewBlock]
/// for an interactive single-choice option with a preview when the host reports
/// `answerNotesVersion: 1`.
class QuestionNoteInput extends StatelessWidget {
  const QuestionNoteInput({
    super.key,
    required this.questionId,
    required this.questionText,
    required this.controller,
    required this.enabled,
    this.onChanged,
    this.onSubmitted,
  });

  final String questionId;
  final String questionText;
  final TextEditingController controller;
  final bool enabled;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;

  @override
  Widget build(BuildContext context) {
    final s = context.strings, colors = AppColors.of(context);
    return Container(
      color: colors.surface,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Text(
            s.questionNote,
            style: AppText.meta.copyWith(
              fontWeight: FontWeight.w600,
              color: colors.textSecondary,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Semantics(
              label: '$questionText · ${s.questionNotePlaceholder}',
              child: TextField(
                key: ValueKey('question-note-$questionId'),
                controller: controller,
                enabled: enabled,
                minLines: 1,
                maxLines: 3,
                style: AppText.rowSubtitle.copyWith(color: colors.textPrimary),
                decoration: InputDecoration(
                  isDense: true,
                  filled: false,
                  border: InputBorder.none,
                  enabledBorder: InputBorder.none,
                  focusedBorder: InputBorder.none,
                  disabledBorder: InputBorder.none,
                  contentPadding: const EdgeInsets.symmetric(vertical: 4),
                  hintText: s.questionNotePlaceholder,
                  hintStyle: AppText.rowSubtitle.copyWith(
                    color: colors.textTertiary,
                  ),
                ),
                textInputAction: TextInputAction.done,
                onChanged: onChanged,
                onSubmitted: onSubmitted,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Read-only note row for [HistoryQuestionCard], rendered either as the footer
/// of a [QuestionPreviewBlock] or as a standalone rounded block.
class QuestionHistoryNoteRow extends StatelessWidget {
  const QuestionHistoryNoteRow({
    super.key,
    required this.notes,
    this.standalone = false,
  });

  final String notes;
  final bool standalone;

  @override
  Widget build(BuildContext context) {
    final s = context.strings, colors = AppColors.of(context);
    final row = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            s.questionNote,
            style: AppText.meta.copyWith(
              fontWeight: FontWeight.w600,
              color: colors.textSecondary,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: SelectableText(
              notes,
              style: AppText.meta.copyWith(
                color: colors.textPrimary,
                height: 1.45,
              ),
            ),
          ),
        ],
      ),
    );
    if (!standalone) {
      return ColoredBox(color: colors.surface, child: row);
    }
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.surface2,
        border: Border.all(color: colors.separator),
        borderRadius: BorderRadius.circular(AppRadius.md),
      ),
      child: row,
    );
  }
}

class _HistoryOptionRow extends StatelessWidget {
  const _HistoryOptionRow({
    required this.index,
    required this.option,
    required this.multiSelect,
    required this.selected,
    required this.accent,
  });

  final int index;
  final QuestionnaireOption option;
  final bool multiSelect;
  final bool selected;
  final Color accent;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    return Container(
      margin: const EdgeInsets.only(bottom: 4),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: selected ? accent.withValues(alpha: 0.10) : Colors.transparent,
        borderRadius: BorderRadius.circular(AppRadius.md),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 1),
            child: multiSelect
                ? Icon(
                    selected
                        ? Icons.check_box
                        : Icons.check_box_outline_blank,
                    size: 18,
                    color: selected ? accent : colors.textTertiary,
                  )
                : Container(
                    width: 20,
                    height: 20,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: colors.surface,
                      border: Border.all(
                        color: selected
                            ? accent.withValues(alpha: 0.45)
                            : colors.separator,
                      ),
                      borderRadius: BorderRadius.circular(AppRadius.sm),
                    ),
                    child: Text(
                      '${index + 1}',
                      style: AppText.meta.copyWith(
                        fontSize: 11,
                        color: selected ? accent : colors.textTertiary,
                      ),
                    ),
                  ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  option.label,
                  style: AppText.rowSubtitle.copyWith(
                    fontWeight: selected ? FontWeight.w500 : FontWeight.w400,
                    color: selected ? accent : colors.textSecondary,
                  ),
                ),
                if (option.description case final desc?
                    when desc.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    desc,
                    style: AppText.meta.copyWith(color: colors.textSecondary),
                  ),
                ],
              ],
            ),
          ),
          if (selected && !multiSelect) ...[
            const SizedBox(width: 8),
            Icon(Icons.check, size: 16, color: accent),
          ],
        ],
      ),
    );
  }
}

/// The options of one question: two columns when they fit, otherwise one.
class _Options extends StatelessWidget {
  const _Options({
    required this.question,
    required this.selected,
    required this.onToggle,
  });
  final UserQuestion question;
  final Set<String> selected;
  final ValueChanged<String>? onToggle;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final twoColumns =
            constraints.maxWidth >= 480 &&
            MediaQuery.textScalerOf(context).scale(15) <= 15 * 1.3;
        final width = twoColumns
            ? (constraints.maxWidth - 8) / 2
            : constraints.maxWidth;
        return Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final option in question.options)
              SizedBox(
                width: width,
                child: ChoiceOption(
                  label: option.label,
                  description: option.description,
                  selected: selected.contains(option.label),
                  multiSelect: question.multiSelect,
                  fill: AppColors.of(context).surface2,
                  onTap: onToggle == null
                      ? null
                      : () => onToggle!(option.label),
                ),
              ),
          ],
        );
      },
    );
  }
}

/// Full-width free-text trigger row matching desktop's dimmed "or type your
/// own" row when locked, or tappable to open the custom answer sheet.
class _CustomAnswerRow extends StatelessWidget {
  const _CustomAnswerRow({required this.label, this.onTap});
  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final enabled = onTap != null;
    final foreground = enabled ? colors.textSecondary : colors.textTertiary;
    return Material(
      key: const ValueKey('question-custom-row'),
      color: enabled ? colors.surface : colors.surface2,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadius.md),
        side: BorderSide(
          color: colors.separator.withValues(alpha: enabled ? 0.9 : 0.6),
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 44),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            child: Row(
              children: [
                Icon(
                  Icons.edit_outlined,
                  size: AppIconSize.tiny,
                  color: foreground,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    label,
                    style: AppText.rowSubtitle.copyWith(color: foreground),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _PageDots extends StatelessWidget {
  const _PageDots({required this.count, required this.active});
  final int count;
  final int active;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final accent = Theme.of(context).colorScheme.primary;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 0; i < count; i++) ...[
          if (i > 0) const SizedBox(width: 5),
          AnimatedContainer(
            duration: const Duration(milliseconds: 150),
            width: i == active ? 18 : 6,
            height: 6,
            decoration: ShapeDecoration(
              color: i == active
                  ? accent
                  : colors.textTertiary.withValues(alpha: 0.45),
              shape: const StadiumBorder(),
            ),
          ),
        ],
      ],
    );
  }
}
