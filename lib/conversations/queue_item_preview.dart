const _workerTaskSeparator = '\n\nTask from your Project Agent:\n';

/// The host sends the Worker announcement, role and task as a plain-text
/// envelope. Extract the task only for display, as desktop and Web do.
String queueItemPreview(String text) {
  if (!text.startsWith('Project Agent notice:\n') &&
      !text.startsWith('Worker role: "')) {
    return text;
  }
  final task = text.indexOf(_workerTaskSeparator);
  if (task < 0) return text;
  final preview = text.substring(task + _workerTaskSeparator.length).trimLeft();
  return preview.isEmpty ? text : preview;
}
