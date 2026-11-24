import 'models.dart';

String? _text(Object? value) =>
    value is String && value.trim().isNotEmpty ? value : null;

int? _count(Object? value) => value is int && value >= 0 ? value : null;

List<T>? _rows<T>(Object? value, T? Function(Object?) read) {
  if (value is! List) return null;
  final rows = <T>[];
  for (final item in value) {
    final row = read(item);
    if (row == null) return null;
    rows.add(row);
  }
  return List.unmodifiable(rows);
}

enum TurnPlanStatus { pending, inProgress, completed }

class TurnPlanStep {
  const TurnPlanStep._(this.id, this.text, this.status);
  final String id, text;
  final TurnPlanStatus status;

  static TurnPlanStep? _read(Object? value) {
    if (value is! Map) return null;
    final id = _text(value['id']), text = _text(value['text']);
    final status = switch (value['status']) {
      'pending' => TurnPlanStatus.pending,
      'in_progress' => TurnPlanStatus.inProgress,
      'completed' => TurnPlanStatus.completed,
      _ => null,
    };
    return id == null || text == null || status == null
        ? null
        : TurnPlanStep._(id, text, status);
  }
}

class TurnPlanProgress {
  const TurnPlanProgress._(this.steps, this.currentStepId, this.truncated);
  final List<TurnPlanStep> steps;
  final String? currentStepId;

  /// The host dropped steps or shortened their text to bound the projection.
  final bool truncated;

  int get completed =>
      steps.where((step) => step.status == TurnPlanStatus.completed).length;

  /// The provider must register live steps. A state delta replaces or clears
  /// the projection in full, and a previous turn never labels a new one.
  static TurnPlanProgress? fromLive(
    SessionCapabilities? capabilities,
    LiveState live, {
    String? historyTurnId,
  }) {
    if (capabilities?.sessionId != live.sessionId) return null;
    final declaration = capabilities!.json['planProgress'];
    final projection = live.json['planProgress'];
    final turnId =
        live.turnId ??
        (live.status == 'idle' ? live.completedTurnId ?? historyTurnId : null);
    if (declaration is! Map ||
        declaration['live'] != true ||
        projection is! Map ||
        turnId == null ||
        turnId.isEmpty ||
        projection['turnId'] != turnId) {
      return null;
    }
    final steps = _rows(projection['steps'], TurnPlanStep._read);
    if (steps == null || steps.isEmpty) return null;
    final ids = steps.map((step) => step.id).toSet();
    final current = projection['currentStepId'];
    if (ids.length != steps.length ||
        current != null && (current is! String || !ids.contains(current))) {
      return null;
    }
    return TurnPlanProgress._(
      steps,
      current as String?,
      projection['truncated'] == true,
    );
  }
}

class TurnSummaryFile {
  const TurnSummaryFile._(this.path, this.additions, this.deletions);
  final String path;
  final int? additions, deletions;

  static TurnSummaryFile? _read(Object? value) {
    if (value is! Map) return null;
    final path = _text(value['path']);
    return path == null
        ? null
        : TurnSummaryFile._(
            path,
            _count(value['added']),
            _count(value['removed']),
          );
  }
}

enum TurnCheckStatus { passed, failed, unknown }

class TurnSummaryCheck {
  const TurnSummaryCheck._(this.name, this.status, this.exitCode);
  final String name;
  final TurnCheckStatus status;
  final int? exitCode;

  static TurnSummaryCheck? _read(Object? value) {
    if (value is! Map) return null;
    final name = _text(value['name']);
    if (name == null) return null;
    final status = switch (value['status']) {
      'passed' => TurnCheckStatus.passed,
      'failed' => TurnCheckStatus.failed,
      _ => TurnCheckStatus.unknown,
    };
    final code = value['exit_code'];
    return TurnSummaryCheck._(name, status, code is int ? code : null);
  }
}

/// Normalized evidence for a single ended turn, carried in that turn's
/// transcript metadata. Any missing section can still use legacy evidence.
class TurnSummaryReport {
  const TurnSummaryReport._(this.files, this.checks, this.partial);

  /// Null means the host did not report the list. Empty is an explicit list.
  final List<TurnSummaryFile>? files;
  final List<TurnSummaryCheck>? checks;
  final bool partial;

  static TurnSummaryReport? fromJson(Object? value) {
    if (value is! Map) return null;
    final files = _rows(value['files'], TurnSummaryFile._read);
    final checks = _rows(value['checks'], TurnSummaryCheck._read);
    final uniqueFiles =
        files != null &&
            files.map((file) => file.path).toSet().length == files.length
        ? files
        : null;
    return uniqueFiles == null && checks == null
        ? null
        : TurnSummaryReport._(uniqueFiles, checks, value['partial'] == true);
  }
}
