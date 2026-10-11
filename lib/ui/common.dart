import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import '../core/strings.dart';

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
      ).showSnackBar(SnackBar(content: Text(context.strings('success'))));
    }
    return result;
  } catch (e) {
    if (context.mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(context.strings.error(e))));
    }
    return null;
  }
}

Future<bool> confirmAction(
  BuildContext context,
  String title,
  String message, {
  bool destructive = false,
}) async =>
    await showLiquidGlassAlert<bool>(
      context: context,
      title: Text(title),
      content: Text(message),
      semanticLabel: title,
      actions: [
        LiquidGlassAlertAction(
          value: false,
          label: context.strings('cancel'),
          cancel: true,
        ),
        LiquidGlassAlertAction(
          value: true,
          label: context.strings('confirm'),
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
}) async {
  return showLiquidGlassSheet<Map<String, String>>(
    context: context,
    semanticLabel: title,
    initialDetent: LiquidGlassSheetDetent.large,
    builder: (_) =>
        _InputDialog(title: title, fields: fields, message: message),
  );
}

class _InputDialog extends StatefulWidget {
  const _InputDialog({required this.title, required this.fields, this.message});
  final String title;
  final List<InputField> fields;
  final String? message;
  @override
  State<_InputDialog> createState() => _InputDialogState();
}

class _InputDialogState extends State<_InputDialog> {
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
  Widget build(BuildContext context) => Form(
    key: _form,
    child: LayoutBuilder(
      builder: (context, constraints) => Column(
        children: [
          Expanded(
            child: ListView(
              primary: true,
              padding: const EdgeInsets.fromLTRB(24, 12, 24, 0),
              children: [
                Semantics(
                  header: true,
                  child: Text(
                    widget.title,
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                ),
                const SizedBox(height: 20),
                if (widget.message != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 16),
                    child: SelectableText(widget.message!),
                  ),
                for (final field in widget.fields)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: TextFormField(
                      controller: controllers[field.key],
                      decoration: InputDecoration(labelText: field.label),
                      obscureText: field.secret,
                      autocorrect: !field.secret,
                      enableSuggestions: !field.secret,
                      keyboardType: field.numeric
                          ? TextInputType.number
                          : field.lines > 1
                          ? TextInputType.multiline
                          : TextInputType.text,
                      minLines: field.lines,
                      maxLines: field.lines,
                      maxLength: field.maxLength,
                      validator: (value) =>
                          field.required && (value?.trim().isEmpty ?? true)
                          ? field.label
                          : null,
                    ),
                  ),
              ],
            ),
          ),
          // Keep the submit controls above the keyboard even when fields scroll.
          ConstrainedBox(
            // A drag can temporarily shrink the sheet below its resting detents.
            // Keep space for the field and let the footer scroll at that size.
            constraints: BoxConstraints(maxHeight: constraints.maxHeight / 2),
            child: SingleChildScrollView(
              primary: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(24, 12, 24, 24),
                child: LiquidGlassToolbar(
                  groups: [
                    [
                      LiquidGlassAction(
                        id: 'input-cancel',
                        label: context.strings('cancel'),
                        onPressed: () => Navigator.pop(context),
                      ),
                      LiquidGlassAction(
                        id: 'input-confirm',
                        label: context.strings('confirm'),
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
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    ),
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

class ErrorNotice extends StatelessWidget {
  const ErrorNotice(this.error, {super.key, this.retry});
  final Object error;
  final VoidCallback? retry;
  @override
  Widget build(BuildContext context) => Card(
    color: Theme.of(context).colorScheme.errorContainer,
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Row(
        children: [
          Expanded(
            child: Text(
              context.strings.error(error),
              style: TextStyle(
                color: Theme.of(context).colorScheme.onErrorContainer,
              ),
            ),
          ),
          if (retry != null)
            IconButton(
              onPressed: retry,
              tooltip: context.strings('refresh'),
              color: Theme.of(context).colorScheme.onErrorContainer,
              icon: const Icon(Icons.refresh),
            ),
        ],
      ),
    ),
  );
}

String displayTime(Object? value) {
  final time = value is num
      ? DateTime.fromMillisecondsSinceEpoch(value.toInt())
      : DateTime.tryParse(value?.toString() ?? '');
  return time?.toLocal().toString().split('.').first ?? '—';
}
