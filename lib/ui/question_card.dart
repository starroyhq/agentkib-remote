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

final _recommendedOptionSuffix = RegExp(
  r'\s*(?:\((?:推荐|推薦|推奨|Recommended)\)|（(?:推荐|推薦|推奨)）)$',
);

/// Pure display-layer splitter for recognized trailing recommended markers.
/// Callers always submit the original [label] untouched to the host.
({String label, bool recommended}) splitRecommendedOptionLabel(String label) {
  final match = _recommendedOptionSuffix.firstMatch(label);
  if (match != null && match.start > 0) {
    return (label: label.substring(0, match.start), recommended: true);
  }
  return (label: label, recommended: false);
}

/// An agent's question with its options inline in a single-column grouped
/// container. The selection stays on the card until [onSubmit]; free text goes
/// through [onCustomAnswer], which opens the full answer sheet. A new [request]
/// or terminal invalidation clears the selection; [RequestCardState.notDelivered]
/// preserves selection so the user can retry immediately.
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
    this.onSelectionChanged,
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

  /// Called when the user changes an option or edits a note (e.g. to clear a
  /// stale [RequestCardState.notDelivered] indicator).
  final VoidCallback? onSelectionChanged;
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

  static bool _isInteractiveState(RequestCardState state) =>
      state == RequestCardState.pending ||
      state == RequestCardState.notDelivered;

  static bool _isInvalidatedState(RequestCardState state) =>
      state == RequestCardState.expired ||
      state == RequestCardState.handledElsewhere;

  @override
  void didUpdateWidget(QuestionCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    final wasInteractive =
        oldWidget.enabled &&
        oldWidget.supported &&
        _isInteractiveState(oldWidget.state);
    if (!sameJson(oldWidget.request.json, widget.request.json) ||
        _isInvalidatedState(widget.state)) {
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
      widget.enabled && widget.supported && _isInteractiveState(widget.state);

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

  void _toggle(UserQuestion question, String label) {
    setState(() {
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
    widget.onSelectionChanged?.call();
  }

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
    final dark = Theme.of(context).brightness == Brightness.dark;
    final highContrast = MediaQuery.highContrastOf(context);
    final displayState =
        !widget.supported && _isInteractiveState(widget.state)
        ? RequestCardState.readOnly
        : widget.state;
    final invalidated = _isInvalidatedState(displayState);
    final questions = widget.request.questions;
    final multiPage = _viewable && questions.length > 1;
    final page = questions.isEmpty
        ? 0
        : _pageIndex.clamp(0, questions.length - 1);
    final activeQuestion = questions.isEmpty ? null : questions[page];
    final lastPage = !multiPage || page >= questions.length - 1;
    final hasHeaderTabs =
        multiPage && questions.any((q) => (q.header?.trim() ?? '').isNotEmpty);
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
    final showHeader =
        widget.title != null ||
        widget.subtitle != null ||
        widget.agent != null ||
        widget.statusLabel != null ||
        displayState != RequestCardState.pending;
    // Paging a card that cannot be answered only reads it: the buttons stay
    // usable but carry no weight, so they do not look like a submission.
    final pageStyle = OutlinedButton.styleFrom(
      minimumSize: const Size(0, 40),
      padding: const EdgeInsets.symmetric(horizontal: 14),
      foregroundColor: _interactive ? null : colors.textSecondary,
      side: _interactive || highContrast ? null : BorderSide.none,
    );

    final Widget? questionBody = activeQuestion == null
        ? null
        : Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (hasHeaderTabs)
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Row(
                    children: [
                      Expanded(
                        child: SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              for (final (index, q) in questions.indexed) ...[
                                if (index > 0) const SizedBox(width: 4),
                                _QuestionTabChip(
                                  key: ValueKey('question-tab-$index'),
                                  label: (q.header?.trim().isNotEmpty ?? false)
                                      ? q.header!.trim()
                                      : '${index + 1}',
                                  active: index == page,
                                  answered:
                                      (selected[q.id]?.isNotEmpty ?? false),
                                  onTap: invalidated
                                      ? null
                                      : () =>
                                            setState(() => _pageIndex = index),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      _QuestionProgressLabel(
                        page: page,
                        total: questions.length,
                        multiSelect: activeQuestion.multiSelect,
                      ),
                    ],
                  ),
                )
              else if (multiPage ||
                  activeQuestion.isSecret ||
                  activeQuestion.multiSelect)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Row(
                    children: [
                      Expanded(
                        child: Wrap(
                          spacing: 8,
                          runSpacing: 6,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            if (activeQuestion.isSecret)
                              StatusTag(
                                AppStatus.idle,
                                label: s.secretAnswer,
                                mark: false,
                              ),
                            if (!multiPage && activeQuestion.multiSelect)
                              Text(
                                s.questionMultiSelectTag,
                                style: AppText.meta.copyWith(
                                  fontWeight: FontWeight.w500,
                                  color: colors.textSecondary,
                                ),
                              ),
                          ],
                        ),
                      ),
                      if (multiPage)
                        _QuestionProgressLabel(
                          page: page,
                          total: questions.length,
                          multiSelect: activeQuestion.multiSelect,
                        ),
                    ],
                  ),
                ),
              if (hasHeaderTabs && activeQuestion.isSecret)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: StatusTag(
                      AppStatus.idle,
                      label: s.secretAnswer,
                      mark: false,
                    ),
                  ),
                ),
              _QuestionPromptText(
                header: hasHeaderTabs ? null : activeQuestion.header,
                question: activeQuestion.question,
              ),
              if (_viewable &&
                  (activeQuestion.options.isNotEmpty || showCustomRow)) ...[
                const SizedBox(height: 12),
                _SingleColumnOptionsGroup(
                  question: activeQuestion,
                  selected: selected[activeQuestion.id] ?? const {},
                  enabled: _interactive,
                  onToggle: _interactive
                      ? (label) => _toggle(activeQuestion, label)
                      : null,
                  showCustomRow: showCustomRow,
                  customLabel: s.customAnswer,
                  onCustomTap: _interactive
                      ? () {
                          setState(() => _clearNote(activeQuestion.id));
                          widget.onCustomAnswer?.call();
                        }
                      : null,
                ),
              ],
              if (selectedPreview != null) ...[
                const SizedBox(height: 10),
                QuestionPreviewBlock(
                  key: ValueKey(
                    'question-preview-${activeQuestion.id}-${selectedPreview.label}',
                  ),
                  label: splitRecommendedOptionLabel(
                    selectedPreview.label,
                  ).label,
                  preview: selectedPreview.preview!,
                  footer: widget.allowAnswerNotes
                      ? QuestionNoteInput(
                          questionId: activeQuestion.id,
                          questionText: activeQuestion.question,
                          controller: _noteControllerFor(activeQuestion.id),
                          enabled: _interactive,
                          onChanged: (_) {
                            setState(() {});
                            widget.onSelectionChanged?.call();
                          },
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
                  label: splitRecommendedOptionLabel(option.label).label,
                  preview: option.preview!,
                ),
              ],
              for (final option in readOnlyPreviews) ...[
                const SizedBox(height: 10),
                QuestionPreviewBlock(
                  key: ValueKey(
                    'question-preview-readonly-${activeQuestion.id}-${option.label}',
                  ),
                  label: splitRecommendedOptionLabel(option.label).label,
                  preview: option.preview!,
                  dimmed: true,
                ),
              ],
              if (showActionRow) ...[
                const SizedBox(height: 12),
                Row(
                  children: [
                    if (multiPage && page > 0) ...[
                      OutlinedButton(
                        key: const ValueKey('question-prev-page'),
                        onPressed: invalidated
                            ? null
                            : () => setState(() => _pageIndex = page - 1),
                        style: pageStyle,
                        child: Text(s.questionPrev),
                      ),
                    ],
                    const Spacer(),
                    if (displayState == RequestCardState.notDelivered) ...[
                      Row(
                        key: const ValueKey('question-not-delivered'),
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.error_outline,
                            size: 15,
                            color: colors.failed.text,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            s.questionSendFailed,
                            style: AppText.meta.copyWith(
                              fontWeight: FontWeight.w600,
                              color: colors.failed.text,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(width: 10),
                    ],
                    if (multiPage && !lastPage)
                      _interactive
                          ? FilledButton(
                              key: const ValueKey('question-next-page'),
                              onPressed: activeNoteTooLong
                                  ? null
                                  : () => setState(() => _pageIndex = page + 1),
                              style: FilledButton.styleFrom(
                                minimumSize: const Size(0, 44),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 20,
                                ),
                              ),
                              child: Text(s.questionNext),
                            )
                          : OutlinedButton(
                              key: const ValueKey('question-next-page'),
                              onPressed: invalidated || activeNoteTooLong
                                  ? null
                                  : () => setState(() => _pageIndex = page + 1),
                              style: pageStyle,
                              child: Text(s.questionNext),
                            )
                    else
                      FilledButton(
                        key: const ValueKey('question-submit'),
                        onPressed: _answerable ? _submit : null,
                        style: FilledButton.styleFrom(
                          minimumSize: const Size(0, 44),
                          padding: const EdgeInsets.symmetric(horizontal: 20),
                        ),
                        child: Text(s.submit),
                      ),
                  ],
                ),
              ],
            ],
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
            if (showHeader)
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
                padding: EdgeInsets.only(top: showHeader ? 8 : 0),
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
            if (displayState == RequestCardState.checking ||
                widget.stateMessage != null)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: RequestCardNotice(
                  state: displayState,
                  message: widget.stateMessage,
                  onCheck: widget.onCheck,
                ),
              ),
            if (questionBody != null) ...[
              if (showHeader ||
                  widget.explanation != null ||
                  widget.risk != null ||
                  displayState == RequestCardState.checking ||
                  widget.stateMessage != null)
                const SizedBox(height: 10),
              if (invalidated)
                Opacity(
                  key: const ValueKey('question-disabled-body'),
                  opacity: dark ? 0.32 : 0.36,
                  child: IgnorePointer(child: questionBody),
                )
              else
                questionBody,
            ],
            if (!_interactive && widget.onDetails != null)
              Align(
                alignment: AlignmentDirectional.centerEnd,
                child: TextButton(
                  onPressed: widget.onDetails,
                  child: Text(s.details),
                ),
              ),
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

class _QuestionTabChip extends StatelessWidget {
  const _QuestionTabChip({
    super.key,
    required this.label,
    required this.active,
    required this.answered,
    this.onTap,
  });

  final String label;
  final bool active;
  final bool answered;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    return Material(
      color: active ? colors.surface2 : Colors.transparent,
      borderRadius: BorderRadius.circular(AppRadius.sm),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (answered) ...[
                Icon(Icons.check, size: 12, color: colors.completed.main),
                const SizedBox(width: 4),
              ],
              Text(
                label,
                style: AppText.meta.copyWith(
                  fontSize: 12.5,
                  fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                  color: active ? colors.textPrimary : colors.textSecondary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _QuestionProgressLabel extends StatelessWidget {
  const _QuestionProgressLabel({
    required this.page,
    required this.total,
    required this.multiSelect,
  });

  final int page;
  final int total;
  final bool multiSelect;

  @override
  Widget build(BuildContext context) {
    final s = context.strings, colors = AppColors.of(context);
    final counter = '${page + 1}/$total';
    final style = AppText.meta.copyWith(
      fontWeight: FontWeight.w500,
      color: colors.textSecondary,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    return Row(
      key: const ValueKey('question-page-indicator'),
      mainAxisSize: MainAxisSize.min,
      children: [
        if (multiSelect) ...[
          Text(s.questionMultiSelectTag, style: style),
          Text(' · ', style: style.copyWith(color: colors.textTertiary)),
        ],
        Text(counter, style: style),
      ],
    );
  }
}

/// Question heading with an optional quiet eyebrow header above the question.
class _QuestionPromptText extends StatelessWidget {
  const _QuestionPromptText({required this.question, this.header});

  final String? header;
  final String question;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final prefix = header?.trim();
    final questionWidget = Text(
      question,
      style: AppText.rowTitle.copyWith(
        fontSize: 15.5,
        height: 1.42,
        fontWeight: FontWeight.w600,
        color: colors.textPrimary,
      ),
    );
    if (prefix == null || prefix.isEmpty) {
      return questionWidget;
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          prefix,
          style: AppText.meta.copyWith(
            fontSize: 12,
            fontWeight: FontWeight.w500,
            color: colors.textSecondary,
          ),
        ),
        const SizedBox(height: 4),
        questionWidget,
      ],
    );
  }
}

/// Compact single-line summary card for historical `AskUserQuestion` records
/// (collapsed by default per D18; tapping toggles full single-layer details).
class HistoryQuestionCard extends StatefulWidget {
  const HistoryQuestionCard({
    super.key,
    required this.questionnaire,
    this.attachments,
    this.statusLabel,
    this.footer,
    this.initiallyExpanded = false,
  });

  factory HistoryQuestionCard.fromRequest(
    UserQuestionRequest request, {
    Key? key,
    String status = 'pending',
    String? statusLabel,
    Widget? footer,
    bool initiallyExpanded = false,
  }) => HistoryQuestionCard(
    key: key,
    statusLabel: statusLabel,
    footer: footer,
    initiallyExpanded: initiallyExpanded,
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
  final bool initiallyExpanded;

  @override
  State<HistoryQuestionCard> createState() => _HistoryQuestionCardState();
}

class _HistoryQuestionCardState extends State<HistoryQuestionCard> {
  late bool _expanded = widget.initiallyExpanded;

  static String _listSeparator(Locale locale) =>
      locale.languageCode == 'zh' || locale.languageCode == 'ja' ? '、' : ', ';

  static String _answerSummary(
    QuestionnaireQuestion question,
    Locale locale,
  ) {
    final answer = question.answer;
    if (answer == null) return '';
    final sep = _listSeparator(locale);
    final parts = <String>[
      for (final item in answer.selected)
        splitRecommendedOptionLabel(item).label,
    ];
    final custom = answer.custom?.trim();
    if (custom != null && custom.isNotEmpty) {
      parts.add(parts.isEmpty ? custom : '“$custom”');
    }
    return parts.join(sep);
  }

  @override
  Widget build(BuildContext context) {
    final s = context.strings, colors = AppColors.of(context);
    final locale = Localizations.localeOf(context);
    final questionnaire = widget.questionnaire;
    final answered = questionnaire.status == 'answered';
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
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            button: true,
            expanded: _expanded,
            child: InkWell(
              key: const ValueKey('history-question-toggle'),
              onTap: () => setState(() => _expanded = !_expanded),
              child: Padding(
                padding: EdgeInsets.fromLTRB(
                  14,
                  12,
                  12,
                  _expanded ? 12 : 12,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Icon(
                          answered ? Icons.check : Icons.chat_bubble_outline,
                          size: 16,
                          color: answered
                              ? colors.completed.main
                              : colors.textSecondary,
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            heading,
                            style: AppText.rowSubtitle.copyWith(
                              fontSize: 13,
                              fontWeight: FontWeight.w500,
                              color: colors.textSecondary,
                            ),
                          ),
                        ),
                        if (widget.statusLabel case final label?) ...[
                          const SizedBox(width: 8),
                          StatusTag(AppStatus.idle, label: label),
                        ],
                        const SizedBox(width: 6),
                        Icon(
                          _expanded
                              ? Icons.expand_more
                              : Icons.chevron_right,
                          size: 18,
                          color: colors.textTertiary,
                        ),
                      ],
                    ),
                    if (!_expanded && questionnaire.questions.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Padding(
                        padding: const EdgeInsetsDirectional.only(start: 22),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            for (final (qIndex, question)
                                in questionnaire.questions.indexed) ...[
                              if (qIndex > 0) const SizedBox(height: 5),
                              _CollapsedSummaryRow(
                                label:
                                    (question.header?.trim().isNotEmpty ??
                                        false)
                                    ? question.header!.trim()
                                    : question.question,
                                answer: _answerSummary(question, locale),
                                note: question.answer?.notes?.trim(),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
          if (_expanded) ...[
            Divider(height: 1, thickness: 1, color: colors.separator),
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final (qIndex, question)
                      in questionnaire.questions.indexed) ...[
                    if (qIndex > 0) const SizedBox(height: 16),
                    _QuestionPromptText(
                      header: question.header,
                      question: question.question,
                    ),
                    if (question.options.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      _HistoryOptionsGroup(question: question),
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
                        widget.attachments != null) ...[
                      const SizedBox(height: 8),
                      widget.attachments!,
                    ],
                  ],
                  if (!matchedImageQuestion && widget.attachments != null) ...[
                    const SizedBox(height: 8),
                    widget.attachments!,
                  ],
                  if (widget.footer != null) ...[
                    const SizedBox(height: 12),
                    widget.footer!,
                  ],
                ],
              ),
            ),
          ] else if (widget.footer != null) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
              child: widget.footer!,
            ),
          ],
        ],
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

class _CollapsedSummaryRow extends StatelessWidget {
  const _CollapsedSummaryRow({
    required this.label,
    required this.answer,
    this.note,
  });

  final String label;
  final String answer;
  final String? note;

  @override
  Widget build(BuildContext context) {
    final s = context.strings, colors = AppColors.of(context);
    final hasNote = note != null && note!.isNotEmpty;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.baseline,
      textBaseline: TextBaseline.alphabetic,
      children: [
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 112),
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AppText.rowSubtitle.copyWith(
              fontSize: 13,
              color: colors.textSecondary,
            ),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Text.rich(
            TextSpan(
              children: [
                TextSpan(
                  text: answer,
                  style: AppText.rowSubtitle.copyWith(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                    color: colors.textPrimary,
                  ),
                ),
                if (hasNote)
                  TextSpan(
                    text: ' · ${s.questionNote}：$note',
                    style: AppText.meta.copyWith(
                      fontSize: 12.5,
                      color: colors.textSecondary,
                    ),
                  ),
              ],
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ],
    );
  }
}

/// Expanded read-only options inside one unified grouped container with
/// single-layer subtle emphasis on selected items.
class _HistoryOptionsGroup extends StatelessWidget {
  const _HistoryOptionsGroup({required this.question});

  final QuestionnaireQuestion question;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    final selectedBg = colors.textPrimary.withValues(alpha: dark ? 0.08 : 0.045);
    return Container(
      decoration: BoxDecoration(
        color: colors.surface2,
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: colors.separator.withValues(alpha: 0.7)),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final (index, option) in question.options.indexed) ...[
            if (index > 0)
              Divider(height: 1, thickness: 1, color: colors.separator),
            _HistoryOptionRow(
              option: option,
              selected:
                  question.answer?.selected.contains(option.label) ?? false,
              selectedBackground: selectedBg,
            ),
          ],
        ],
      ),
    );
  }
}

class _HistoryOptionRow extends StatelessWidget {
  const _HistoryOptionRow({
    required this.option,
    required this.selected,
    required this.selectedBackground,
  });

  final QuestionnaireOption option;
  final bool selected;
  final Color selectedBackground;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final display = splitRecommendedOptionLabel(option.label);
    return Container(
      color: selected ? selectedBackground : Colors.transparent,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 18,
            child: selected
                ? Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Icon(
                      Icons.check,
                      size: 15,
                      color: colors.textPrimary,
                    ),
                  )
                : null,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  display.label,
                  style: AppText.rowSubtitle.copyWith(
                    fontSize: 14,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                    color: selected ? colors.textPrimary : colors.textSecondary,
                  ),
                ),
                if (option.description case final desc?
                    when desc.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    desc,
                    style: AppText.meta.copyWith(
                      fontSize: 12.5,
                      height: 1.4,
                      color: selected
                          ? colors.textSecondary
                          : colors.textTertiary,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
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

/// Single-column `surface2` hairline-grouped container holding all preset
/// options plus the trailing custom-answer row (D18 §4.2).
class _SingleColumnOptionsGroup extends StatelessWidget {
  const _SingleColumnOptionsGroup({
    required this.question,
    required this.selected,
    required this.enabled,
    required this.onToggle,
    required this.showCustomRow,
    required this.customLabel,
    required this.onCustomTap,
  });

  final UserQuestion question;
  final Set<String> selected;
  final bool enabled;
  final ValueChanged<String>? onToggle;
  final bool showCustomRow;
  final String customLabel;
  final VoidCallback? onCustomTap;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final highContrast = MediaQuery.highContrastOf(context);
    return Material(
      key: const ValueKey('question-options-group'),
      color: colors.surface2,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadius.md),
        side: BorderSide(
          color: colors.separator.withValues(alpha: highContrast ? 1.0 : 0.65),
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final (index, option) in question.options.indexed) ...[
            if (index > 0)
              Divider(height: 1, thickness: 1, color: colors.separator),
            _GroupedOptionRow(
              key: ValueKey('question-option-${question.id}-$index'),
              option: option,
              selected: selected.contains(option.label),
              multiSelect: question.multiSelect,
              enabled: enabled,
              onTap: onToggle == null ? null : () => onToggle!(option.label),
            ),
          ],
          if (showCustomRow) ...[
            if (question.options.isNotEmpty)
              Divider(height: 1, thickness: 1, color: colors.separator),
            _GroupedCustomAnswerRow(
              label: customLabel,
              onTap: onCustomTap,
            ),
          ],
        ],
      ),
    );
  }
}

class _GroupedOptionRow extends StatelessWidget {
  const _GroupedOptionRow({
    super.key,
    required this.option,
    required this.selected,
    required this.multiSelect,
    required this.enabled,
    required this.onTap,
  });

  final QuestionOption option;
  final bool selected;
  final bool multiSelect;
  final bool enabled;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final s = context.strings, colors = AppColors.of(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    final display = splitRecommendedOptionLabel(option.label);
    final foreground = enabled ? colors.textPrimary : colors.textTertiary;
    final selectedWash = colors.textPrimary.withValues(
      alpha: dark ? 0.08 : 0.04,
    );
    return Semantics(
      button: true,
      checked: selected,
      inMutuallyExclusiveGroup: !multiSelect,
      enabled: enabled,
      label: option.description == null
          ? display.label
          : '${display.label}, ${option.description}',
      excludeSemantics: true,
      onTap: onTap,
      child: Material(
        color: selected ? selectedWash : Colors.transparent,
        child: InkWell(
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 1),
                    child: multiSelect
                        ? AppCheckMark(checked: selected, enabled: enabled)
                        : _SingleChoiceMark(
                            selected: selected,
                            enabled: enabled,
                          ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Wrap(
                          spacing: 6,
                          runSpacing: 4,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Text(
                              display.label,
                              style: AppText.rowTitle.copyWith(
                                fontSize: 15,
                                height: 1.38,
                                fontWeight: selected
                                    ? FontWeight.w600
                                    : FontWeight.w500,
                                color: foreground,
                              ),
                            ),
                            if (display.recommended)
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  color: colors.running.soft,
                                  borderRadius: BorderRadius.circular(
                                    AppRadius.sm,
                                  ),
                                ),
                                child: Text(
                                  s.questionRecommended,
                                  style: AppText.meta.copyWith(
                                    fontSize: 11,
                                    height: 1.1,
                                    fontWeight: FontWeight.w600,
                                    color: colors.running.text,
                                  ),
                                ),
                              ),
                          ],
                        ),
                        if (option.description case final desc?
                            when desc.isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.only(top: 2),
                            child: Text(
                              desc,
                              style: AppText.rowSubtitle.copyWith(
                                fontSize: 13,
                                height: 1.4,
                                color: enabled
                                    ? colors.textSecondary
                                    : colors.textTertiary,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Monochrome solid circle with centered checkmark when [selected] (D18 Frame 07).
class _SingleChoiceMark extends StatelessWidget {
  const _SingleChoiceMark({required this.selected, this.enabled = true});

  final bool selected;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    return Container(
      width: 22,
      height: 22,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: selected ? (enabled ? colors.prominent : colors.surface2) : null,
        border: selected && enabled
            ? null
            : Border.all(color: colors.textTertiary, width: 1.5),
      ),
      child: selected
          ? Icon(
              Icons.check,
              size: 14,
              color: enabled ? colors.onProminent : colors.textTertiary,
            )
          : null,
    );
  }
}

/// Trailing free-text row embedded at the bottom of [_SingleColumnOptionsGroup].
class _GroupedCustomAnswerRow extends StatelessWidget {
  const _GroupedCustomAnswerRow({required this.label, this.onTap});

  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final enabled = onTap != null;
    final foreground = enabled ? colors.textSecondary : colors.textTertiary;
    return Material(
      key: const ValueKey('question-custom-row'),
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
            child: Row(
              children: [
                SizedBox(
                  width: 22,
                  child: Icon(
                    Icons.edit_outlined,
                    size: 17,
                    color: foreground,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    label,
                    style: AppText.rowSubtitle.copyWith(
                      fontSize: 15,
                      color: foreground,
                    ),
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
