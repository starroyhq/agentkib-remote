import 'package:agentkib_client/agentkib_client.dart';

ModelOption? settingsModelOption(SessionSettings settings, String? id) {
  if (id == null) return null;
  final models = settings.options.models;
  return models.where((option) => option.id == id).firstOrNull ??
      models.where((option) => option.resolvedModel == id).firstOrNull;
}

String? advertisedModelEffort(ModelOption? model) {
  if (model == null) return null;
  final effort = model.defaultEffort;
  return effort != null && effort.isNotEmpty && model.efforts.contains(effort)
      ? effort
      : null;
}

/// The effort shown by the composer and its settings sheet. A staged model
/// choice must not inherit the previous model's effort.
({String? model, String? effort, String? defaultEffort}) composerModelDisplay(
  SessionSettings? settings, {
  required bool terminalClaude,
}) {
  final selected = settings?.selected;
  final current = settings?.current;
  final selectedId = selected?.modelId;
  final currentId = current?.modelId;
  final id = selectedId != null && selectedId.isNotEmpty
      ? selectedId
      : currentId;
  if (settings == null || id == null || id.isEmpty) {
    return (model: null, effort: null, defaultEffort: null);
  }
  final option = settingsModelOption(settings, id);
  final sameModel =
      id == currentId ||
      option != null &&
          option.id == settingsModelOption(settings, currentId)?.id;
  final effort = selected?.json.containsKey('effort') == true
      ? selected?.effort
      : sameModel
      ? current?.effort
      : null;
  final supportsEffort =
      option == null ||
      !option.json.containsKey('efforts') ||
      option.efforts.isNotEmpty;
  return (
    model: option?.name ?? id,
    effort: supportsEffort && effort?.isNotEmpty == true ? effort : null,
    defaultEffort: terminalClaude ? null : advertisedModelEffort(option),
  );
}
