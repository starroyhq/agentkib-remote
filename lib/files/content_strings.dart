import '../core/strings.dart';

extension ContentText on AppLocalizations {
  /// The kind of a history search record.
  String historyKind(String kind) => switch (kind) {
    'user' => user,
    'assistant' => assistant,
    'tool-input' => toolInput,
    'tool-output' => toolOutput,
    _ => kind,
  };
}
