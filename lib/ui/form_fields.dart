import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/strings.dart';
import 'app_theme.dart';
import 'tokens.dart';

/// A labelled text field of a form page or sheet: the label above a filled
/// field, then an error and a short explanation below it. [fieldKey] goes on
/// the inner [TextFormField], so tests and autofill reach the field itself.
///
/// The field validates with its [Form] like a [TextFormField] and clears its
/// error as soon as the text changes. [errorText] shows an error decided
/// elsewhere, such as a server response, and wins over the validator's.
///
/// A [secret] field obscures its text behind an eye button. It hides the text
/// again whenever it is emptied, so wiping a form's secrets also re-obscures
/// them. Other fields show a clear button while they hold text.
class AppTextField extends StatefulWidget {
  const AppTextField({
    super.key,
    required this.controller,
    this.label,
    this.semanticLabel,
    this.fieldKey,
    this.hint,
    this.helper,
    this.errorText,
    this.validator,
    this.enabled = true,
    this.secret = false,
    this.mono = false,
    this.clearable = true,
    this.autocorrect = false,
    this.maxLength,
    this.minLines,
    this.maxLines = 1,
    this.keyboardType,
    this.textInputAction = TextInputAction.next,
    this.autofillHints,
    this.inputFormatters,
    this.autofocus = false,
    this.trailingIcon,
    this.onChanged,
    this.onSubmitted,
  });

  final TextEditingController controller;

  /// Shown above the field and read with it. Pass [semanticLabel] instead when
  /// something else on screen names the field, such as a segmented control.
  final String? label;
  final String? semanticLabel;
  final Key? fieldKey;

  /// Placeholder inside the empty field.
  final String? hint;

  /// A short explanation below the field. It stays below the error, unless it
  /// says the same thing.
  final String? helper;
  final String? errorText;
  final FormFieldValidator<String>? validator;
  final bool enabled, secret, mono, clearable;

  /// Offers spelling help for prose, such as a message. Off for names,
  /// codes and secrets.
  final bool autocorrect;
  final int? maxLength, minLines;
  final int? maxLines;
  final TextInputType? keyboardType;
  final TextInputAction textInputAction;
  final Iterable<String>? autofillHints;
  final List<TextInputFormatter>? inputFormatters;
  final bool autofocus;

  /// A decorative icon at the trailing edge when the field has no button.
  final IconData? trailingIcon;
  final ValueChanged<String>? onChanged, onSubmitted;

  @override
  State<AppTextField> createState() => _AppTextFieldState();
}

class _AppTextFieldState extends State<AppTextField> {
  bool _visible = false;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_changed);
  }

  @override
  void didUpdateWidget(covariant AppTextField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_changed);
      widget.controller.addListener(_changed);
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (!mounted) return;
    setState(() {
      if (widget.controller.text.isEmpty) _visible = false;
    });
  }

  @override
  Widget build(BuildContext context) => FormField<String>(
    validator: widget.validator == null
        ? null
        : (_) => widget.validator!(widget.controller.text),
    builder: (state) {
      final s = context.strings, colors = AppColors.of(context);
      final error = widget.errorText ?? state.errorText;
      final text = widget.controller.text;
      Widget? suffix;
      if (widget.secret) {
        suffix = IconButton(
          tooltip: _visible ? s.hidePassword : s.showPassword,
          onPressed: widget.enabled
              ? () => setState(() => _visible = !_visible)
              : null,
          icon: Icon(
            _visible
                ? Icons.visibility_outlined
                : Icons.visibility_off_outlined,
            size: AppIconSize.small,
          ),
        );
      } else if (widget.clearable && text.isNotEmpty && widget.enabled) {
        suffix = IconButton(
          tooltip: s.clear,
          onPressed: () {
            widget.controller.clear();
            if (state.hasError) state.reset();
            widget.onChanged?.call('');
          },
          icon: const Icon(Icons.highlight_off, size: AppIconSize.small),
        );
      } else if (widget.trailingIcon != null) {
        suffix = ExcludeSemantics(
          child: Icon(widget.trailingIcon, size: AppIconSize.small),
        );
      }
      OutlineInputBorder border([Color? color]) => OutlineInputBorder(
        borderRadius: BorderRadius.circular(AppRadius.md),
        borderSide: color == null
            ? BorderSide.none
            : BorderSide(color: color, width: 1.5),
      );
      final outline = border(error == null ? null : colors.failed.main);
      final style = TextStyle(fontSize: 17, color: colors.textPrimary);
      final field = Semantics(
        label: widget.label ?? widget.semanticLabel,
        child: TextFormField(
          key: widget.fieldKey,
          controller: widget.controller,
          enabled: widget.enabled,
          autofocus: widget.autofocus,
          obscureText: widget.secret && !_visible,
          autocorrect: widget.autocorrect,
          enableSuggestions: widget.autocorrect,
          smartDashesType: widget.autocorrect ? null : SmartDashesType.disabled,
          smartQuotesType: widget.autocorrect ? null : SmartQuotesType.disabled,
          keyboardType:
              widget.keyboardType ??
              (widget.secret
                  ? TextInputType.visiblePassword
                  : widget.maxLines == 1
                  ? TextInputType.text
                  : TextInputType.multiline),
          textInputAction: widget.textInputAction,
          autofillHints: widget.autofillHints,
          inputFormatters: widget.inputFormatters,
          maxLength: widget.maxLength,
          minLines: widget.minLines,
          maxLines: widget.secret ? 1 : widget.maxLines,
          style: widget.mono ? appMono.merge(style) : style,
          onChanged: (value) {
            if (state.hasError) state.reset();
            widget.onChanged?.call(value);
          },
          onFieldSubmitted: widget.onSubmitted,
          decoration: InputDecoration(
            hintText: widget.hint,
            hintStyle: TextStyle(fontSize: 17, color: colors.textTertiary),
            counterText: '',
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 16,
              vertical: 14,
            ),
            border: outline,
            enabledBorder: outline,
            focusedBorder: outline,
            disabledBorder: border(),
            suffixIcon: suffix,
            suffixIconColor: colors.textSecondary,
          ),
        ),
      );
      return Padding(
        padding: const EdgeInsets.only(bottom: 18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (widget.label != null) ...[
              ExcludeSemantics(child: FieldLabel(widget.label!)),
              const SizedBox(height: 8),
            ],
            field,
            if (error != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: FieldMessage(error, error: true),
              ),
            if (widget.helper != null && widget.helper != error)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: FieldMessage(widget.helper!),
              ),
          ],
        ),
      );
    },
  );
}

/// The label above a form field or a group of options.
class FieldLabel extends StatelessWidget {
  const FieldLabel(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) => Text(
    text,
    style: AppText.rowSubtitle.copyWith(
      fontWeight: FontWeight.w600,
      color: AppColors.of(context).textSecondary,
    ),
  );
}

/// The line below a field: a quiet explanation, or an [error] with a red
/// mark that screen readers announce when it appears.
class FieldMessage extends StatelessWidget {
  const FieldMessage(this.text, {super.key, this.error = false});
  final String text;
  final bool error;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    if (!error) {
      return Text(
        text,
        style: AppText.meta.copyWith(height: 1.4, color: colors.textTertiary),
      );
    }
    return Semantics(
      liveRegion: true,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 1),
            child: Icon(
              Icons.error_outline,
              size: AppIconSize.tiny,
              color: colors.failed.main,
            ),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              text,
              style: AppText.rowSubtitle.copyWith(
                fontWeight: FontWeight.w500,
                color: colors.failed.text,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// A square check mark: filled with a tick when [checked], an outline when
/// not. Draws only; the row around it handles taps and semantics.
class AppCheckMark extends StatelessWidget {
  const AppCheckMark({super.key, required this.checked, this.enabled = true});
  final bool checked, enabled;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    return Opacity(
      opacity: enabled ? 1 : .4,
      child: Container(
        width: 24,
        height: 24,
        decoration: BoxDecoration(
          color: checked ? colors.prominent : null,
          borderRadius: BorderRadius.circular(AppRadius.sm),
          border: checked
              ? null
              : Border.all(color: colors.textTertiary, width: 1.5),
        ),
        child: checked
            ? Icon(Icons.check, size: 16, color: colors.onProminent)
            : null,
      ),
    );
  }
}

/// A round mark of a single choice: a ring with a dot when [selected].
class AppRadioMark extends StatelessWidget {
  const AppRadioMark({super.key, required this.selected, this.enabled = true});
  final bool selected, enabled;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    return Opacity(
      opacity: enabled ? 1 : .4,
      child: Container(
        width: 24,
        height: 24,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: selected ? colors.prominent : null,
          border: selected
              ? null
              : Border.all(color: colors.textTertiary, width: 1.5),
        ),
        child: selected
            ? Container(
                width: 9,
                height: 9,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: colors.onProminent,
                ),
              )
            : null,
      ),
    );
  }
}

/// A confirmation the user ticks before a sensitive step can continue, such
/// as having saved recovery codes. The whole row toggles it.
class AppCheckRow extends StatelessWidget {
  const AppCheckRow({
    super.key,
    required this.value,
    required this.label,
    required this.onChanged,
  });
  final bool value;
  final String label;

  /// Null disables the row.
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final enabled = onChanged != null;
    return MergeSemantics(
      child: Semantics(
        checked: value,
        enabled: enabled,
        child: InkWell(
          onTap: enabled ? () => onChanged!(!value) : null,
          borderRadius: BorderRadius.circular(AppRadius.sm),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Row(
                children: [
                  AppCheckMark(checked: value, enabled: enabled),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      label,
                      style: AppText.rowTitle.copyWith(
                        fontSize: 16,
                        fontWeight: FontWeight.w500,
                        color: enabled
                            ? colors.textPrimary
                            : colors.textTertiary,
                      ),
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

/// A short code typed into boxes, such as an eight-digit pairing code or a
/// six-digit authenticator code, in groups of [groupSize] with a dash between
/// them. One text field takes the input, so typing, pasting and one-time-code
/// autofill work as in any field; the boxes only show its value.
class CodeField extends StatefulWidget {
  const CodeField({
    super.key,
    required this.controller,
    required this.length,
    this.groupSize,
    this.fieldKey,
    this.semanticLabel,
    this.enabled = true,
    this.autofocus = true,
    this.maxBoxHeight = double.infinity,
    this.onChanged,
    this.onSubmitted,
  });
  final TextEditingController controller;
  final int length;
  final int? groupSize;
  final Key? fieldKey;

  /// Read by screen readers as the field's label.
  final String? semanticLabel;
  final bool enabled, autofocus;

  /// Caps the box height, which otherwise follows the width.
  final double maxBoxHeight;
  final ValueChanged<String>? onChanged, onSubmitted;

  @override
  State<CodeField> createState() => _CodeFieldState();
}

class _CodeFieldState extends State<CodeField> {
  final focus = FocusNode();

  @override
  void initState() {
    super.initState();
    focus.addListener(_changed);
    widget.controller.addListener(_changed);
  }

  @override
  void didUpdateWidget(covariant CodeField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_changed);
      widget.controller.addListener(_changed);
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_changed);
    focus.dispose();
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final text = widget.controller.text, length = widget.length;
    final group = widget.groupSize ?? length;
    final dashes = (length - 1) ~/ group;
    return LayoutBuilder(
      builder: (context, constraints) {
        const gap = 6.0, dash = 20.0;
        final gaps = length - 1 - dashes;
        final width =
            ((constraints.maxWidth - gap * gaps - dash * dashes) / length)
                .clamp(20.0, 52.0);
        final height = (width * 1.3).clamp(0.0, widget.maxBoxHeight);
        Widget box(int index) {
          final active =
              focus.hasFocus &&
              (index == text.length ||
                  index == length - 1 && text.length == length);
          return Container(
            width: width,
            height: height,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: colors.surface,
              borderRadius: BorderRadius.circular(AppRadius.sm),
              border: Border.all(
                color: active ? colors.prominent : colors.separator,
                width: active ? 2 : 1,
              ),
            ),
            child: FittedBox(
              child: Text(
                index < text.length ? text[index] : '',
                style: appMono.copyWith(
                  fontSize: 26,
                  fontWeight: FontWeight.w600,
                  color: colors.textPrimary,
                ),
              ),
            ),
          );
        }

        return Stack(
          alignment: Alignment.center,
          children: [
            ExcludeSemantics(
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  for (var i = 0; i < length; i++) ...[
                    if (i > 0 && i % group == 0)
                      SizedBox(
                        width: dash,
                        child: Text(
                          '–',
                          textAlign: TextAlign.center,
                          style: AppText.sectionTitle.copyWith(
                            color: colors.textTertiary,
                          ),
                        ),
                      )
                    else if (i > 0)
                      const SizedBox(width: gap),
                    box(i),
                  ],
                ],
              ),
            ),
            // The field covers the boxes and draws nothing itself.
            Positioned.fill(
              child: TextField(
                key: widget.fieldKey,
                controller: widget.controller,
                focusNode: focus,
                enabled: widget.enabled,
                autofocus: widget.autofocus,
                showCursor: false,
                enableInteractiveSelection: false,
                keyboardType: TextInputType.number,
                textInputAction: TextInputAction.done,
                autofillHints: const [AutofillHints.oneTimeCode],
                inputFormatters: [
                  FilteringTextInputFormatter.digitsOnly,
                  LengthLimitingTextInputFormatter(length),
                ],
                style: const TextStyle(color: Colors.transparent),
                decoration: InputDecoration.collapsed(
                  hintText: widget.semanticLabel,
                  hintStyle: const TextStyle(color: Colors.transparent),
                ),
                onChanged: widget.onChanged,
                onSubmitted: widget.onSubmitted,
              ),
            ),
          ],
        );
      },
    );
  }
}

/// A result that could not be confirmed, or another outcome to act on: a
/// tinted mark, an optional [title] and what to do next. Uncertain outcomes
/// use the verify tone and never offer a retry.
class OutcomeBanner extends StatelessWidget {
  const OutcomeBanner({
    super.key,
    this.title,
    required this.message,
    this.icon = Icons.help_outline,
    this.tone = StatusTone.verify,
  });
  final String? title;
  final String message;
  final IconData icon;
  final StatusTone tone;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context), status = colors.status(tone);
    return Semantics(
      liveRegion: true,
      container: true,
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: colors.surface,
          borderRadius: BorderRadius.circular(AppRadius.lg),
        ),
        // Centred, so a one-line message sits level with the mark.
        child: Row(
          children: [
            Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(
                color: status.soft,
                shape: BoxShape.circle,
              ),
              child: Icon(icon, size: AppIconSize.small, color: status.main),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (title != null) ...[
                      Text(
                        title!,
                        style: AppText.rowTitle.copyWith(
                          color: colors.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 2),
                    ],
                    Text(
                      message,
                      style: AppText.rowSubtitle.copyWith(
                        height: 1.45,
                        color: title == null
                            ? colors.textPrimary
                            : colors.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// One option of a question: a radio or check mark, the label, an optional
/// description and a quiet trailing note. The selected option is outlined;
/// the whole row toggles it. [fill] is the row's background, white on a
/// sheet and the inset grey on a card.
class ChoiceOption extends StatelessWidget {
  const ChoiceOption({
    super.key,
    required this.label,
    required this.selected,
    required this.multiSelect,
    required this.onTap,
    this.description,
    this.trailing,
    this.fill,
  });
  final String label;
  final String? description, trailing;
  final bool selected, multiSelect;

  /// Null disables the option.
  final VoidCallback? onTap;
  final Color? fill;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final enabled = onTap != null;
    return Semantics(
      button: true,
      checked: selected,
      inMutuallyExclusiveGroup: !multiSelect,
      enabled: enabled,
      label: description == null ? label : '$label, $description',
      excludeSemantics: true,
      onTap: onTap,
      child: Opacity(
        opacity: enabled ? 1 : .48,
        child: Material(
          color: fill ?? colors.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppRadius.md),
            side: selected
                ? BorderSide(color: colors.textPrimary, width: 1.5)
                : BorderSide.none,
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 52),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 10,
                ),
                child: Row(
                  children: [
                    if (multiSelect)
                      AppCheckMark(checked: selected)
                    else
                      AppRadioMark(selected: selected),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            label,
                            style: AppText.rowTitle.copyWith(
                              fontSize: 16,
                              fontWeight: selected
                                  ? FontWeight.w600
                                  : FontWeight.w400,
                              color: colors.textPrimary,
                            ),
                          ),
                          if (description != null)
                            Padding(
                              padding: const EdgeInsets.only(top: 2),
                              child: Text(
                                description!,
                                style: AppText.rowSubtitle.copyWith(
                                  color: colors.textSecondary,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                    if (trailing != null) ...[
                      const SizedBox(width: 8),
                      Text(
                        trailing!,
                        style: AppText.rowSubtitle.copyWith(
                          color: colors.textTertiary,
                        ),
                      ),
                    ],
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

/// How an [InlineNotice] reads: a [warning] asks for action first, such as a
/// form that went stale; [neutral] explains, such as truncated output.
enum NoticeTone { warning, neutral, success }

/// A short notice inside a sheet or page: an icon, the text and an optional
/// action below it. Only the warning tone is tinted.
class InlineNotice extends StatelessWidget {
  const InlineNotice({
    super.key,
    required this.text,
    this.icon,
    this.tone = NoticeTone.neutral,
    this.actionLabel,
    this.onAction,
    this.actionKey,
  });
  final String text;
  final IconData? icon;
  final NoticeTone tone;
  final String? actionLabel;
  final VoidCallback? onAction;
  final Key? actionKey;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final (fill, mark) = switch (tone) {
      NoticeTone.warning => (colors.waiting.soft, colors.waiting.text),
      NoticeTone.success => (colors.completed.soft, colors.completed.text),
      // surface2 matches the page in light mode; the soft grey reads on both.
      NoticeTone.neutral => (colors.neutral.soft, colors.textSecondary),
    };
    return Semantics(
      container: true,
      liveRegion: true,
      child: Container(
        padding: const EdgeInsetsDirectional.fromSTEB(14, 12, 14, 12),
        decoration: BoxDecoration(
          color: fill,
          borderRadius: BorderRadius.circular(AppRadius.md),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              icon ??
                  switch (tone) {
                    NoticeTone.warning => Icons.warning_amber_rounded,
                    NoticeTone.success => Icons.check_circle_outline,
                    NoticeTone.neutral => Icons.info_outline,
                  },
              size: AppIconSize.small,
              color: mark,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    text,
                    style: AppText.rowTitle.copyWith(
                      fontWeight: FontWeight.w500,
                      color: colors.textPrimary,
                    ),
                  ),
                  if (actionLabel != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: TextButton(
                        key: actionKey,
                        onPressed: onAction,
                        style: TextButton.styleFrom(
                          foregroundColor: colors.textPrimary,
                          padding: EdgeInsets.zero,
                          minimumSize: const Size(48, 40),
                          tapTargetSize: MaterialTapTargetSize.padded,
                          alignment: AlignmentDirectional.centerStart,
                        ),
                        child: Text(actionLabel!),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
