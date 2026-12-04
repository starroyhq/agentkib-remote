import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import '../core/strings.dart';
import 'activity_indicator.dart';
import 'app_theme.dart';
import 'duo_layout.dart';
import 'form_fields.dart';
import 'sheets.dart';
import 'tokens.dart';

/// Adaptive loading indicator that waits [delay] (300 ms by default, U44)
/// before appearing so fast loads do not flash a spinner.
class DelayedSpinner extends StatefulWidget {
  const DelayedSpinner({
    super.key,
    this.delay = const Duration(milliseconds: 300),
    this.centered = true,
    this.padding,
    this.size = 32,
    this.style = LiquidGlassActivityIndicatorStyle.medium,
  });

  final Duration delay;
  final bool centered;
  final EdgeInsetsGeometry? padding;
  final double size;
  final LiquidGlassActivityIndicatorStyle style;

  @override
  State<DelayedSpinner> createState() => _DelayedSpinnerState();
}

class _DelayedSpinnerState extends State<DelayedSpinner> {
  Timer? _timer;
  bool _visible = false;

  @override
  void initState() {
    super.initState();
    if (widget.delay <= Duration.zero) {
      _visible = true;
    } else {
      _timer = Timer(widget.delay, () {
        if (mounted) setState(() => _visible = true);
      });
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_visible) return const SizedBox.shrink();
    Widget child = AppActivityIndicator(
      size: widget.size,
      style: widget.style,
    );
    if (widget.centered) child = Center(child: child);
    if (widget.padding case final padding?) {
      child = Padding(padding: padding, child: child);
    }
    return child;
  }
}

Future<T?> perform<T>(
  BuildContext context,
  Future<T> Function() action, {
  String? Function(Object error)? errorMessage,
  void Function(Object error, String message)? onError,
}) async {
  try {
    return await action();
  } catch (e) {
    if (context.mounted) {
      final message = errorMessage == null
          ? context.strings.errorText(e)
          : errorMessage(e);
      if (message != null) {
        if (onError != null) {
          onError(e, message);
        } else {
          await showPaneAwareAlert<void>(
            context: context,
            title: Text(context.strings.failed),
            content: Text(message),
            semanticLabel: message,
            actions: [
              LiquidGlassAlertAction<void>(
                value: null,
                label: context.strings.close,
                cancel: true,
              ),
            ],
          );
        }
      }
    }
    return null;
  }
}

/// Asks before an action in a glass alert. [confirmLabel] names the action,
/// such as "Revoke"; by default the button says "Confirm".
Future<bool> confirmAction(
  BuildContext context,
  String title,
  String message, {
  bool destructive = false,
  String? confirmLabel,
  Widget? detail,
}) async =>
    await showPaneAwareAlert<bool>(
      context: context,
      title: Text(title),
      content: detail == null
          ? Text(message)
          : Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(message, textAlign: TextAlign.start),
                const SizedBox(height: 12),
                detail,
              ],
            ),
      semanticLabel: title,
      actions: [
        LiquidGlassAlertAction(
          value: false,
          label: context.strings.cancel,
          cancel: true,
        ),
        LiquidGlassAlertAction(
          value: true,
          label: confirmLabel ?? context.strings.confirm,
          destructive: destructive,
        ),
      ],
    ) ??
    false;

class InputField {
  const InputField(
    this.key,
    this.label, {
    this.secret = false,
    this.required = false,
    this.numeric = false,
    this.initial = '',
    this.maxLength,
    this.lines = 1,
    this.canConfirm,
  });
  final String key, label, initial;
  final bool secret, required, numeric;
  final int? maxLength;
  final int lines;
  final bool Function(String text)? canConfirm;
}

Future<Map<String, String>?> inputDialog(
  BuildContext context,
  String title,
  List<InputField> fields, {
  String? message,
  Listenable? validationChanges,
}) => showAppSheet<Map<String, String>>(
  context,
  title: title,
  builder: (_) => InputSheet(
    title: title,
    fields: fields,
    message: message,
    validationChanges: validationChanges,
  ),
);

/// Plain text fields in a sheet. Public so callers can wrap it, for example in
/// an identity guard.
class InputSheet extends StatefulWidget {
  const InputSheet({
    super.key,
    required this.title,
    required this.fields,
    this.message,
    this.validationChanges,
  });
  final String title;
  final List<InputField> fields;
  final String? message;
  final Listenable? validationChanges;
  @override
  State<InputSheet> createState() => _InputSheetState();
}

class _InputSheetState extends State<InputSheet> {
  final _form = GlobalKey<FormState>();
  late final controllers = {
    for (final field in widget.fields)
      field.key: TextEditingController(text: field.initial),
  };
  late final _validationChanges = Listenable.merge([
    widget.validationChanges,
    for (final field in widget.fields)
      if (field.canConfirm != null) controllers[field.key],
  ]);

  bool get _canConfirm => widget.fields.every(
    (field) => field.canConfirm?.call(controllers[field.key]!.text) ?? true,
  );

  @override
  void dispose() {
    for (final controller in controllers.values) {
      controller.clear();
      controller.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _validationChanges,
    builder: (context, _) => _buildSheet(context),
  );

  Widget _buildSheet(BuildContext context) => AppSheetPage(
    title: widget.title,
    formKey: _form,
    actions: [
      LiquidGlassAction(
        id: 'input-cancel',
        label: context.strings.cancel,
        onPressed: () => Navigator.pop(context),
      ),
      LiquidGlassAction(
        id: 'input-confirm',
        label: context.strings.confirm,
        onPressed: _canConfirm
            ? () {
                if (_canConfirm && _form.currentState!.validate()) {
                  Navigator.pop(context, {
                    for (final entry in controllers.entries)
                      entry.key: entry.value.text,
                  });
                }
              }
            : null,
      ),
    ],
    children: [
      if (widget.message != null)
        Padding(
          padding: const EdgeInsets.only(bottom: 16),
          child: SelectableText(widget.message!),
        ),
      for (final field in widget.fields)
        AppTextField(
          controller: controllers[field.key]!,
          label: field.label,
          secret: field.secret,
          autocorrect: !field.secret,
          clearable: field.lines == 1,
          keyboardType: field.numeric ? TextInputType.number : null,
          textInputAction: field.lines > 1
              ? TextInputAction.newline
              : TextInputAction.next,
          minLines: field.lines,
          maxLines: field.lines,
          maxLength: field.maxLength,
          validator: (value) =>
              field.required && (value?.trim().isEmpty ?? true)
              ? field.label
              : null,
        ),
    ],
  );
}

class EmptyState extends StatelessWidget {
  const EmptyState({
    super.key,
    required this.icon,
    this.title,
    this.message,
    this.action,
  });
  final IconData icon;

  /// A short heading; without it [message] is the only line.
  final String? title;
  final String? message;

  /// One way on, usually a glass button.
  final Widget? action;
  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ExcludeSemantics(
              child: Container(
                width: 64,
                height: 64,
                decoration: BoxDecoration(
                  color: colors.surface,
                  shape: BoxShape.circle,
                ),
                child: Icon(icon, size: 28, color: colors.textSecondary),
              ),
            ),
            const SizedBox(height: 20),
            if (title != null) ...[
              Semantics(
                header: true,
                child: Text(
                  title!,
                  textAlign: TextAlign.center,
                  style: AppText.sectionTitle.copyWith(
                    color: colors.textPrimary,
                  ),
                ),
              ),
              if (message != null) const SizedBox(height: 8),
            ],
            if (message case final text?)
              Text(
                text,
                textAlign: TextAlign.center,
                style: title == null
                    ? AppText.rowTitle.copyWith(
                        fontWeight: FontWeight.w400,
                        color: colors.textPrimary,
                      )
                    : AppText.rowSubtitle.copyWith(
                        color: colors.textSecondary,
                      ),
              ),
            if (action != null) ...[const SizedBox(height: 20), action!],
          ],
        ),
      ),
    );
  }
}

/// A page whose computer was disconnected or changed under it: it says so
/// and leads back to the conversation list.
class HostChangedState extends StatelessWidget {
  const HostChangedState({super.key});

  @override
  Widget build(BuildContext context) {
    final s = context.strings;
    return EmptyState(
      key: const ValueKey('host-changed'),
      icon: Icons.link_off,
      title: s.hostChangedTitle,
      message: s.hostChangedHint,
      action: LiquidGlassButton(
        key: const ValueKey('host-changed-back'),
        id: 'host-changed-back',
        icon: Icons.arrow_back,
        sfSymbol: 'arrow.left',
        label: MaterialLocalizations.of(context).backButtonTooltip,
        // Pages over the tabs belong to the computer that went away.
        onPressed: () => Navigator.of(
          context,
          rootNavigator: true,
        ).popUntil((route) => route.isFirst),
      ),
    );
  }
}

/// Stands in for the composer of a conversation that cannot be written to,
/// with the reason, such as the computer not allowing remote control.
class ComposerNotice extends StatelessWidget {
  const ComposerNotice(this.message, {super.key});
  final String message;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    return Semantics(
      container: true,
      child: LiquidGlassSurface(
        radius: AppRadius.xl,
        padding: const EdgeInsetsDirectional.fromSTEB(18, 16, 18, 16),
        child: Row(
          children: [
            ExcludeSemantics(
              child: Icon(
                Icons.visibility_outlined,
                size: AppIconSize.small,
                color: colors.textSecondary,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                message,
                style: AppText.rowTitle.copyWith(
                  fontWeight: FontWeight.w400,
                  color: colors.textSecondary,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// A full-width notice row: an icon, a title, optional detail and an action.
class AppBanner extends StatelessWidget {
  const AppBanner({
    super.key,
    required this.icon,
    required this.title,
    this.subtitle,
    this.trailing,
    this.onTap,
  });
  final IconData icon;
  final String title;
  final String? subtitle;
  final Widget? trailing;
  final VoidCallback? onTap;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
    child: Material(
      color: Theme.of(context).colorScheme.surfaceContainerHigh,
      borderRadius: BorderRadius.circular(AppRadius.md),
      clipBehavior: Clip.antiAlias,
      child: ListTile(
        contentPadding: const EdgeInsetsDirectional.only(start: 16, end: 8),
        leading: Icon(icon, size: AppIconSize.small),
        title: Text(title),
        subtitle: subtitle == null ? null : Text(subtitle!),
        trailing: trailing,
        onTap: onTap,
      ),
    ),
  );
}

class ErrorNotice extends StatelessWidget {
  const ErrorNotice(
    this.error, {
    super.key,
    this.retry,
    this.message,
    this.actionLabel,
  });
  final Object error;
  final VoidCallback? retry;

  /// Replaces the generic text for [error], for errors of a domain with its
  /// own messages, such as the account service.
  final String? message;

  /// Overrides the recovery button label (defaults to `s.retry`).
  final String? actionLabel;
  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context), s = context.strings;
    final text = Text(
      message ?? s.errorText(error),
      style: AppText.rowTitle.copyWith(
        fontWeight: FontWeight.w400,
        color: colors.textPrimary,
      ),
    );
    final refresh = retry == null
        ? null
        : LiquidGlassButton(
            key: const ValueKey('error-refresh'),
            id: 'error-refresh',
            icon: Icons.refresh,
            sfSymbol: 'arrow.clockwise',
            label: actionLabel ?? s.retry,
            onPressed: retry,
          );
    // Large text puts the refresh button below the message.
    final stacked = MediaQuery.textScalerOf(context).scale(1) > 1.3;
    // Neutral surface; only the icon carries the error colour.
    return Semantics(
      container: true,
      liveRegion: true,
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 6),
        padding: EdgeInsetsDirectional.fromSTEB(
          14,
          4,
          refresh == null || stacked ? 14 : 6,
          4,
        ),
        decoration: BoxDecoration(
          color: colors.surface,
          borderRadius: BorderRadius.circular(AppRadius.lg),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                ExcludeSemantics(
                  child: Icon(
                    Icons.error_outline,
                    size: AppIconSize.small,
                    color: colors.failed.main,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    child: text,
                  ),
                ),
                if (refresh != null && !stacked) ...[
                  const SizedBox(width: 8),
                  refresh,
                ],
              ],
            ),
            if (refresh != null && stacked)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Align(
                  alignment: AlignmentDirectional.centerEnd,
                  child: refresh,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// A short, locale-aware time: "Today 16:00", "Yesterday 08:30", then a date
/// without the year until the year changes. [now] exists for tests.
String displayTime(BuildContext context, Object? value, {DateTime? now}) {
  final time =
      (value is num
              ? DateTime.fromMillisecondsSinceEpoch(value.toInt())
              : DateTime.tryParse(value?.toString() ?? ''))
          ?.toLocal();
  if (time == null) return '—';
  final l10n = MaterialLocalizations.of(context), s = context.strings;
  final current = now ?? DateTime.now();
  final days = DateTime(
    current.year,
    current.month,
    current.day,
  ).difference(DateTime(time.year, time.month, time.day)).inDays;
  final clock = l10n.formatTimeOfDay(
    TimeOfDay.fromDateTime(time),
    alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
  );
  if (days == 0) return '${s.today} $clock';
  if (days == 1) return '${s.yesterday} $clock';
  return time.year == current.year
      ? l10n.formatShortMonthDay(time)
      : l10n.formatShortDate(time);
}
