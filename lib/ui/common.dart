import 'package:flutter/material.dart';
import '../core/strings.dart';

Future<T?> perform<T>(BuildContext context, Future<T> Function() action, {bool showSuccess = false}) async {
  try {
    final result = await action();
    if (context.mounted && showSuccess) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(context.strings('success'))));
    return result;
  } catch (e) {
    if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(context.strings.error(e))));
    return null;
  }
}

Future<bool> confirmAction(BuildContext context, String title, String message, {bool destructive = false}) async => await showDialog<bool>(
  context: context, builder: (context) => AlertDialog(
    title: Text(title), content: Text(message), actions: [
      TextButton(onPressed: () => Navigator.pop(context, false), child: Text(context.strings('cancel'))),
      TextButton(onPressed: () => Navigator.pop(context, true), style: destructive ? TextButton.styleFrom(foregroundColor: Theme.of(context).colorScheme.error) : null, child: Text(context.strings('confirm'))),
    ],
  ),
) ?? false;

class InputField {
  const InputField(this.key, this.label, {this.secret = false, this.required = false, this.numeric = false, this.initial = '', this.maxLength, this.lines = 1});
  final String key, label, initial;
  final bool secret, required, numeric;
  final int? maxLength;
  final int lines;
}

Future<Map<String, String>?> inputDialog(BuildContext context, String title, List<InputField> fields, {String? message}) async {
  return showDialog<Map<String, String>>(context: context, builder: (_) => _InputDialog(title: title, fields: fields, message: message));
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
  late final controllers = {for (final field in widget.fields) field.key: TextEditingController(text: field.initial)};
  @override
  void dispose() { for (final controller in controllers.values) { controller.clear(); controller.dispose(); } super.dispose(); }
  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.title),
    content: SingleChildScrollView(child: Form(key: _form, child: Column(mainAxisSize: MainAxisSize.min, children: [
      if (widget.message != null) Padding(padding: const EdgeInsets.only(bottom: 16), child: SelectableText(widget.message!)),
      for (final field in widget.fields) Padding(padding: const EdgeInsets.only(bottom: 12), child: TextFormField(
        controller: controllers[field.key], decoration: InputDecoration(labelText: field.label),
        obscureText: field.secret, autocorrect: !field.secret, enableSuggestions: !field.secret,
        keyboardType: field.numeric ? TextInputType.number : field.lines > 1 ? TextInputType.multiline : TextInputType.text,
        minLines: field.lines, maxLines: field.lines, maxLength: field.maxLength,
        validator: (value) => field.required && (value?.trim().isEmpty ?? true) ? field.label : null,
      )),
    ]))),
    actions: [
      TextButton(onPressed: () => Navigator.pop(context), child: Text(context.strings('cancel'))),
      FilledButton(onPressed: () { if (_form.currentState!.validate()) Navigator.pop(context, {for (final entry in controllers.entries) entry.key: entry.value.text}); }, child: Text(context.strings('confirm'))),
    ],
  );
}

class EmptyState extends StatelessWidget {
  const EmptyState({super.key, required this.icon, required this.message, this.action});
  final IconData icon;
  final String message;
  final Widget? action;
  @override
  Widget build(BuildContext context) => Center(child: Padding(padding: const EdgeInsets.all(32), child: Column(mainAxisSize: MainAxisSize.min, children: [
    Icon(icon, size: 44, color: Theme.of(context).colorScheme.outline), const SizedBox(height: 20),
    Text(message, textAlign: TextAlign.center, style: Theme.of(context).textTheme.bodyLarge),
    if (action != null) ...[const SizedBox(height: 24), action!],
  ])));
}

class ErrorNotice extends StatelessWidget {
  const ErrorNotice(this.error, {super.key, this.retry});
  final Object error;
  final VoidCallback? retry;
  @override
  Widget build(BuildContext context) => Card(color: Theme.of(context).colorScheme.errorContainer, child: Padding(padding: const EdgeInsets.all(16), child: Row(children: [
    Expanded(child: Text(context.strings.error(error), style: TextStyle(color: Theme.of(context).colorScheme.onErrorContainer))),
    if (retry != null) IconButton(onPressed: retry, tooltip: context.strings('refresh'), color: Theme.of(context).colorScheme.onErrorContainer, icon: const Icon(Icons.refresh)),
  ])));
}

String displayTime(Object? value) {
  final time = value is num ? DateTime.fromMillisecondsSinceEpoch(value.toInt()) : DateTime.tryParse(value?.toString() ?? '');
  return time?.toLocal().toString().split('.').first ?? '—';
}
