import 'models.dart';

enum InteractionKind { approval, question }

enum InteractionRiskLevel { high, fileModification, low }

enum InteractionDecisionKind { allow, deny, cancel, answer }

enum InteractionScope { once, session, persistent }

enum InteractionVerification { none, confirmation, deviceUserVerification }

/// The paired host's optional `/access` advertisement for this protocol.
class PendingInteractionAccess {
  const PendingInteractionAccess._(this.deviceVerification);

  static PendingInteractionAccess? fromJson(Object? value) {
    if (value is! Map || value['version'] != 1) return null;
    final verification = value['deviceVerification'];
    return verification is bool
        ? PendingInteractionAccess._(verification)
        : null;
  }

  final bool deviceVerification;
}

class InteractionBinding extends WireModel {
  InteractionBinding._(super.value);

  static InteractionBinding? _decode(Object? value) {
    if (value is! Map) return null;
    final requestId = value['requestId'];
    final revision = value['revision'];
    if (_nonemptyString(value['sessionId']) == null ||
        _nonemptyString(value['runtimeBootId']) == null ||
        _nonemptyString(value['turnId']) == null ||
        !(_nonemptyString(requestId) != null || _safeInteger(requestId)) ||
        revision is! int ||
        !_safeInteger(revision) ||
        revision < 0) {
      return null;
    }
    return InteractionBinding._(jsonObject(value));
  }

  String get sessionId => string('sessionId');
  String get runtimeBootId => string('runtimeBootId');
  String get turnId => string('turnId');
  Object get requestId => wireId(json['requestId']);
  int get revision => integer('revision');
}

class InteractionRisk extends WireModel {
  InteractionRisk._(super.value, this.level);

  static InteractionRisk? _decode(Object? value) {
    if (value is! Map) return null;
    final level = switch (value['level']) {
      'high' => InteractionRiskLevel.high,
      'file-modification' => InteractionRiskLevel.fileModification,
      'low' => InteractionRiskLevel.low,
      _ => null,
    };
    if (level == null) return null;
    return InteractionRisk._(jsonObject(value), level);
  }

  final InteractionRiskLevel level;
  String? get reason => _nonemptyString(json['reason']);
}

class InteractionDecision extends WireModel {
  InteractionDecision._(
    super.value, {
    required this.binding,
    required this.kind,
    required this.scope,
    required this.verification,
  });

  static InteractionDecision? _decode(
    Object? value,
    InteractionBinding binding,
  ) {
    if (value is! Map ||
        _nonemptyString(value['id']) == null ||
        value['available'] is! bool ||
        value['lockScreen'] is! bool) {
      return null;
    }
    final kind = _enumNamed(InteractionDecisionKind.values, value['kind']);
    final scope = _enumNamed(InteractionScope.values, value['scope']);
    final verification = switch (value['verification']) {
      'device-user-verification' =>
        InteractionVerification.deviceUserVerification,
      'none' => InteractionVerification.none,
      'confirmation' => InteractionVerification.confirmation,
      _ => null,
    };
    if (kind == null || scope == null || verification == null) return null;
    return InteractionDecision._(
      jsonObject(value),
      binding: binding,
      kind: kind,
      scope: scope,
      verification: verification,
    );
  }

  final InteractionBinding binding;
  final InteractionDecisionKind kind;
  final InteractionScope scope;
  final InteractionVerification verification;
  String get id => string('id');
  bool get available => flag('available');
  bool get lockScreen => flag('lockScreen');
  String? get reason => _nonemptyString(json['reason']);

  bool matches(InteractionDecision other) =>
      sameJson(binding.json, other.binding.json) && sameJson(json, other.json);
}

/// A host-authored description of an approval or question still pending.
/// The Agent's explanation [summary] is untrusted; display it as a quote.
class PendingInteraction extends WireModel {
  PendingInteraction._(super.value, this.kind, this.binding);

  static PendingInteraction? fromJson(Object? value) {
    if (value is! Map || value['version'] != 1) return null;
    final kind = _enumNamed(InteractionKind.values, value['kind']);
    final binding = InteractionBinding._decode(value['binding']);
    if (kind == null || binding == null) return null;
    return PendingInteraction._(jsonObject(value), kind, binding);
  }

  final InteractionKind kind;
  final InteractionBinding binding;
  String? get summary => _nonemptyString(json['summary']);
  String? get toolName => _nonemptyString(json['toolName']);
  String? get cwd => _nonemptyString(json['cwd']);
  Object? get parameters => json['parameters'];
  InteractionRisk? get risk => InteractionRisk._decode(json['risk']);

  /// A command string or an argument vector. Keep argument boundaries intact.
  Object? get command {
    final value = json['command'];
    if (value is String) return value;
    if (value is List && value.every((argument) => argument is String)) {
      return List<String>.unmodifiable(value.cast<String>());
    }
    return null;
  }

  List<InteractionDecision> get decisions {
    final values = json['decisions'];
    if (values is! List) return const [];
    final seen = <String>{}, duplicates = <String>{};
    final decisions = <InteractionDecision>[];
    for (final value in values) {
      final id = value is Map ? _nonemptyString(value['id']) : null;
      if (id == null) continue;
      if (!seen.add(id)) duplicates.add(id);
      final decision = InteractionDecision._decode(value, binding);
      if (decision == null) continue;
      if ((decision.kind == InteractionDecisionKind.answer) !=
          (kind == InteractionKind.question)) {
        continue;
      }
      decisions.add(decision);
    }
    return List.unmodifiable(
      decisions.where((decision) => !duplicates.contains(decision.id)),
    );
  }

  List<UserQuestion> get questions {
    final values = json['questions'];
    if (kind != InteractionKind.question || values is! List) return const [];
    final questions = <UserQuestion>[];
    final ids = <String>{};
    for (final value in values) {
      if (value is! Map) return const [];
      final id = _nonemptyString(value['id']);
      final options = value['options'];
      if (id == null ||
          !ids.add(id) ||
          _nonemptyString(value['question']) == null ||
          value['header'] != null && value['header'] is! String ||
          value['multiSelect'] is! bool ||
          value['allowCustom'] is! bool ||
          options is! List ||
          options.any(
            (option) =>
                option is! Map ||
                _nonemptyString(option['label']) == null ||
                option['description'] != null &&
                    option['description'] is! String,
          )) {
        return const [];
      }
      questions.add(UserQuestion.fromJson(jsonObject(value)));
    }
    return List.unmodifiable(questions);
  }
}

String? _nonemptyString(Object? value) =>
    value is String && value.trim().isNotEmpty ? value : null;

bool _safeInteger(Object? value) =>
    value is int && value >= -9007199254740991 && value <= 9007199254740991;

T? _enumNamed<T extends Enum>(List<T> values, Object? name) {
  for (final value in values) {
    if (value.name == name) return value;
  }
  return null;
}
