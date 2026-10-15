import 'dart:convert';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/material.dart';

import '../core/strings.dart';
import 'agent_identity.dart';
import 'app_theme.dart';
import 'status_tag.dart';
import 'tokens.dart';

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
    this.onSubmit,
    this.onCustomAnswer,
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

  /// False when the app cannot render this request; the card then explains
  /// that instead of offering options.
  final bool supported;

  /// Receives the chosen option labels by question ID.
  final ValueChanged<Map<String, List<String>>>? onSubmit;
  final VoidCallback? onCustomAnswer;

  @override
  State<QuestionCard> createState() => _QuestionCardState();
}

class _QuestionCardState extends State<QuestionCard> {
  final selected = <String, Set<String>>{};

  @override
  void didUpdateWidget(QuestionCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!sameJson(oldWidget.request.json, widget.request.json)) {
      selected.clear();
    }
  }

  bool get _answerable =>
      widget.enabled &&
      widget.supported &&
      widget.onSubmit != null &&
      widget.request.questions.every((q) {
        final values = selected[q.id] ?? const <String>{};
        return values.isNotEmpty && values.every(answerWithinLimits);
      });

  void _toggle(UserQuestion question, String label) => setState(() {
    final previous = selected[question.id] ?? <String>{};
    selected[question.id] = previous.contains(label)
        ? ({...previous}..remove(label))
        : question.multiSelect
        ? {...previous, label}
        : {label};
  });

  @override
  Widget build(BuildContext context) {
    final s = context.strings, colors = AppColors.of(context);
    final interactive = widget.enabled && widget.supported;
    final custom =
        widget.onCustomAnswer != null &&
        widget.request.questions.any((q) => q.allowCustom);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            LayoutBuilder(
              builder: (context, constraints) => Row(
                children: [
                  if (widget.agent != null) ...[
                    SizedBox.square(
                      dimension: 32,
                      child: Center(
                        child: Semantics(
                          label: agentName(widget.agent),
                          child: AgentMark(agent: widget.agent),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                  ],
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (widget.title != null)
                          Text(
                            widget.title!,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: AppText.rowTitle.copyWith(
                              color: colors.textPrimary,
                            ),
                          ),
                        if (widget.subtitle != null)
                          Padding(
                            padding: const EdgeInsets.only(top: 1),
                            child: Text(
                              widget.subtitle!,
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
                  ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: constraints.maxWidth * .45,
                    ),
                    child: StatusTag(
                      AppStatus.waiting,
                      label: widget.statusLabel ?? s('awaitingAnswer'),
                    ),
                  ),
                ],
              ),
            ),
            for (final question in widget.request.questions) ...[
              const SizedBox(height: 10),
              Text(
                question.question,
                style: AppText.rowTitle.copyWith(
                  fontSize: 16,
                  color: colors.textPrimary,
                ),
              ),
              if (widget.supported && question.options.isNotEmpty) ...[
                const SizedBox(height: 10),
                _Options(
                  question: question,
                  selected: selected[question.id] ?? const {},
                  onToggle: interactive
                      ? (label) => _toggle(question, label)
                      : null,
                ),
              ],
            ],
            const SizedBox(height: 10),
            if (!widget.supported)
              Text(
                s('unsupported'),
                style: AppText.rowSubtitle.copyWith(
                  color: colors.textSecondary,
                ),
              )
            else
              // Side by side when they fit; otherwise stacked at the end.
              OverflowBar(
                alignment: MainAxisAlignment.spaceBetween,
                overflowSpacing: 8,
                overflowAlignment: OverflowBarAlignment.end,
                children: [
                  if (custom)
                    TextButton.icon(
                      onPressed: interactive ? widget.onCustomAnswer : null,
                      style: TextButton.styleFrom(
                        foregroundColor: colors.textSecondary,
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                      ),
                      icon: const Icon(
                        Icons.edit_outlined,
                        size: AppIconSize.tiny,
                      ),
                      label: Text(s('customAnswer')),
                    ),
                  FilledButton(
                    onPressed: _answerable
                        ? () => widget.onSubmit!({
                            for (final q in widget.request.questions)
                              q.id: [...?selected[q.id]],
                          })
                        : null,
                    child: Text(s('submit')),
                  ),
                ],
              ),
          ],
        ),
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
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final twoColumns =
          constraints.maxWidth >= 300 &&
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
              child: _OptionTile(
                label: option.label,
                description: option.description,
                selected: selected.contains(option.label),
                multiSelect: question.multiSelect,
                onTap: onToggle == null ? null : () => onToggle!(option.label),
              ),
            ),
        ],
      );
    },
  );
}

class _OptionTile extends StatelessWidget {
  const _OptionTile({
    required this.label,
    required this.description,
    required this.selected,
    required this.multiSelect,
    required this.onTap,
  });
  final String label;
  final String? description;
  final bool selected, multiSelect;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(AppRadius.md),
      side: selected
          ? BorderSide(color: colors.textPrimary, width: 1.5)
          : BorderSide.none,
    );
    return Semantics(
      button: true,
      checked: selected,
      inMutuallyExclusiveGroup: !multiSelect,
      enabled: onTap != null,
      label: description == null ? label : '$label, $description',
      excludeSemantics: true,
      onTap: onTap,
      child: Opacity(
        opacity: onTap == null ? .48 : 1,
        child: Material(
          color: colors.surface2,
          shape: shape,
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 48),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
                child: Row(
                  children: [
                    Icon(
                      multiSelect
                          ? selected
                                ? Icons.check_box
                                : Icons.check_box_outline_blank
                          : selected
                          ? Icons.radio_button_checked
                          : Icons.radio_button_unchecked,
                      size: AppIconSize.small,
                      color: selected
                          ? colors.textPrimary
                          : colors.textTertiary,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            label,
                            style: AppText.rowTitle.copyWith(
                              fontWeight: selected
                                  ? FontWeight.w600
                                  : FontWeight.w400,
                              color: colors.textPrimary,
                            ),
                          ),
                          if (description != null)
                            Text(
                              description!,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: AppText.meta.copyWith(
                                color: colors.textSecondary,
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
      ),
    );
  }
}
