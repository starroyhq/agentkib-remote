import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import '../core/strings.dart';
import 'form_fields.dart';
import 'sheets.dart';
import 'tokens.dart';

Future<T?> perform<T>(
  BuildContext context,
  Future<T> Function() action, {
  bool showSuccess = false,
}) async {
  try {
    final result = await action();
    if (context.mounted && showSuccess) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(context.strings.success)));
    }
    return result;
  } catch (e) {
    if (context.mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(context.strings.errorText(e))));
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
}) async =>
    await showLiquidGlassAlert<bool>(
      context: context,
      title: Text(title),
      content: Text(message),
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
  });
  final String key, label, initial;
  final bool secret, required, numeric;
  final int? maxLength;
  final int lines;
}

Future<Map<String, String>?> inputDialog(
  BuildContext context,
  String title,
  List<InputField> fields, {
  String? message,
}) => showAppSheet<Map<String, String>>(
  context,
  title: title,
  builder: (_) => InputSheet(title: title, fields: fields, message: message),
);

/// Plain text fields in a sheet. Public so callers can wrap it, for example in
/// an identity guard.
class InputSheet extends StatefulWidget {
  const InputSheet({
    super.key,
    required this.title,
    required this.fields,
    this.message,
  });
  final String title;
  final List<InputField> fields;
  final String? message;
  @override
  State<InputSheet> createState() => _InputSheetState();
}

class _InputSheetState extends State<InputSheet> {
  final _form = GlobalKey<FormState>();
  late final controllers = {
    for (final field in widget.fields)
      field.key: TextEditingController(text: field.initial),
  };
  @override
  void dispose() {
    for (final controller in controllers.values) {
      controller.clear();
      controller.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AppSheetPage(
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
        onPressed: () {
          if (_form.currentState!.validate()) {
            Navigator.pop(context, {
              for (final entry in controllers.entries)
                entry.key: entry.value.text,
            });
          }
        },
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
    required this.message,
    this.action,
  });
  final IconData icon;
  final String message;
  final Widget? action;
  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(32),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 44, color: Theme.of(context).colorScheme.outline),
          const SizedBox(height: 20),
          Text(
            message,
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.bodyLarge,
          ),
          if (action != null) ...[const SizedBox(height: 24), action!],
        ],
      ),
    ),
  );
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
  const ErrorNotice(this.error, {super.key, this.retry, this.message});
  final Object error;
  final VoidCallback? retry;

  /// Replaces the generic text for [error], for errors of a domain with its
  /// own messages, such as the account service.
  final String? message;
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    // Neutral surface; only the icon carries the error colour.
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 6),
      padding: const EdgeInsets.fromLTRB(16, 4, 4, 4),
      decoration: BoxDecoration(
        color: colors.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(AppRadius.md),
      ),
      child: Row(
        children: [
          Icon(
            Icons.error_outline,
            size: AppIconSize.small,
            color: colors.error,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Text(message ?? context.strings.errorText(error)),
            ),
          ),
          if (retry != null)
            IconButton(
              onPressed: retry,
              tooltip: context.strings.refresh,
              icon: const Icon(Icons.refresh),
            ),
        ],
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
