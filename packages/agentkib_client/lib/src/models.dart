import 'dart:convert' show base64Decode, utf8;
import 'dart:math' show min;
import 'dart:typed_data';

import 'generated/remote_protocol.g.dart';
import 'pending_interactions.dart';
import 'read_state.dart';
import 'session_catalog.dart';
import 'slash_commands.dart';

typedef JsonMap = Map<String, Object?>;

const _inputCorrelation =
    AgentKibRemoteContract.remoteConversationInputCorrelation;
final _nativeMessageIdField = _inputCorrelation['receiptField']! as String;
final _inputCorrelationId = RegExp(
  r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
);
String? _correlationId(Object? value) =>
    value is String && _inputCorrelationId.hasMatch(value) ? value : null;

final _discoveryVersions =
    AgentKibRemoteContract.remoteVersions['hostDiscovery']!['accepted']
        as List<int>;
final _infoCapabilities =
    AgentKibRemoteContract.remoteCapabilities['info'] as Map<String, String>;
final _accessCapabilities =
    AgentKibRemoteContract.remoteCapabilities['access'] as Map<String, String>;
final _deviceCapabilities =
    AgentKibRemoteContract.remoteCapabilities['device'] as Map<String, String>;
const _featureVersions = AgentKibRemoteContract.remoteFeatureVersions;
const _messageLimits = AgentKibRemoteContract.sessionMessageLimits;
const _notificationPolicyContract =
    AgentKibRemoteContract.remoteNotificationPolicyContract;

JsonMap jsonObject(Object? value) {
  if (value is! Map) throw const FormatException('Expected a JSON object');
  return Map<String, Object?>.unmodifiable(
    value.map((key, value) {
      if (key is! String) throw const FormatException('Invalid JSON key');
      return MapEntry(key, _freeze(value));
    }),
  );
}

Object? _freeze(Object? value) {
  if (value is Map) return jsonObject(value);
  if (value is List) return List<Object?>.unmodifiable(value.map(_freeze));
  if (value == null || value is String || value is bool || value is num) {
    return value;
  }
  throw const FormatException('Not a JSON value');
}

/// Wire data is immutable. Unknown additive fields remain available for
/// diagnostics/native projections, while application code uses typed getters.
abstract class WireModel {
  WireModel(JsonMap value) : json = jsonObject(value);
  WireModel._fromFrozen(this.json);
  final JsonMap json;
  JsonMap toJson() => json;
  String string(String key, [String fallback = '']) =>
      optionalString(key) ?? fallback;
  String? optionalString(String key) {
    final value = json[key];
    if (value == null) return null;
    if (value is! String) throw FormatException('Invalid $key');
    return value;
  }

  bool flag(String key) => json[key] == true;
  int integer(String key, [int fallback = 0]) => optionalInt(key) ?? fallback;
  int? optionalInt(String key) {
    final value = json[key];
    if (value == null) return null;
    if (value is! int) throw FormatException('Invalid $key');
    return value;
  }

  double? decimal(String key) {
    final value = json[key];
    if (value == null) return null;
    if (value is! num) throw FormatException('Invalid $key');
    return value.toDouble();
  }

  List<String> strings(String key) => list(key, (value) {
    if (value is! String) throw FormatException('Invalid $key');
    return value;
  });
  List<T> list<T>(String key, T Function(Object?) parse) {
    final value = json[key];
    if (value == null) return const [];
    if (value is! List) throw FormatException('Invalid $key');
    return List<T>.unmodifiable(value.map(parse));
  }

  T? object<T>(String key, T Function(JsonMap) parse) =>
      json[key] == null ? null : parse(jsonObject(json[key]));
}

class HostInfo extends WireModel {
  HostInfo.fromJson(super.value);
  int get protocolVersion => integer('protocolVersion');
  int get conversationProtocolVersion => integer('conversationProtocolVersion');
  String get transport => string('transport');
  JsonMap get capabilities =>
      jsonObject(json['capabilities'] ?? const <String, Object?>{});
  bool get compatible =>
      _discoveryVersions.contains(protocolVersion) &&
      conversationProtocolVersion ==
          AgentKibRemoteContract.conversationProtocolVersion &&
      (transport == 'lan' || transport == 'local') &&
      capabilities[_infoCapabilities['read']] == true &&
      capabilities[_infoCapabilities['send']] is bool &&
      capabilities[_infoCapabilities['approve']] is bool;
}

class Access extends WireModel {
  int? get sendAdmissionVersion =>
      switch (json[_accessCapabilities['sendAdmissionVersion']]) {
        final int version => version,
        _ => null,
      };

  /// Maximum UTF-8 message size supported by this host, when advertised.
  int? get messageTextLimitBytes => _messageTextLimit(json);

  int? get readStateVersion =>
      optionalInt(_accessCapabilities['readStateVersion']!);

  /// Version of optional manual read/unread marking supported by this host.
  /// Older hosts or unsupported versions read as absent.
  int? get readStateMarkVersion =>
      switch (json[_accessCapabilities['readStateMarkVersion']]) {
        final int version => version,
        _ => null,
      };

  /// Whether this host offers manual read/unread marking in the version this
  /// client speaks.
  bool get supportsReadStateMark =>
      readStateMarkVersion == _featureVersions['readStateMarkVersion'];

  /// Version of the optional, device-scoped home task projection.
  int? get taskSummaryVersion =>
      switch (json[_accessCapabilities['taskSummaryVersion']]) {
        final int version => version,
        _ => null,
      };

  /// Host-wide notification settings, independent of this device's subscription.
  int? get pushPolicyVersion =>
      switch (json[_accessCapabilities['pushPolicyVersion']]) {
        final int version => version,
        _ => null,
      };

  /// Whether this host offers the per-computer notification policy API (v1 or v2).
  bool get supportsNotificationPolicy =>
      pushPolicyVersion == _notificationPolicyContract['legacyVersion'] ||
      pushPolicyVersion == _featureVersions['pushPolicyVersion'];

  /// Whether this host offers the v2 Worker results toggle on notification policy.
  bool get supportsWorkerResultNotifications =>
      pushPolicyVersion == _featureVersions['pushPolicyVersion'];

  /// Version of optional question answer notes (`answerNotes`) accepted on
  /// question replies. Older hosts or unsupported versions read as absent.
  int? get answerNotesVersion =>
      switch (json[_accessCapabilities['answerNotesVersion']]) {
        final int version => version,
        _ => null,
      };

  /// Whether this host accepts `answerNotes` in the version this client speaks.
  bool get supportsAnswerNotes =>
      answerNotesVersion == _featureVersions['answerNotesVersion'];

  /// Version of optional paired Project Agent Worker assignment supported by
  /// this host. Older hosts or unsupported versions read as absent.
  int? get projectAgentAssignmentVersion =>
      switch (json[_accessCapabilities['projectAgentAssignmentVersion']]) {
        final int version => version,
        _ => null,
      };

  /// Whether this host offers paired Project Agent Worker assignment in the
  /// version this client speaks.
  bool get supportsProjectAgentAssignment =>
      projectAgentAssignmentVersion ==
      _featureVersions['projectAgentAssignmentVersion'];

  /// Providers explicitly turned off by the host. An ACP-only refusal still
  /// permits viewing Antigravity history, as on hosts without this projection.
  late final Set<String> disabledProviderIds = _disabledProviderIds();

  Set<String> _disabledProviderIds() {
    final providers = json[_accessCapabilities['disabledSessionProviders']];
    if (!approved || providers is! JsonMap) return const {};
    final disabled =
        AgentKibRemoteContract.remoteErrorCodes['sessionUnavailable']!;
    return Set.unmodifiable({
      for (final entry in providers.entries)
        if (entry.value == disabled) entry.key,
    });
  }

  Access.fromJson(JsonMap value) : super({...value}..remove('bearerToken'));
  String get status => string('status');
  String get bootId => string('bootId');
  String get csrfToken => string('csrfToken');
  int? get protocolVersion => optionalInt('protocolVersion');
  String? get pairingMode => optionalString('pairingMode');
  bool get approved =>
      status == 'approved' && (accountLogin == null || accountLogin!.bound);
  AccountLoginChallenge? get accountLogin => object(
    _accessCapabilities['accountLogin']!,
    AccountLoginChallenge.fromJson,
  );
  bool get experimentalEnabled => flag('experimentalEnabled');
  bool get historySearch => flag(_accessCapabilities['historySearch']!);
  String? get historySearchScope => optionalString('historySearchScope');

  /// The computer's name as its system settings show it. Computers send it
  /// only to approved devices, and older computers not at all. A value that
  /// is not text reads as absent rather than failing the access.
  String? get computerName => switch (json['computerName']) {
    final String name => name,
    _ => null,
  };
  DeviceAccess? get device => object('device', DeviceAccess.fromJson);
  PairingPending? get pending => object('pending', PairingPending.fromJson);
  DirectConnectionInfo? get directConnection => object(
    _accessCapabilities['directConnection']!,
    DirectConnectionInfo.fromJson,
  );
  PendingInteractionAccess? get pendingInteractions =>
      PendingInteractionAccess.fromJson(
        json[_accessCapabilities['pendingInteractions']],
      );

  /// Notifications from this computer, present when this pairing can get
  /// them: a phone paired over the relay and bound to the computer's account.
  /// Older computers and other versions read as absent, not as an invalid
  /// access.
  PushAccess? get push {
    try {
      return object(_accessCapabilities['push']!, PushAccess.fromJson);
    } on FormatException {
      return null;
    }
  }
}

/// What this phone asked the computer to send it, see [AgentKibClient.subscribePush].
class PushAccess {
  PushAccess.fromJson(JsonMap value) {
    final subscribed = value['subscribed'];
    if (value['version'] != _featureVersions['push'] || subscribed is! bool) {
      throw const FormatException('Unsupported push access');
    }
    this.subscribed = subscribed;
    alerts = value['alerts'] == true;
    liveActivity = value['liveActivity'] == true;
    approvalActionsVersion = switch (value['approvalActionsVersion']) {
      final int version => version,
      _ => null,
    };
    final activityVersion = value['activityEnvelopeVersion'];
    supportsActivityEnvelopeV2 =
        activityVersion is int &&
        activityVersion == _featureVersions['activityEnvelopeVersion'];
  }

  late final bool subscribed, alerts, liveActivity;
  late final int? approvalActionsVersion;
  late final bool supportsActivityEnvelopeV2;
}

/// The computer's challenge for proving a cloud login. It grants no pairing
/// permissions and never carries an access or refresh token.
class AccountLoginChallenge {
  AccountLoginChallenge.fromJson(JsonMap value) {
    final id = value['deviceId'], challenge = value['challenge'];
    final account = value['accountId'];
    if (value['required'] != true ||
        value['proofVersion'] != _featureVersions['accountLoginProofVersion'] ||
        value['bound'] is! bool ||
        id is! String ||
        !RegExp(r'^[a-f0-9]{32}$').hasMatch(id) ||
        challenge is! String ||
        !RegExp(r'^[A-Za-z0-9_-]{32,256}$').hasMatch(challenge) ||
        account != null &&
            (account is! String || account.isEmpty || account.length > 128)) {
      throw const FormatException('Invalid account login challenge');
    }
    deviceId = id;
    hostChallenge = challenge;
    bound = value['bound'] as bool;
    accountId = account as String?;
  }

  late final String deviceId, hostChallenge;
  late final String? accountId;
  late final bool bound;
}

class DirectConnectionInfo {
  DirectConnectionInfo.fromJson(JsonMap json) {
    if (json['version'] != _featureVersions['directConnection']) {
      throw const FormatException('Unsupported direct connection version');
    }
    controlOrigin = _origin(json['controlOrigin']);
    previewOrigin = _origin(json['previewOrigin']);
    if (controlOrigin == previewOrigin) {
      throw const FormatException('Preview origin must be isolated');
    }
    final values = json['candidates'];
    if (values is! List || values.length > 16) {
      throw const FormatException('Invalid direct connection candidates');
    }
    candidates = List.unmodifiable(
      values.map(
        (value) => DirectConnectionCandidate.fromJson(jsonObject(value)),
      ),
    );
  }
  late final Uri controlOrigin, previewOrigin;
  late final List<DirectConnectionCandidate> candidates;

  JsonMap toJson() => {
    'version': _featureVersions['directConnection'],
    'controlOrigin': controlOrigin.origin,
    'previewOrigin': previewOrigin.origin,
    'candidates': [
      for (final candidate in candidates)
        {
          'address': candidate.address,
          'controlPort': candidate.controlPort,
          'previewPort': candidate.previewPort,
        },
    ],
  };

  static Uri _origin(Object? value) {
    if (value is! String) throw const FormatException('Invalid direct origin');
    final uri = Uri.parse(value);
    if (uri.scheme != 'https' ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment ||
        (uri.path.isNotEmpty && uri.path != '/')) {
      throw const FormatException('Invalid direct HTTPS origin');
    }
    return Uri.parse(uri.origin);
  }
}

class DirectConnectionCandidate {
  DirectConnectionCandidate.fromJson(JsonMap json) {
    final value = json['address'];
    if (value is! String) throw const FormatException('Invalid direct address');
    final parts = value.split('.');
    final numbers = parts.map(int.tryParse).toList();
    if (parts.length != 4 ||
        numbers.any((part) => part == null || part < 0 || part > 255) ||
        List.generate(
          4,
          (index) => index,
        ).any((i) => '${numbers[i]}' != parts[i]) ||
        !(numbers[0] == 10 ||
            numbers[0] == 172 && numbers[1]! >= 16 && numbers[1]! <= 31 ||
            numbers[0] == 192 && numbers[1] == 168)) {
      throw const FormatException('Expected private canonical IPv4');
    }
    address = value;
    controlPort = _port(json['controlPort']);
    previewPort = _port(json['previewPort']);
  }
  late final String address;
  late final int controlPort, previewPort;
  String get key => '$address:$controlPort:$previewPort';
  static int _port(Object? value) {
    if (value is! int || value < 1 || value > 65535) {
      throw const FormatException('Invalid direct port');
    }
    return value;
  }
}

class DeviceAccess extends WireModel {
  DeviceAccess.fromJson(super.value);
  String get id => string('id');
  String get name => string('name');
  String? get accessMode => optionalString('accessMode');
  bool get send => flag(_deviceCapabilities['send']!);
  bool get approve => flag(_deviceCapabilities['approve']!);
  bool get manage => flag(_deviceCapabilities['manage']!);
  bool get files => flag(_deviceCapabilities['files']!);
  bool get attachments => flag(_deviceCapabilities['attachments']!);
  bool get advancedControl => flag(_deviceCapabilities['advancedControl']!);
  bool get organize => flag(_deviceCapabilities['organize']!);
  bool get settings => flag(_deviceCapabilities['settings']!);
  bool get extendedApproval => flag(_deviceCapabilities['extendedApproval']!);
}

class PairingPending extends WireModel {
  PairingPending.fromJson(super.value);
  String get id => string('id');
  String get verification => string('verification');
  DateTime? get expiresAt => dateValue(json['expiresAt']);
}

DateTime? dateValue(Object? value) => value is int
    ? DateTime.fromMillisecondsSinceEpoch(value, isUtc: true)
    : value is String
    ? DateTime.tryParse(value)
    : null;

class SessionSummary extends WireModel {
  ConversationReadState? get readState =>
      object('readState', ConversationReadState.fromJson);
  SessionSummary.fromJson(super.value);
  SessionSummary._fromFrozen(super.json) : super._fromFrozen();
  String get id => string('id');
  String get workspaceId => string('workspace_id');
  String get agent => string('agent');
  String get title => string('title');
  String get availability => string('availability', 'metadata-only');
  bool get readable => availability == 'readable';
  bool get archived => flag('archived');

  /// The host's pin state and its current availability, absent on older hosts.
  bool? get pinned => json['pinned'] is bool ? json['pinned'] as bool : null;
  bool? get pinningAvailable => json['pinningAvailable'] is bool
      ? json['pinningAvailable'] as bool
      : null;

  bool get sidechain => flag('sidechain');
  bool get pendingInteraction => flag('pendingInteraction');

  /// Whether the computer reported [pendingInteraction] at all. It is present
  /// only for conversations the computer observes live, and current
  /// computers leave it out entirely; absent means unknown, not false.
  bool get reportsPendingInteraction => json['pendingInteraction'] is bool;

  /// Where the conversation runs and what it is doing, for Codex and Claude
  /// Code conversations the computer can continue. Absent when unknown.
  SessionContinuation? get continuation =>
      object('continuation', SessionContinuation.fromJson);

  /// A turn that the Codex app or CLI runs now, outside AgentKib. Computers
  /// before it leave it out.
  ExternalTurn? get externalTurn =>
      object('externalTurn', ExternalTurn.fromJson);
  int? get messageCount => optionalInt('message_count');
  String? get origin => optionalString('origin');
  String? get gitBranch => optionalString('git_branch');
  String? get forkedFromSessionId => optionalString('forked_from_session_id');
  String? get spawnedBySessionId => optionalString('spawned_by_session_id');
  String? get indexedSessionId => optionalString('indexedSessionId');
  List<String> get indexedSessionIds => strings('indexedSessionIds');
  DateTime? get createdAt => dateValue(json['created_at']);
  DateTime? get updatedAt => dateValue(json['updated_at']);

  /// 会话运行所在的链接 git 工作树；旧 host 不带该字段时返回 null。
  CatalogWorktree? get worktree => object('worktree', CatalogWorktree.fromJson);

  /// A Project Agent, or a Worker one directs. Null for other conversations
  /// and from computers before it.
  SessionOrchestration? get orchestration =>
      object('orchestration', SessionOrchestration.fromJson);

  /// The host's Provider capability declaration for project delegation.
  ///
  /// `projectAgent.lead` means this kind of session is eligible to become a
  /// Project Agent — NOT that it currently is one. Check [orchestration]
  /// (`orchestration?.isLead` / `orchestration?.role`) for the session's
  /// current role.
  SessionProjectAgentCapabilities? get projectAgent =>
      object('projectAgent', SessionProjectAgentCapabilities.fromJson);
}

/// Host capability declaration for a session's agent type: whether sessions of
/// this kind can act as a Project Agent ([lead]) or as a Worker ([worker]).
/// This is a static capability check, distinct from [SessionOrchestration.role]
/// which reflects the session's current delegation role.
class SessionProjectAgentCapabilities extends WireModel {
  SessionProjectAgentCapabilities.fromJson(super.value);
  bool get lead => flag('lead');
  bool get worker => flag('worker');
}

/// A conversation's current role in delegation: a Project Agent (`role == 'lead'`)
/// or one of its Workers (`role == 'worker'`). Distinct from
/// [SessionSummary.projectAgent], which declares capability rather than active
/// role. For display; what may be done follows the computer's answers.
class SessionOrchestration extends WireModel {
  SessionOrchestration.fromJson(super.value);
  String get role => string('role');
  bool get isLead => role == 'lead';
  bool get isWorker => role == 'worker';

  /// A Project Agent's workers.
  int get workers => optionalInt('workers') ?? 0;
  bool get paused => flag('paused');

  /// The host will resume delegation automatically. Older hosts omit this.
  bool get recovering => paused && flag('recovering');

  /// Why delegation is paused, such as `auto-turn-limit`.
  String? get reason => optionalString('reason');

  /// Reports on their way into the Project Agent's next turn.
  int get reports => optionalInt('reports') ?? 0;

  /// A Worker's Project Agent.
  String? get leadId => optionalString('leadId');

  /// A Worker's name.
  String? get name => optionalString('name');

  /// Paused until the person looks at it: at the limit of automatic turns,
  /// with a report's delivery unknown, or after the computer restarted. A
  /// pause the person chose is not one.
  bool get needsPerson =>
      isLead &&
      paused &&
      !recovering &&
      const {
        'auto-turn-limit',
        'report-undelivered',
        'restart-confirmation-required',
      }.contains(reason);
}

/// What a Project Agent may use and decide for its workers.
class ProjectAgentScope extends WireModel {
  ProjectAgentScope.fromJson(super.value);
  List<String> get workspaceIds => strings('workspaceIds');
  List<String> get policies => strings('policies');
  int get maxLanes => optionalInt('maxLanes') ?? 4;
  int get maxAutoTurns => optionalInt('maxAutoTurns') ?? 25;

  /// Model inactivity threshold in minutes. Hosts with supervision default it
  /// to 10; older hosts omit it.
  int? get stallMinutes => optionalInt('stallMinutes');

  /// `file-change` and `command`: approvals it may decide.
  List<String> get approvals => strings('approvals');
  bool get answers => flag('answers');
}

/// A Worker's configured model, as reported on `GET /managed/project-agent`.
class WorkerModelOption extends WireModel {
  WorkerModelOption.fromJson(super.value);
  String get id => string('id');
  String? get label => optionalString('label');
}

/// A Worker's configured speed tier, as reported on `GET /managed/project-agent`.
class WorkerSpeedOption extends WireModel {
  WorkerSpeedOption.fromJson(super.value);
  String? get id => optionalString('id');
  String? get label => optionalString('label');
}

/// A Worker's current model settings from `GET /managed/project-agent`.
/// Absent on older computers or when unavailable.
class WorkerModelSettings extends WireModel {
  WorkerModelSettings.fromJson(super.value);
  WorkerModelOption? get model => object('model', WorkerModelOption.fromJson);
  String? get reasoningEffort => optionalString('reasoningEffort');
  WorkerSpeedOption? get speed => object('speed', WorkerSpeedOption.fromJson);
  bool get editable => flag('editable');
  String? get reason => optionalString('reason');
}

/// Availability of a Project Agent lead or Worker reported by the host.
class ProjectAgentRoleAvailability extends WireModel {
  ProjectAgentRoleAvailability.fromJson(super.value);
  bool get available => flag('available');
  String? get reason => optionalString('reason');
}

/// Lead eligibility reported on `GET /managed/project-agent`.
class ProjectAgentLeadEligibility extends WireModel {
  ProjectAgentLeadEligibility.fromJson(super.value);

  /// `agentkib`, `terminal`, `external`, or null.
  String? get executionSide => optionalString('executionSide');

  ProjectAgentRoleAvailability get availability =>
      object('availability', ProjectAgentRoleAvailability.fromJson) ??
      ProjectAgentRoleAvailability.fromJson(const {});

  /// Current runner's tool registration. `null` means unconfirmed — never ready.
  bool? get toolsReady =>
      json['toolsReady'] is bool ? json['toolsReady'] as bool : null;
}

/// Worker eligibility reported per Worker on `GET /managed/project-agent`.
class ProjectAgentWorkerEligibility extends WireModel {
  ProjectAgentWorkerEligibility.fromJson(super.value);

  /// `agentkib`, `terminal`, `external`, or null.
  String? get executionSide => optionalString('executionSide');

  /// Declared Worker actions (`send`, `queue`, `steer`, `stop`, `restart`) and
  /// whether each can currently run (`true`, `false`, or `null` = unconfirmed).
  Map<String, bool?> get actions {
    final raw = json['actions'];
    if (raw is! Map) return const {};
    return Map<String, bool?>.unmodifiable({
      for (final entry in raw.entries)
        if (entry.key is String)
          entry.key as String: entry.value is bool ? entry.value as bool : null,
    });
  }

  bool hasAction(String name) {
    final raw = json['actions'];
    return raw is Map && raw.containsKey(name);
  }

  ProjectAgentRoleAvailability get availability =>
      object('availability', ProjectAgentRoleAvailability.fromJson) ??
      ProjectAgentRoleAvailability.fromJson(const {});
}

/// A Worker's persisted role label and responsibility description.
class WorkerRole extends WireModel {
  WorkerRole.fromJson(super.value);
  String get label => string('label');
  String get description => string('description');

  /// `user` or `project-agent`.
  String get updatedBy => string('updatedBy');
  DateTime? get updatedAt => dateValue(json['updatedAt']);
  String get updatedAtRaw => string('updatedAt');
}

/// Payload for setting a Worker's role via `POST /managed/project-agent`.
class WorkerRoleInput {
  const WorkerRoleInput({required this.label, required this.description});
  final String label;
  final String description;
  JsonMap toJson() => {'label': label, 'description': description};
}

/// One recorded Worker role edit (oldest first in [ProjectAgent.roleChanges]).
class WorkerRoleChange extends WireModel {
  WorkerRoleChange.fromJson(super.value);
  String get workerSessionId => string('workerSessionId');

  /// Saved label, or null when the role was cleared.
  String? get roleLabel => optionalString('roleLabel');

  /// `user` or `project-agent`.
  String get updatedBy => string('updatedBy');
  DateTime? get updatedAt => dateValue(json['updatedAt']);
  String get updatedAtRaw => string('updatedAt');
}

class ProjectAgentWorker extends WireModel {
  ProjectAgentWorker.fromJson(super.value);
  String get name => string('name');
  String get sessionId => string('sessionId');
  String get status => string('status', 'unavailable');

  /// Whether a turn runs that this phone can stop from the Project Agent
  /// page. Computers before it do not say: it is then not offered.
  bool get stopEnabled {
    final stopAction = eligibility?.hasAction('stop') == true
        ? eligibility!.actions['stop']
        : null;
    if (stopAction != null) return stopAction;
    return flag('stopEnabled');
  }

  /// Distinguishes an absent `stopEnabled` field (`null`) from explicit `false`.
  bool? get stopEnabledFlag =>
      json['stopEnabled'] is bool ? json['stopEnabled'] as bool : null;

  String? get title => optionalString('title');
  DateTime? get lastReportAt => dateValue(json['lastReportAt']);

  /// The Worker's configured role, when set.
  WorkerRole? get role => object('role', WorkerRole.fromJson);

  /// Host-reported execution side, action availability, and blocking reason.
  ProjectAgentWorkerEligibility? get eligibility =>
      object('eligibility', ProjectAgentWorkerEligibility.fromJson);

  /// The host's current Worker model settings, when available.
  WorkerModelSettings? get settings =>
      object('settings', WorkerModelSettings.fromJson);
}

class ProjectAgentReview extends WireModel {
  ProjectAgentReview._(super.value);
  String get exchange => string('exchange');
  String get subject => string('subject');
  String get author => string('author');
  String get reviewer => string('reviewer');
  String? get authorSessionId => optionalString('authorSessionId');
  String? get reviewerSessionId => optionalString('reviewerSessionId');
  int get round => json['round']! as int;
  int get maxRounds => json['maxRounds']! as int;
  String get waitingFor => string('waitingFor');
  String get status => string('status');
  DateTime get createdAt => dateValue(json['createdAt'])!;

  static ProjectAgentReview? _decode(Object? value) {
    if (value is! Map<String, Object?> ||
        ![
          'exchange',
          'subject',
          'author',
          'reviewer',
          'waitingFor',
        ].every((key) => value[key] is String) ||
        !const {
          'reviewing',
          'fixing',
          'waiting-limit',
          'paused',
        }.contains(value['status']) ||
        value['createdAt'] is! String ||
        dateValue(value['createdAt']) == null) {
      return null;
    }
    final round = value['round'];
    final maxRounds = value['maxRounds'];
    if (round is! int ||
        maxRounds is! int ||
        (maxRounds != 2 && maxRounds != 3) ||
        round < 0 ||
        round > maxRounds) {
      return null;
    }
    return ProjectAgentReview._(value);
  }
}

class ProjectAgentNotice {
  const ProjectAgentNotice({required this.text, required this.expiresAt});

  final String text;
  final DateTime expiresAt;

  static ProjectAgentNotice? _decode(Object? value) {
    if (value is! Map<String, Object?>) return null;
    final text = value['text'];
    final expires = value['expiresAt'];
    if (text is! String ||
        text.trim().isEmpty ||
        expires is! int ||
        expires <= 0 ||
        expires > 8640000000000000) {
      return null;
    }
    return ProjectAgentNotice(
      text: text,
      expiresAt: DateTime.fromMillisecondsSinceEpoch(expires, isUtc: true),
    );
  }
}

class ProjectAgent extends WireModel {
  ProjectAgent.fromJson(super.value);
  String get sessionId => string('sessionId');
  bool get paused => flag('paused');
  bool get recovering => paused && flag('recovering');
  String? get reason => optionalString('reason');
  ProjectAgentScope get scope =>
      object('scope', ProjectAgentScope.fromJson) ??
      ProjectAgentScope.fromJson(const {});
  int get pendingReports => optionalInt('pendingReports') ?? 0;

  /// Worker role edits, oldest first. `null` on hosts without role editing.
  List<WorkerRoleChange>? get roleChanges =>
      json.containsKey('roleChanges') && json['roleChanges'] != null
      ? list('roleChanges', (v) => WorkerRoleChange.fromJson(jsonObject(v)))
      : null;

  List<ProjectAgentReview> get reviews {
    final value = json['reviews'];
    if (value is! List) return const [];
    return value.map(ProjectAgentReview._decode).nonNulls.toList();
  }

  ProjectAgentNotice? get notice => ProjectAgentNotice._decode(json['notice']);

  List<ProjectAgentWorker> get workers =>
      list('workers', (v) => ProjectAgentWorker.fromJson(jsonObject(v)));
}

/// `GET /managed/project-agent`: the Project Agent a conversation is, or
/// null, and whether it could be one. Older computers do not say; it is
/// then offered.
class ProjectAgentStatus extends WireModel {
  ProjectAgentStatus.fromJson(super.value);
  ProjectAgent? get lead => object('lead', ProjectAgent.fromJson);
  bool get capable => json['capable'] != false;

  /// Structured lead eligibility (`executionSide`, `availability`, `toolsReady`).
  ProjectAgentLeadEligibility? get eligibility =>
      object('eligibility', ProjectAgentLeadEligibility.fromJson);

  /// Prefers [eligibility.availability.available], falling back to [capable] on
  /// older hosts.
  bool get leadAvailable => eligibility?.availability.available ?? capable;
}

/// One visible session in the lead's execution project returned by
/// `GET /managed/project-agent?operation=lead-assignment-options`.
class ProjectAgentAssignmentCandidate extends WireModel {
  ProjectAgentAssignmentCandidate.fromJson(super.value) {
    final id = json['sessionId'];
    if (id is! String || id.isEmpty) {
      throw const FormatException('Invalid assignment candidate sessionId');
    }
    final rawReason = json['reason'];
    if (rawReason != null && rawReason is! String) {
      throw const FormatException('Invalid assignment candidate reason');
    }
    final rawAssigned = json['assigned'];
    if (rawAssigned != null && rawAssigned is! bool) {
      throw const FormatException('Invalid assignment candidate assigned');
    }
    if (json['eligibility'] != null) {
      ProjectAgentWorkerEligibility.fromJson(jsonObject(json['eligibility']));
    }
  }

  String get sessionId => string('sessionId');
  String? get agent => switch (json['agent']) {
    final String value when value.trim().isNotEmpty => value,
    _ => null,
  };
  String? get reason => optionalString('reason');
  bool get assigned => flag('assigned');
  bool get selectable => !assigned && reason == null;
  ProjectAgentWorkerEligibility? get eligibility =>
      object('eligibility', ProjectAgentWorkerEligibility.fromJson);
}

/// Response from `GET /managed/project-agent?operation=lead-assignment-options`.
class ProjectAgentAssignmentOptions extends WireModel {
  ProjectAgentAssignmentOptions.fromJson(super.value) {
    if (json['capable'] is! bool) {
      throw const FormatException('Invalid assignment options capable');
    }
    final rawRemaining = json['remaining'];
    if (rawRemaining is! int || rawRemaining < 0) {
      throw const FormatException('Invalid assignment options remaining');
    }
    final rawReason = json['reason'];
    if (rawReason != null && rawReason is! String) {
      throw const FormatException('Invalid assignment options reason');
    }
    if (json['eligibility'] != null) {
      ProjectAgentLeadEligibility.fromJson(jsonObject(json['eligibility']));
    }
    final rawCandidates = json['candidates'];
    if (rawCandidates is! List) {
      throw const FormatException('Invalid assignment options candidates');
    }
    for (final item in rawCandidates) {
      ProjectAgentAssignmentCandidate.fromJson(jsonObject(item));
    }
  }

  bool get capable => json['capable'] as bool;
  int get remaining => json['remaining'] as int;
  String? get reason => optionalString('reason');
  ProjectAgentLeadEligibility? get eligibility =>
      object('eligibility', ProjectAgentLeadEligibility.fromJson);
  List<ProjectAgentAssignmentCandidate> get candidates => list(
    'candidates',
    (v) => ProjectAgentAssignmentCandidate.fromJson(jsonObject(v)),
  );
}

/// Confirmed response from
/// `POST /managed/project-agent?operation=lead-assign-workers`.
class ProjectAgentAssignWorkersResult extends ProjectAgentStatus {
  ProjectAgentAssignWorkersResult.fromJson(super.value) : super.fromJson();

  String? get controlOutcome => optionalString('controlOutcome');
}

/// Maximum number of Workers accepted in one assignment request.
const projectAgentMaxWorkers = 10;

/// Whether a paired device's grants allow submitting `lead-assign-workers`
/// (read-only devices may still inspect candidates via `lead-assignment-options`).
bool mayAssignProjectAgentWorkers(Access? access, {ProjectAgent? lead}) {
  final device = access?.device;
  if (access?.approved != true ||
      access?.supportsProjectAgentAssignment != true ||
      device == null) {
    return false;
  }
  if (device.accessMode != 'full' ||
      !device.send ||
      !device.manage ||
      !device.advancedControl ||
      !device.settings) {
    return false;
  }
  if (lead != null && lead.scope.approvals.isNotEmpty && !device.approve) {
    return false;
  }
  return true;
}

/// The catalog's view of a conversation's execution: its status, such as
/// `running`, `awaiting-approval`, `waiting-input` or `idle`, and where it
/// runs (`agentkib`, `terminal` or `external`). For display only; controls
/// follow the conversation's live state.
class SessionContinuation extends WireModel {
  SessionContinuation.fromJson(super.value);
  String get status => string('status');
  String? get executionLocation => optionalString('executionLocation');
  String? get ownershipReason => optionalString('ownershipReason');
  String? get reason => optionalString('reason');
}

/// A turn that a client outside AgentKib, such as the Codex app or CLI, runs
/// now. For display only: it grants and blocks nothing.
class ExternalTurn extends WireModel {
  ExternalTurn.fromJson(super.value);
  String get status => string('status');
  bool get running => status == 'running';
  DateTime? get startedAt => dateValue(json['startedAt']);
}

class WorkspaceSummary extends WireModel {
  WorkspaceSummary.fromJson(super.value);
  WorkspaceSummary._fromFrozen(super.json) : super._fromFrozen();
  String get id => string('id');
  String get name => string('name');
  String get path => string('path');

  /// 工作区的 git 检出；旧 host 不带该字段时返回 null。
  CatalogCheckout? get checkout => object('checkout', CatalogCheckout.fromJson);
}

/// One workspace/agent scope that still needs verification during a partial
/// catalog read (`ConversationCatalog.incompleteSources`).
class IncompleteSessionSource extends WireModel {
  IncompleteSessionSource.fromJson(super.value);
  String get workspaceId => string('workspaceId');
  String get agent => string('agent');
  bool get progressOnly => json['progressOnly'] == true;
}

/// Registered source-level failure projected onto a workspace visible to this
/// device (`ConversationCatalog.sourceIssues`).
class ConversationCatalogSourceIssue extends WireModel {
  ConversationCatalogSourceIssue.fromJson(super.value);
  String get workspaceId => string('workspaceId');
  String get agent => string('agent');
  List<String> get reasons => List<String>.unmodifiable(
    strings('reasons').where(
      (reason) =>
          reason.isNotEmpty &&
          reason !=
              AgentKibRemoteContract.remoteErrorCodes['antigravityAcpDisabled'],
    ),
  );
}

class ConversationCatalog extends WireModel {
  ConversationCatalog.fromJson(super.value) : _updatedSessions = null;
  ConversationCatalog._withRows(super.json, this._updatedSessions)
    : super._fromFrozen();
  final List<SessionSummary>? _updatedSessions;
  late final List<SessionSummary> _sessions =
      _updatedSessions ??
      list('sessions', (row) => SessionSummary._fromFrozen(_row(row)));

  /// Keeps immutable rows and other catalog fields when a stream updates the session rows.
  ConversationCatalog withSessionRows(List<SessionSummary> rows) {
    final sessions = List<SessionSummary>.unmodifiable(rows);
    return ConversationCatalog._withRows(
      Map.unmodifiable({
        ...json,
        'sessions': List<JsonMap>.unmodifiable(sessions.map((row) => row.json)),
      }),
      sessions,
    );
  }

  late final List<WorkspaceSummary>? _workspaces =
      json.containsKey('workspaces')
      ? list('workspaces', (row) => WorkspaceSummary._fromFrozen(_row(row)))
      : null;
  List<SessionSummary> get sessions => _sessions;
  List<WorkspaceSummary>? get workspaces => _workspaces;

  static JsonMap _row(Object? value) {
    if (value is! JsonMap) {
      throw const FormatException('Expected a catalog row');
    }
    return value;
  }

  /// Materializes the typed rows before a catalog crosses from a worker isolate.
  void prepareRows() {
    _sessions;
    _workspaces;
  }

  bool get indexEnabled => flag('indexEnabled');

  /// False while one or more visible source scopes still need verification.
  /// Absent (`null`) on older hosts.
  bool? get complete =>
      json['complete'] is bool ? json['complete'] as bool : null;

  /// Scopes whose cached rows may be retained during partial/background refreshes.
  List<IncompleteSessionSource> get incompleteSources => list(
    'incompleteSources',
    (v) => IncompleteSessionSource.fromJson(jsonObject(v)),
  );

  /// Hosts without the optional hint and unscoped gaps are not scan progress.
  bool get hasOnlyScanProgress {
    if (complete != false) return false;
    final sources = incompleteSources;
    return sources.isNotEmpty && sources.every((source) => source.progressOnly);
  }

  /// Registered failures for workspace sources visible to this device.
  List<ConversationCatalogSourceIssue> get sourceIssues => List.unmodifiable(
    list(
      'sourceIssues',
      (v) => ConversationCatalogSourceIssue.fromJson(jsonObject(v)),
    ).where((issue) => issue.reasons.isNotEmpty),
  );
}

typedef ConversationBlockIdentity = ({
  String scope,
  String message,
  int index,
  String kind,
});

final _conversationBlockToken = RegExp(r'^[A-Za-z0-9_-]{22}$');

String? conversationBlockSourceScope(Object? value) =>
    value is String && _conversationBlockToken.hasMatch(value) ? value : null;

ConversationBlockIdentity? conversationBlockIdentity(Object? value) {
  if (value is! Map) return null;
  final scope = value['scope'];
  final message = value['message'];
  final index = value['index'];
  final kind = value['kind'];
  if (scope is! String ||
      !_conversationBlockToken.hasMatch(scope) ||
      message is! String ||
      !_conversationBlockToken.hasMatch(message) ||
      index is! int ||
      index < 0 ||
      index > 9007199254740991 ||
      (kind != 'text' && kind != 'tool-use')) {
    return null;
  }
  return (scope: scope, message: message, index: index, kind: kind as String);
}

class ConversationItem extends WireModel {
  ConversationItem.fromJson(super.value);
  String get id => string('id');
  String get kind => string('kind');

  /// Host-verified request ID of the user input represented by this row.
  late final String? clientUserMessageId = _correlationId(
    json[_inputCorrelation['eventField']],
  );
  String? get turnId => optionalString('turn_id');
  String? get messagePhase => optionalString('message_phase');
  String get content => string('content');
  String? get toolName => optionalString('tool_name');
  String? get toolStatus => optionalString('tool_status');
  int? get durationMs => optionalInt('duration_ms');
  int get attachmentCount => integer('attachment_count');
  bool get truncated => flag('truncated');
  bool get ephemeral => flag('ephemeral');
  late final ConversationBlockIdentity? blockIdentity =
      switch (conversationBlockIdentity(json['block_identity'])) {
        final identity?
            when identity.kind == 'text' && kind == 'agent-message' ||
                identity.kind == 'tool-use' && kind == 'tool-summary' =>
          identity,
        _ => null,
      };

  /// An old host omits the field. A host that reports a missing proof
  /// explicitly keeps this item out of history.
  bool get activityOnly =>
      ephemeral && json.containsKey('block_identity') && blockIdentity == null;
  DateTime? get timestamp => dateValue(json['timestamp']);

  /// 结构化工具详情（`tool-summary` 项携带）。旧 host 不带该字段时返回 null，
  /// 上层沿用旧的工具名/状态折叠路径。
  ConversationToolDetail? get tool =>
      object('tool', ConversationToolDetail.fromJson);

  /// 每轮用时/结果元数据，由该轮任意一项携带；缺失时返回 null。
  ConversationTurnMeta? get turnMeta =>
      object('turn_meta', ConversationTurnMeta.fromJson);

  /// 历史提问与用户回答（Claude `AskUserQuestion` 等），缺失时返回 null。
  ConversationQuestionnaire? get questionnaire =>
      object('questionnaire', ConversationQuestionnaire.fromJson);

  /// 上下文压缩分界线事件（`kind == 'compaction-boundary'`）。
  bool get isCompactionBoundary =>
      kind ==
      (AgentKibRemoteContract
              .remoteConversationEvents['compactionBoundary']!['kind']
          as String);

  /// 压缩触发来源：`auto`、`manual` 或 `unknown`；非分界线事件为 null。
  String? get compactionTrigger => optionalString('compaction_trigger');

  /// 经由 AgentKib 正式投递的 Worker 汇报结构化展示数据；缺失时必须视为普通消息。
  WorkerReportView? get workerReports =>
      object('worker_reports', WorkerReportView.fromJson);

  /// 纯终端输出消息，按原文等宽展示而不做 Markdown 解析。
  bool get cliOutput => flag('cli_output');

  /// The images the message carries. Event pages only name them; each is read
  /// on its own through [AgentKibClient.sessionImage].
  List<ConversationImage> get images =>
      list('images', (value) => ConversationImage.fromJson(jsonObject(value)));

  /// Structured attachments sent with a `user-message` (images and files).
  /// Older hosts omit this field, returning an empty list.
  List<ConversationSentAttachment> get attachments => list(
    'attachments',
    (value) => ConversationSentAttachment.fromJson(jsonObject(value)),
  );
}

/// One attachment carried on a sent `user-message` (`user-message.attachments`).
class ConversationSentAttachment extends WireModel {
  ConversationSentAttachment.fromJson(super.value);

  String get name => string('name');

  /// `'image'` or `'file'`.
  String get kind => string('kind', 'file');
  String get mimeType => string('mimeType');
  int get size => integer('size');
  bool get available => flag('available');
  String? get imageId => optionalString('imageId');
}

/// Worker 汇报中等待处理的审批或提问条目。
class WorkerReportWaitingItem extends WireModel {
  WorkerReportWaitingItem.fromJson(super.value);

  /// `command`、`file-change`、`question` 或 `other`。
  String get kind => string('kind');
  String get summary => string('summary');
  String? get detail => optionalString('detail');
}

/// 单条 Worker 汇报事件，字段与 runtime-protocol 的 `WorkerReportPart` 对齐。
class WorkerReportPart extends WireModel {
  WorkerReportPart.fromJson(super.value);

  String get kind => string('kind');
  String get workerSessionId => string('workerSessionId');
  String get workerName => string('workerName');
  String get agent => string('agent');
  String? get workerRoleLabel => optionalString('workerRoleLabel');
  DateTime? get occurredAt => dateValue(json['occurredAt']);
  String get occurredAtRaw => string('occurredAt');
  bool get requiresUser => flag('requiresUser');
  String? get outcome => optionalString('outcome');
  int? get durationMs => optionalInt('durationMs');
  String? get reply => optionalString('reply');
  bool get replyTruncated => flag('replyTruncated');
  bool? get delegable =>
      json['delegable'] is bool ? json['delegable'] as bool : null;
  List<WorkerReportWaitingItem> get waitingItems => list(
    'waitingItems',
    (v) => WorkerReportWaitingItem.fromJson(jsonObject(v)),
  );
  String? get reasonCode => optionalString('reasonCode');
  DateTime? get resetAt => dateValue(json['resetAt']);
  DateTime? get autoContinueAt => dateValue(json['autoContinueAt']);
  JsonMap? get meta => json['meta'] == null ? null : jsonObject(json['meta']);

  DateTime? get retryAt => dateValue(meta?['retryAt']);
  String? get limitKind =>
      meta?['limitKind'] is String ? meta!['limitKind'] as String : null;
  String? get interruptedBy => meta?['interruptedBy'] is String
      ? meta!['interruptedBy'] as String
      : null;
  bool get interveningExternalTurns =>
      meta?['interveningExternalTurns'] == true;
  String? get operation =>
      meta?['operation'] is String ? meta!['operation'] as String : null;
}

/// 附着在 `user-message` 上的正式 Worker 汇报视图，对应 `worker_reports`。
class WorkerReportView extends WireModel {
  WorkerReportView.fromJson(super.value);

  String get reportId => string('reportId');
  bool get omittedDetails => flag('omittedDetails');
  List<WorkerReportPart> get parts =>
      list('parts', (v) => WorkerReportPart.fromJson(jsonObject(v)));
}

/// 历史提问的单个选项。
class QuestionnaireOption extends WireModel {
  QuestionnaireOption.fromJson(super.value);
  String get label => string('label');
  String? get description => optionalString('description');
  String? get preview => optionalString('preview');
}

/// 历史提问中用户提交的回答。
class QuestionnaireAnswer extends WireModel {
  QuestionnaireAnswer.fromJson(super.value);
  List<String> get selected => strings('selected');
  String? get custom => optionalString('custom');
  String? get preview => optionalString('preview');
  String? get notes => optionalString('notes');
}

/// 历史提问中的一道题。
class QuestionnaireQuestion extends WireModel {
  QuestionnaireQuestion.fromJson(super.value);
  String get id => string('id');
  String get question => string('question');
  String? get header => optionalString('header');
  bool get multiSelect => flag('multiSelect');
  List<QuestionnaireOption> get options =>
      list('options', (v) => QuestionnaireOption.fromJson(jsonObject(v)));
  QuestionnaireAnswer? get answer =>
      object('answer', QuestionnaireAnswer.fromJson);
}

/// `tool-summary` 携带的结构化问答记录，形状对齐 runtime-protocol 的
/// `ConversationQuestionnaire`。
class ConversationQuestionnaire extends WireModel {
  ConversationQuestionnaire.fromJson(super.value);

  /// `pending`、`answered` 或 `closed`。
  String get status => string('status');
  List<QuestionnaireQuestion> get questions =>
      list('questions', (v) => QuestionnaireQuestion.fromJson(jsonObject(v)));
  String? get imageQuestionId => optionalString('imageQuestionId');
}

/// An image a message carries, by the computer's id for it.
class ConversationImage extends WireModel {
  ConversationImage.fromJson(super.value);
  String get id => string('id');
  String? get mimeType => optionalString('mimeType');
  String? get name => optionalString('name');
}

/// The bytes of one message image, as the computer sends them.
class ConversationImageData extends WireModel {
  ConversationImageData.fromJson(super.value);
  String get mimeType => string('mimeType');

  /// Throws [FormatException] when the computer sent no valid image data.
  Uint8List get bytes => base64Decode(string('base64'));
}

/// 工具详情里的一个显示位置：工作区内为相对路径，家目录下为 `~/…`。
class ConversationToolLocation extends WireModel {
  ConversationToolLocation.fromJson(super.value);
  String get path => string('path');
  int? get line => optionalInt('line');
}

/// `tool.content` 的一个条目，按 `type` 键分发为 text/terminal/diff 三态。
/// 未知 type 由 [fromJson] 返回 null，交由上层忽略（与 TS 一致）。
abstract class ConversationToolContent extends WireModel {
  ConversationToolContent._(super.value);
  bool get truncated => flag('truncated');

  static ConversationToolContent? fromJson(JsonMap value) {
    switch (value['type']) {
      case 'text':
        return ConversationToolTextContent._(value);
      case 'terminal':
        return ConversationToolTerminalContent._(value);
      case 'diff':
        return ConversationToolDiffContent._(value);
      default:
        return null;
    }
  }
}

/// 文本内容：`label` 标注输入/输出（input|output），`text` 为文本正文。
class ConversationToolTextContent extends ConversationToolContent {
  ConversationToolTextContent._(super.value) : super._();
  String? get label => optionalString('label');
  String get text => string('text');
}

/// 终端内容：命令、输出末尾与退出码。`exit_code` 可为 null，`hasExitCode`
/// 用于区分「显式为 null」与「字段缺失」。
class ConversationToolTerminalContent extends ConversationToolContent {
  ConversationToolTerminalContent._(super.value) : super._();
  String? get command => optionalString('command');
  String? get output => optionalString('output');
  bool get hasExitCode => json.containsKey('exit_code');
  int? get exitCode => optionalInt('exit_code');
}

/// 差异内容：文件路径、变更类型与增删行数，含有界、已脱敏的预览。
class ConversationToolDiffContent extends ConversationToolContent {
  ConversationToolDiffContent._(super.value) : super._();
  String get path => string('path');
  String get change => string('change');
  String? get movePath => optionalString('move_path');
  int get added => integer('added');
  int get removed => integer('removed');
  String? get preview => optionalString('preview');
}

/// MCP 工具标识：`server · tool`。
class ConversationToolMcp extends WireModel {
  ConversationToolMcp.fromJson(super.value);
  String get server => string('server');
  String get tool => string('tool');
}

/// 子代理活动：动作与可选名称。
class ConversationToolAgent extends WireModel {
  ConversationToolAgent.fromJson(super.value);
  String get action => string('action');
  String? get name => optionalString('name');
}

/// `tool-summary` 项的结构化详情，形状对齐 ACP ToolCall。
class ConversationToolDetail extends WireModel {
  ConversationToolDetail.fromJson(super.value);
  String get kind => string('kind');
  String? get title => optionalString('title');
  List<ConversationToolLocation> get locations => list(
    'locations',
    (v) => ConversationToolLocation.fromJson(jsonObject(v)),
  );

  /// 解析 content 列表，忽略 type 未知（[ConversationToolContent.fromJson]
  /// 返回 null）的条目。
  List<ConversationToolContent> get content {
    final value = json['content'];
    if (value == null) return const [];
    if (value is! List) throw const FormatException('Invalid content');
    final parsed = <ConversationToolContent>[];
    for (final entry in value) {
      final item = ConversationToolContent.fromJson(jsonObject(entry));
      if (item != null) parsed.add(item);
    }
    return List.unmodifiable(parsed);
  }

  int? get children => optionalInt('children');
  ConversationToolMcp? get mcp => object('mcp', ConversationToolMcp.fromJson);
  ConversationToolAgent? get agent =>
      object('agent', ConversationToolAgent.fromJson);
  bool get truncated => flag('truncated');
}

/// 每轮用时/结果元数据：`duration_ms` 毫秒，`outcome` 为
/// completed|aborted|failed。
class ConversationTurnMeta extends WireModel {
  ConversationTurnMeta.fromJson(super.value);
  int? get durationMs => optionalInt('duration_ms');
  String? get outcome => optionalString('outcome');
}

class ConversationEventPage extends WireModel {
  ConversationEventPage.fromJson(super.value);
  List<ConversationItem> get events =>
      list('events', (v) => ConversationItem.fromJson(jsonObject(v)));
  String? get blockSourceScope =>
      conversationBlockSourceScope(json['block_source_scope']);

  String? get nextCursor => optionalString('next_cursor');
  List<String> get warnings => strings('warnings');
}

class Approval extends WireModel {
  Approval.fromJson(super.value);
  Object get requestId => wireId(json['requestId']);
  String get turnId => string('turnId');
  String get method => string('method');
  String? get toolName => optionalString('toolName');
  String? get cwd => optionalString('cwd');
  bool get supported => flag('supported');
  String? get unsupportedReason => optionalString('unsupportedReason');
  List<String> get availableDecisions => strings('availableDecisions');
  List<DecisionOption> get decisionOptions =>
      list('decisionOptions', (v) => DecisionOption.fromJson(jsonObject(v)));
  List<ApprovalOption> get options =>
      list('options', (v) => ApprovalOption.fromJson(jsonObject(v)));
  Object? get input => json['input'];
  Object? get command => json['command'];
  Object? get changes => json['changes'];
  Object? get context => json['context'];
  Object? get toolCall => json['toolCall'];
}

Object wireId(Object? value) {
  if (value is String || value is int) return value!;
  throw const FormatException('Invalid request identity');
}

class DecisionOption extends WireModel {
  DecisionOption.fromJson(super.value);
  String get id => string('id');
  String get label => string('label');
  String get scope => string('scope');
  Object? get decision => json['decision'];
}

class ApprovalOption extends WireModel {
  ApprovalOption.fromJson(super.value);
  String get optionId => string('optionId');
  String get name => string('name');
  String get kind => string('kind');
}

class UserQuestionRequest extends WireModel {
  UserQuestionRequest.fromJson(super.value);
  Object get requestId => wireId(json['requestId']);
  String get turnId => string('turnId');
  String? get method => optionalString('method');
  bool get supported => flag('supported');
  String? get unsupportedReason => optionalString('unsupportedReason');
  List<UserQuestion> get questions =>
      list('questions', (v) => UserQuestion.fromJson(jsonObject(v)));
}

class UserQuestion extends WireModel {
  UserQuestion.fromJson(super.value);
  String get id => string('id');
  String get question => string('question');
  String? get header => optionalString('header');
  bool get multiSelect => flag('multiSelect');
  bool get allowCustom => flag('allowCustom');
  bool get isSecret => flag('isSecret') || flag('secret');
  List<QuestionOption> get options =>
      list('options', (v) => QuestionOption.fromJson(jsonObject(v)));
}

class QuestionOption extends WireModel {
  QuestionOption.fromJson(super.value);
  String get label => string('label');
  String? get description => optionalString('description');
  String? get preview => optionalString('preview');
}

/// Maximum UTF-8 byte length for one question answer note.
const int maxAnswerNoteBytes = 8192;

/// Whether [value] (after trimming) fits within the host's note byte limit.
bool answerNoteWithinLimits(String value) =>
    utf8.encode(value.trim()).length <= maxAnswerNoteBytes;

/// Keeps only non-empty trimmed notes attached to a selected single-choice
/// option that has a non-empty preview. Returns null when nothing applies.
Map<String, String>? sanitizeAnswerNotes(
  UserQuestionRequest question,
  Map<String, List<String>> answers,
  Map<String, String>? answerNotes,
) {
  if (answerNotes == null || answerNotes.isEmpty) return null;
  final cleaned = <String, String>{};
  for (final q in question.questions) {
    if (q.multiSelect) continue;
    final raw = answerNotes[q.id];
    if (raw == null) continue;
    final trimmed = raw.trim();
    if (trimmed.isEmpty) continue;
    final selected = answers[q.id];
    if (selected == null || selected.length != 1) continue;
    final choice = selected.first;
    final option = q.options.where((o) => o.label == choice).firstOrNull;
    if (option == null || option.preview == null || option.preview!.isEmpty) {
      continue;
    }
    cleaned[q.id] = trimmed;
  }
  return cleaned.isEmpty ? null : Map<String, String>.unmodifiable(cleaned);
}

class LiveState extends WireModel {
  int? get sendAdmissionVersion => switch (json['sendAdmissionVersion']) {
    final int version => version,
    _ => null,
  };

  bool supportsSendAdmission(Access? access) {
    final version = _featureVersions['sendAdmissionVersion']!;
    return executionMode == 'claude-managed' &&
        (sendAdmissionVersion ?? 0) >= version &&
        (access?.sendAdmissionVersion ?? 0) >= version;
  }

  LiveState.fromJson(super.value);
  String get sessionId => string('sessionId');
  String get status => string('status');
  int get revision => integer('revision');
  String? get turnId => optionalString('turnId');
  String? get transcriptTurnId => optionalString('transcriptTurnId');
  String? get completedTurnId => optionalString('completedTurnId');
  String? get executionMode => optionalString('executionMode');
  bool get blockIdentityProjection => flag('blockIdentityProjection');
  bool get sendEnabled => flag('sendEnabled');
  bool get stopEnabled => flag('stopEnabled');
  bool get cancelling => flag('cancelling');
  String? get lastOutcome => optionalString('lastOutcome');
  String? get reason => optionalString('reason');
  String? get model => optionalString('model');
  String? get cliVersion => optionalString('cliVersion');
  String? get activity => optionalString('activity');

  /// New output can advance the revision while an insertion still targets the
  /// same active managed turn. The request keeps the revision it was created at.
  bool hasProgressForManagedClaudeSteer(ControlContext target) =>
      executionMode == 'claude-managed' &&
      status == 'running' &&
      activity != 'compacting' &&
      sessionId == target.sessionId &&
      target.turnId?.isNotEmpty == true &&
      turnId == target.turnId &&
      target.expectedRevision >= 0 &&
      target.expectedRevision < revision;

  bool matchesModelSettingsExecution(LiveState next) =>
      sessionId == next.sessionId &&
      json['runtimeBootId'] is String &&
      json['runtimeBootId'] == next.json['runtimeBootId'] &&
      executionMode == next.executionMode &&
      executionLocation == next.executionLocation &&
      ownershipReason == next.ownershipReason &&
      _executionOwner == next._executionOwner &&
      json['connectionGeneration'] == next.json['connectionGeneration'] &&
      status == next.status &&
      turnId == next.turnId;

  Object? get _executionOwner {
    final execution = json['execution'];
    return execution is Map ? execution['owner'] : null;
  }

  /// A narrower limit for the active execution route, if any.
  int? get messageTextLimitBytes => _messageTextLimit(json);

  /// Where the conversation runs: `agentkib`, `terminal`, or `external` when
  /// another client holds it, with the reason in [ownershipReason].
  String? get executionLocation => optionalString('executionLocation');
  String? get ownershipReason => optionalString('ownershipReason');

  /// Optional lease reason inside the session-state projection (`state.lease.reason`).
  String? get leaseReason {
    final state = json['state'];
    if (state is! Map) return null;
    final lease = state['lease'];
    return lease is Map && lease['reason'] is String
        ? lease['reason'] as String
        : null;
  }

  bool get isTerminalClaude =>
      executionMode == 'claude-follower' ||
      executionMode != 'claude-managed' &&
          (executionLocation == 'terminal' || json['terminalHandover'] is Map);

  bool get remoteTerminalHandoverAvailable {
    final handover = json['terminalHandover'];
    return executionMode == 'claude-follower' &&
        handover is Map &&
        handover['remoteAvailable'] == true;
  }

  /// The agent's own app (Codex, DeepSeek Harness) runs the conversation and
  /// this host follows it: messages and answers sent here reach that app.
  bool get followsExternalTurn =>
      executionLocation == 'external' &&
      const {'codex-follower', 'dsh-follower'}.contains(executionMode);

  /// The turn that the client holding the conversation runs now, when the
  /// computer can tell. Null while that client is idle or unknown.
  ExternalTurn? get externalTurn =>
      object('externalTurn', ExternalTurn.fromJson);
  String get streamText => string('streamText');
  bool get streamTextTruncated => flag('streamTextTruncated');
  List<Approval> get approvals =>
      list('approvals', (v) => Approval.fromJson(jsonObject(v)));
  List<UserQuestionRequest> get questions =>
      list('questions', (v) => UserQuestionRequest.fromJson(jsonObject(v)));

  List<PendingInteraction> get pendingInteractions {
    final value = json['pendingInteractions'];
    if (value is! List) return const [];
    return List.unmodifiable([
      for (final row in value)
        if (PendingInteraction.fromJson(row) case final PendingInteraction item)
          item,
    ]);
  }

  /// A descriptor may augment only the native request from this live state.
  PendingInteraction? interactionFor(
    InteractionKind kind,
    Object requestId,
    String turnId,
  ) {
    PendingInteraction? match;
    for (final item in pendingInteractions) {
      final binding = item.binding;
      if (item.kind != kind ||
          binding.requestId != requestId ||
          binding.turnId != turnId ||
          binding.sessionId != sessionId ||
          binding.runtimeBootId != json['runtimeBootId'] ||
          binding.revision != json['revision'] ||
          (json.containsKey('turnId') && binding.turnId != json['turnId'])) {
        continue;
      }
      if (match != null) return null;
      match = item;
    }
    return match;
  }

  SessionSettings? get settings => object('settings', SessionSettings.fromJson);
  LivePermission? get permission => json['permission'] is Map
      ? LivePermission.fromJson(jsonObject(json['permission']))
      : null;
  ContextUsage? get usage => object('usage', ContextUsage.fromJson);
  SessionGoal? get goal => object('goal', SessionGoal.fromJson);

  /// The agent's account met a usage limit; absent when nothing applies and
  /// from older computers.
  UsageLimit? get usageLimit => json['usageLimit'] is Map
      ? UsageLimit.fromJson(jsonObject(json['usageLimit']))
      : null;

  /// Queue schedule pause/recovery state projected by the host (PR #514).
  /// Absent on older computers or when no pause applies.
  SessionSchedule? get schedule => json['schedule'] is Map
      ? SessionSchedule.fromJson(jsonObject(json['schedule']))
      : null;

  LiveState merge(JsonMap patch) => LiveState.fromJson({...json, ...patch});
}

/// Queue schedule pause/recovery state projected on [LiveState.schedule] and
/// [SessionCapabilities.schedule].
class SessionSchedule extends WireModel {
  SessionSchedule.fromJson(super.value);

  bool get paused => flag('paused');
  String? get reason => optionalString('reason');

  /// Queue schedule revision. Distinct from [LiveState.revision]; mutations
  /// such as `queue-resume` still carry [LiveState.revision].
  int get revision => optionalInt('revision') ?? 0;

  /// True when queue dispatch is paused waiting for reconciliation of an
  /// unconfirmed turn outcome before resuming.
  bool get requiresReconcile => flag('requiresReconcile');
}

/// Picks the most current [SessionSchedule] across [live] and [capabilities].
/// When [live] explicitly carries `schedule: null`, it clears any stale
/// capability snapshot.
SessionSchedule? resolveSessionSchedule(
  LiveState? live,
  SessionCapabilities? capabilities,
) {
  final liveSchedule = live?.schedule;
  final matchingCaps =
      capabilities != null &&
          (live == null || capabilities.sessionId == live.sessionId)
      ? capabilities
      : null;
  final capSchedule = matchingCaps?.schedule;
  if (liveSchedule != null && capSchedule != null) {
    return capSchedule.revision > liveSchedule.revision
        ? capSchedule
        : liveSchedule;
  }
  if (liveSchedule != null) return liveSchedule;
  if (live != null &&
      live.json.containsKey('schedule') &&
      live.json['schedule'] == null) {
    return null;
  }
  return capSchedule;
}

/// A usage limit the session's agent met (`LiveState.usageLimit`). Unknown
/// [kind] and [manual] values read as null so a newer computer cannot break
/// the page.
class UsageLimit extends WireModel {
  UsageLimit.fromJson(super.value);
  static const kinds = {'five-hour', 'weekly', 'model', 'credits', 'quota'};
  static const manualReasons = {
    'reset-unknown',
    'reset-too-far',
    'repeated',
    'cancelled',
    'off',
    'stale',
    'restarted',
  };

  String? _known(String key, Set<String> values) {
    final value = json[key];
    return value is String && values.contains(value) ? value : null;
  }

  int? _time(String key) {
    final value = json[key];
    return value is num && value.isFinite ? value.toInt() : null;
  }

  String? get agent => json['agent'] is String ? json['agent'] as String : null;

  /// When the limit resets, in epoch milliseconds.
  int? get resetsAt => _time('resetsAt');
  String? get kind => _known('kind', kinds);
  String? get scope => json['scope'] is String ? json['scope'] as String : null;
  String get message =>
      json['message'] is String ? json['message'] as String : '';

  /// When AgentKib continues the session by itself; null when it will not.
  int? get continueAt => _time('continueAt');

  /// Why AgentKib does not continue by itself; `off` is the desktop setting
  /// that turns the automatic continue off.
  String? get manual => _known('manual', manualReasons);
  int get autoContinues => _time('autoContinues') ?? 0;
}

class ControlContext {
  const ControlContext({
    required this.sessionId,
    required this.bootId,
    required this.expectedRevision,
    this.turnId,
    this.requestId,
    LiveState? confirmedSettingsBinding,
  }) : _confirmedSettingsBinding = confirmedSettingsBinding;
  factory ControlContext.from(Access access, LiveState live) => ControlContext(
    sessionId: live.sessionId,
    bootId: access.bootId,
    expectedRevision: live.revision,
    turnId: live.turnId,
  );
  final String sessionId;
  final String bootId;
  final int expectedRevision;
  final String? turnId, requestId;
  final LiveState? _confirmedSettingsBinding;

  /// A bound settings ACK can be newer than the most recent streamed state.
  ControlContext withConfirmedSettingsRevision(
    int revision,
    LiveState binding,
  ) => ControlContext(
    sessionId: sessionId,
    bootId: bootId,
    expectedRevision: revision,
    turnId: turnId,
    requestId: requestId,
    confirmedSettingsBinding: binding,
  );

  bool acceptsObservedRevision(LiveState observed) {
    final binding = _confirmedSettingsBinding;
    if (binding == null) return observed.revision == expectedRevision;
    return binding.matchesModelSettingsExecution(observed) &&
        observed.revision >= binding.revision &&
        observed.revision <= expectedRevision;
  }

  bool allowsSteerProgress(LiveState observed) =>
      _confirmedSettingsBinding == null &&
      observed.hasProgressForManagedClaudeSteer(this);

  ControlContext withRequestId(String id) => ControlContext(
    sessionId: sessionId,
    bootId: bootId,
    expectedRevision: expectedRevision,
    turnId: turnId,
    requestId: id,
    confirmedSettingsBinding: _confirmedSettingsBinding,
  );
  JsonMap toJson() => {
    'sessionId': sessionId,
    'bootId': bootId,
    'expectedRevision': expectedRevision,
  };
}

class ControlResult extends WireModel {
  ControlResult.fromJson(super.value);
  bool get accepted => flag('accepted');
  String? get policyId => optionalString('policyId');
  String? get requestId => optionalString('requestId');
  String? get sessionId => optionalString('sessionId');

  /// Absent on older hosts. The native UUID may differ from the request ID.
  String? get nativeMessageId => _correlationId(json[_nativeMessageIdField]);

  /// Explicit null ends the preview wait without deciding dispatch outcome.
  bool get endsNativeMessageWait =>
      json.containsKey(_nativeMessageIdField) &&
      json[_nativeMessageIdField] == null;
  String? get sourceSessionId => optionalString('sourceSessionId');
  bool get reconciled => flag('reconciled');
  Object? get context => json['context'];
  LiveState? get live => object('live', LiveState.fromJson);
}

class ControlReceipt extends WireModel {
  ControlReceipt.fromJson(super.value);
  bool get found => flag('found');
  String get requestId => string('requestId');
  String? get sessionId => optionalString('sessionId');
  String? get workspaceId => optionalString('workspaceId');
  String? get status => optionalString('status');
  String? get operation => optionalString('operation');
  String? get turnId => optionalString('turnId');
  String? get runtimeBootId => optionalString('runtimeBootId');
  int? get expectedRevision => optionalInt('expectedRevision');
  bool get completionObserved => flag('completionObserved');
  ControlResult? get ack => object('ack', ControlResult.fromJson);
  bool get isLegacyPrepared =>
      found &&
      status == 'not-dispatched' &&
      string('recovery') == 'legacy-prepared' &&
      json['completionObserved'] == false;
}

class FeatureAvailability extends WireModel {
  FeatureAvailability.fromJson(super.value);
  bool get available => flag('available');
  String? get reason => optionalString('reason');

  // Hosts before per-kind support report one capability for both types.
  bool get allowsImageAttachment =>
      available &&
      (json['attachmentKinds'] == null || _allowsAttachmentKind('image'));
  bool get allowsFileAttachment =>
      available &&
      (json['attachmentKinds'] == null || _allowsAttachmentKind('files'));

  bool _allowsAttachmentKind(String kind) {
    final kinds = json['attachmentKinds'];
    return kinds is Map && kinds[kind] == true;
  }
}

class SessionCapabilities extends WireModel {
  SessionCapabilities.fromJson(super.value);
  String get sessionId => string('sessionId');
  String get executionMode => string('executionMode');
  String get status => string('status');
  String? get reason => optionalString('reason');
  Map<String, FeatureAvailability> get features => Map.unmodifiable(
    jsonObject(
      json['features'] ?? const <String, Object?>{},
    ).map((k, v) => MapEntry(k, FeatureAvailability.fromJson(jsonObject(v)))),
  );
  bool allows(String feature) => features[feature]?.available ?? false;

  static final String _stopPausesQueueFeature =
      jsonObject(
        AgentKibRemoteContract.remoteCapabilities['session'],
      )['stopPausesQueue']
          as String;

  /// Compatibility: Older hosts omit the stop-pauses-queue feature.
  bool get stopPausesQueue => allows(_stopPausesQueueFeature);

  /// The Provider's queue registration. Old hosts may omit it.
  List<String>? get queueActions {
    final provider = json['provider'];
    if (provider is! Map || !provider.containsKey('queue')) return null;
    final queue = provider['queue'];
    final actions = queue is Map ? queue['actions'] : null;
    return actions is List
        ? List<String>.unmodifiable(actions.whereType<String>())
        : const [];
  }

  /// Queue schedule pause/recovery state echoed on capability reads.
  SessionSchedule? get schedule => json['schedule'] is Map
      ? SessionSchedule.fromJson(jsonObject(json['schedule']))
      : null;

  /// CLI 上报的命令目录（`commands`，可能缺失）。每个元素都包成一个宽容的
  /// [ClaudeCommandEntry]：对 null 或类型错误的元素也不抛异常（与 TS 一致，保留
  /// 畸形条目，好让更严格的拒绝规则仍然生效）。
  List<ClaudeCommandEntry> get commands {
    final value = json['commands'];
    if (value is! List) return const [];
    return List.unmodifiable(value.map(ClaudeCommandEntry.new));
  }
}

/// Observed permission mode reported by the host on [LiveState.permission].
class LivePermission extends WireModel {
  LivePermission.fromJson(super.value);
  String? get mode => optionalString('mode');
  bool get previous => flag('previous');
  bool get possiblyAuto => flag('possiblyAuto');
}

class NamedOption extends WireModel {
  NamedOption.fromJson(super.value);
  String get id => string('id');
  String get name => string('name', id);
  String? get description => optionalString('description');

  /// Host-reported availability for this option; defaults to true when absent.
  bool get available => json['available'] != false;
}

class ModelOption extends NamedOption {
  ModelOption.fromJson(super.value) : super.fromJson();
  List<String> get efforts => strings('efforts');
  List<String> get serviceTierIds => strings('serviceTierIds');
  String? get resolvedModel => optionalString('resolvedModel');
  String? get defaultEffort => optionalString('defaultEffort');
}

class ManagedOptions extends WireModel {
  ManagedOptions.fromJson(super.value);
  bool get available => flag('available');
  int? get messageTextLimitBytes => _messageTextLimit(json);
  SessionCreationCapabilities? get create => switch (json['provider']) {
    {'create': final Map<Object?, Object?> create} =>
      SessionCreationCapabilities.fromJson(jsonObject(create)),
    _ => null,
  };
  List<NamedOption> get policies =>
      list('policies', (v) => NamedOption.fromJson(jsonObject(v)));
  String? get reason => optionalString('reason');
  String? get cliVersion => optionalString('cliVersion');
  List<ModelOption> get models =>
      list('models', (v) => ModelOption.fromJson(jsonObject(v)));
  List<WorkspaceSummary> get workspaces =>
      list('workspaces', (v) => WorkspaceSummary.fromJson(jsonObject(v)));
  List<NamedOption> get permissionModes =>
      list('permissionModes', (v) => NamedOption.fromJson(jsonObject(v)));

  /// DeepSeek Harness's Agent presets, chosen only when a session starts.
  List<AgentPreset> get agentPresets =>
      list('agentPresets', (v) => AgentPreset.fromJson(jsonObject(v)));
}

class SessionCreationCapabilities extends WireModel {
  SessionCreationCapabilities.fromJson(super.value);
  bool get workspaceScoped => string('catalogScope') == 'workspace';
  bool? get withFirstMessage => switch (string('mode')) {
    'with-first-message' => true,
    'empty' => false,
    _ => null,
  };
  bool? get attachments => _boolean('attachments');
  bool? get permissionPicker => _boolean('permissionPicker');
  bool? get modelPicker => _boolean('modelPicker');
  bool? get agentPresets => _boolean('agentPresets');

  bool? _boolean(String key) {
    final value = json[key];
    return value is bool ? value : null;
  }
}

/// One of DeepSeek Harness's Agent presets. A preset DSH ships has no [name];
/// the app names it as DSH's own window does.
class AgentPreset extends WireModel {
  AgentPreset.fromJson(super.value);
  String get id => string('id');
  String? get name => optionalString('name');
  String? get description => optionalString('description');
  bool get isDefault => flag('isDefault');

  /// Why DSH could not load the preset; it cannot be chosen.
  String? get broken => optionalString('broken');
}

class ManagedInspection extends WireModel {
  ManagedInspection.fromJson(super.value);
  String get sessionId => string('sessionId');
  bool get available => flag('available');
  String? get reason => optionalString('reason');
  String? get handoffFingerprint => optionalString('handoffFingerprint');
}

class SettingValues extends WireModel {
  SettingValues.fromJson(super.value);
  String? get modelId => optionalString('modelId');
  String? get effort => optionalString('effort');
  String? get mode => optionalString('mode');
  String? get policyId => optionalString('policyId');
  String? get serviceTierId => optionalString('serviceTierId');
  String? get permissionMode => optionalString('permissionMode');
}

class SessionSettings extends WireModel {
  SessionSettings.fromJson(super.value);
  String get sessionId => string('sessionId');
  bool get available => flag('available');
  String? get reason => optionalString('reason');
  int get revision => integer('revision');
  String? get applicationStatus => optionalString('applicationStatus');
  SettingValues get current =>
      object('current', SettingValues.fromJson) ?? SettingValues.fromJson({});
  SettingValues? get selected => object('selected', SettingValues.fromJson);
  SettingValues get defaults =>
      object('defaults', SettingValues.fromJson) ?? SettingValues.fromJson({});
  Map<String, FeatureAvailability> get writable => Map.unmodifiable(
    jsonObject(
      json['writable'] ?? const <String, Object?>{},
    ).map((k, v) => MapEntry(k, FeatureAvailability.fromJson(jsonObject(v)))),
  );
  SettingsOptions get options =>
      object('options', SettingsOptions.fromJson) ??
      SettingsOptions.fromJson({});
  ContextUsage? get usage => object('usage', ContextUsage.fromJson);
}

class SettingsOptions extends WireModel {
  SettingsOptions.fromJson(super.value);
  List<ModelOption> get models =>
      list('models', (v) => ModelOption.fromJson(jsonObject(v)));
  List<NamedOption> get policies =>
      list('policies', (v) => NamedOption.fromJson(jsonObject(v)));
  List<NamedOption> get serviceTiers =>
      list('serviceTiers', (v) => NamedOption.fromJson(jsonObject(v)));
  List<NamedOption> get permissionModes =>
      list('permissionModes', (v) => NamedOption.fromJson(jsonObject(v)));
  List<NamedOption> get collaborationModes =>
      list('collaborationModes', (v) => NamedOption.fromJson(jsonObject(v)));
}

class ContextUsage extends WireModel {
  ContextUsage.fromJson(super.value);
  bool get available => flag('available');
  String? get state => optionalString('state');
  String? get reason => optionalString('reason');
  int? get usedTokens => optionalInt('usedTokens');
  int? get totalTokens => optionalInt('totalTokens');
  int? get contextWindow => optionalInt('contextWindow');
  int? get reportGeneration => optionalInt('reportGeneration');
  int? get reportId => optionalInt('reportId');
  double? get percent => decimal('percent');
}

class SessionQueue extends WireModel {
  SessionQueue.fromJson(super.value);
  String? get sessionId => optionalString('sessionId');
  List<QueueItem> get data =>
      list('data', (v) => QueueItem.fromJson(jsonObject(v)));
  List<QueueItem> get items => data;
  bool get paused => flag('paused');
  bool get requiresResume => flag('requiresResume');
  String? get reason => optionalString('reason');
}

class QueueItem extends WireModel {
  QueueItem.fromJson(super.value);
  String get id => string('id');
  String get status => string('status', 'pending');
  String get text => string('text');
  bool get hasAttachments => flag('hasAttachments');
  List<String> get attachmentIds => strings('attachmentIds');
  bool get containsAttachments => hasAttachments || attachmentIds.isNotEmpty;

  /// An item's explicit capability can narrow the session's controls.
  /// Old snapshots may not supply per-item rules.
  FeatureAvailability? action(String key) {
    final actions = json['actions'];
    if (actions is! Map || !actions.containsKey(key)) return null;
    final availability = actions[key];
    return FeatureAvailability.fromJson(
      availability is Map ? jsonObject(availability) : const {},
    );
  }
}

class SessionGoal extends WireModel {
  SessionGoal.fromJson(super.value);
  String get objective => string('objective');
  String get status => string('status');
  int? get tokenBudget => optionalInt('tokenBudget');
  int? get tokensUsed => optionalInt('tokensUsed');
  int? get elapsedMs => optionalInt('elapsedMs');

  /// 按轮次限制目标的 Agent（DeepSeek Harness）已开始和允许的轮次。
  GoalRounds? get rounds => object('rounds', GoalRounds.fromJson);

  /// 目标受阻的原因，Agent 自己的说法。
  String? get detail => optionalString('detail');
}

class GoalRounds extends WireModel {
  GoalRounds.fromJson(super.value);
  int get used => integer('used');
  int get limit => integer('limit');
}

class SessionGoalState extends WireModel {
  SessionGoalState.fromJson(super.value);
  String get sessionId => string('sessionId');
  bool get available => flag('available');
  String? get reason => optionalString('reason');
  int get revision => integer('revision');

  /// 目标按轮次限制（`budget: "rounds"`），不接受 token 预算；缺省时按 token。
  bool get boundedByRounds => optionalString('budget') == 'rounds';
  SessionGoal? get goal => object('goal', SessionGoal.fromJson);
  Map<String, FeatureAvailability> get actions => Map.unmodifiable(
    jsonObject(
      json['actions'] ?? const <String, Object?>{},
    ).map((k, v) => MapEntry(k, FeatureAvailability.fromJson(jsonObject(v)))),
  );
}

class SessionResources extends WireModel {
  SessionResources.fromJson(super.value);
  String get sessionId => string('sessionId');
  int get revision => integer('revision');
  String? get directoryId => optionalString('directoryId');
  String? get parentId => optionalString('parentId');
  List<SessionResource> get resources =>
      list('resources', (v) => SessionResource.fromJson(jsonObject(v)));
}

class SessionResource extends NamedOption {
  SessionResource.fromJson(super.value) : super.fromJson();
  String get kind => string('kind');
  String? get navigationId => optionalString('navigationId');
  @override
  bool get available => flag('available');
  String? get reason => optionalString('reason');
}

class UploadedAttachment extends WireModel {
  UploadedAttachment.fromJson(super.value);
  String get id => string('id');
  String get name => string('name');
  String get mime => string('mime');
  int get size => integer('size');
  String get version => string('version');
}

class ArtifactEntry extends WireModel {
  ArtifactEntry.fromJson(super.value);
  String get id => string('id');
  String get name => string('name');
  String get kind => string('kind');
  String get mime => string('mime');
  int get size => integer('size');
  String get revision => string('revision');
  String get previewKind => string('previewKind', 'download');
  DateTime? get modifiedAt => dateValue(json['modifiedAt']);
}

/// The computer's answer to a short-lived cloud login proof.
class AccountBinding extends WireModel {
  AccountBinding.fromJson(super.value);
  bool get bound => flag('bound');

  /// Why the pairing was not bound, such as `computer_signed_out` or
  /// `session_unknown` (another account).
  String? get reason => optionalString('reason');
}

class ArtifactListing extends WireModel {
  ArtifactListing.fromJson(super.value);
  String get directoryId => string('directoryId');
  String? get parentId => optionalString('parentId');
  List<ArtifactEntry> get entries =>
      list('entries', (v) => ArtifactEntry.fromJson(jsonObject(v)));
}

class ArtifactPage extends WireModel {
  ArtifactPage.fromJson(super.value);
  List<ArtifactEntry> get artifacts =>
      list('artifacts', (v) => ArtifactEntry.fromJson(jsonObject(v)));
  String? get nextCursor => optionalString('next_cursor');
}

class ArtifactTicket extends WireModel {
  ArtifactTicket.fromJson(super.value);
  Uri get url => Uri.parse(string('url'));
  DateTime get expiresAt =>
      DateTime.fromMillisecondsSinceEpoch(integer('expiresAt'), isUtc: true);
  String get revision => string('revision');
  String get kind => string('kind', 'download');
  String? get sourceRevision => optionalString('sourceRevision');
  List<ArtifactManifestEntry>? get manifest => json['manifest'] == null
      ? null
      : list(
          'manifest',
          (value) => ArtifactManifestEntry.fromJson(jsonObject(value)),
        );
}

class ArtifactManifestEntry extends WireModel {
  ArtifactManifestEntry.fromJson(super.value);
  String get path => string('path');
  String get mime => string('mime');
  int get size => integer('size');
}

class GitDiff extends WireModel {
  GitDiff.fromJson(super.value);
  String get patch => string('patch');
  bool get binary => flag('binary');
  bool get submodule => flag('submodule');
  bool get encodingLossy => flag('encoding_lossy');
  bool get truncated => flag('truncated');
}

class HistoryLocation extends WireModel {
  HistoryLocation.fromJson(super.value);
  HistoryLocation({
    required String sessionId,
    required String recordId,
    required String chunkId,
    required String sourceRevision,
  }) : super({
         'sessionId': sessionId,
         'recordId': recordId,
         'chunkId': chunkId,
         'sourceRevision': sourceRevision,
       });
  String get sessionId => string('sessionId');
  String get recordId => string('recordId');
  String get chunkId => string('chunkId');
  String get sourceRevision => string('sourceRevision');
}

class HistoryReference extends HistoryLocation {
  HistoryReference.fromJson(super.value) : super.fromJson();
  HistoryReference({
    required HistoryLocation location,
    required int start,
    required int end,
    required String contentHash,
  }) : super.fromJson({
         ...location.json,
         'start': start,
         'end': end,
         'contentHash': contentHash,
       });
  int get start => integer('start');
  int get end => integer('end');
  String get contentHash => string('contentHash');
}

class HistorySearchQuery {
  const HistorySearchQuery({
    required this.query,
    this.workspaceIds,
    this.agents,
    this.kinds,
    this.archived,
    this.cursor,
    this.limit,
  });
  final String query;
  final List<String>? workspaceIds, agents, kinds;
  final bool? archived;
  final String? cursor;
  final int? limit;
  JsonMap toJson() => {
    'query': query,
    if (workspaceIds != null) 'workspaceIds': workspaceIds,
    if (agents != null) 'agents': agents,
    if (kinds != null) 'kinds': kinds,
    if (archived != null) 'archived': archived,
    if (cursor != null) 'cursor': cursor,
    if (limit != null) 'limit': limit,
  };
}

class HistoryCoverage extends WireModel {
  HistoryCoverage.fromJson(super.value);
  int get total => integer('total');
  int get ready => integer('ready');
  int get building => integer('building');
  int get partial => integer('partial');
  int get stale => integer('stale');
  int get unavailable => integer('unavailable');
  List<String> get limitations => strings('limitations');
}

class HistorySearchStatus extends WireModel {
  HistorySearchStatus.fromJson(super.value);
  bool get enabled => flag('enabled');
  String get generation => string('generation');
  int get bytes => integer('bytes');
  int get limitBytes => integer('limitBytes');
  bool get budgetExceeded => flag('budgetExceeded');
  List<HistorySourceCoverage> get sources =>
      list('sources', (v) => HistorySourceCoverage.fromJson(jsonObject(v)));
  HistoryCoverage get coverage =>
      object('coverage', HistoryCoverage.fromJson) ??
      HistoryCoverage.fromJson({});
}

class HistorySourceCoverage extends WireModel {
  HistorySourceCoverage.fromJson(super.value);
  String get agent => string('agent');
  String get body => string('body');
  String get tools => string('tools');
  HistoryCoverage get coverage =>
      HistoryCoverage.fromJson(jsonObject(json['coverage']));
}

class HistorySearchHit extends WireModel {
  HistorySearchHit.fromJson(super.value);
  HistoryLocation get location =>
      HistoryLocation.fromJson(jsonObject(json['location']));
  String get workspaceId => string('workspaceId');
  String get agent => string('agent');
  String get title => string('title');
  String get kind => string('kind');
  String get snippet => string('snippet');
  String? get toolName => optionalString('toolName');
  bool get stale => flag('stale');
  DateTime? get timestamp => dateValue(json['timestamp']);
  DateTime? get indexedAt => dateValue(json['indexedAt']);
  List<(int, int)> get matchRanges => list('matchRanges', (value) {
    if (value is! List ||
        value.length != 2 ||
        value[0] is! int ||
        value[1] is! int) {
      throw const FormatException('Invalid match range');
    }
    return (value[0] as int, value[1] as int);
  });
}

class HistorySearchResult extends WireModel {
  HistorySearchResult.fromJson(super.value);
  List<HistorySearchHit> get hits =>
      list('hits', (v) => HistorySearchHit.fromJson(jsonObject(v)));
  String? get nextCursor => optionalString('nextCursor');
  bool get limited => flag('limited');
  HistorySearchStatus get status =>
      HistorySearchStatus.fromJson(jsonObject(json['status']));
}

class HistoryLocatedRecord extends WireModel {
  HistoryLocatedRecord.fromJson(super.value);
  HistoryLocation get location =>
      HistoryLocation.fromJson(jsonObject(json['location']));
  String get content => string('content');
  String get contentHash => string('contentHash');
  String get title => string('title');
  String get agent => string('agent');
  String get kind => string('kind');
  String get workspaceId => string('workspaceId');
  DateTime? get timestamp => dateValue(json['timestamp']);
  String? get toolName => optionalString('toolName');
  HistoryLocation? get before => object('before', HistoryLocation.fromJson);
  HistoryLocation? get after => object('after', HistoryLocation.fromJson);
}

class ResolvedHistoryReference extends WireModel {
  ResolvedHistoryReference.fromJson(super.value);
  HistoryReference get reference =>
      HistoryReference.fromJson(jsonObject(json['reference']));
  String get content => string('content');
  String get title => string('title');
  String get agent => string('agent');
  String get kind => string('kind');
  String? get toolName => optionalString('toolName');
}

class HistoryReferencesResult extends WireModel {
  HistoryReferencesResult.fromJson(super.value);
  List<ResolvedHistoryReference> get references => list(
    'references',
    (v) => ResolvedHistoryReference.fromJson(jsonObject(v)),
  );
  String get text => string('text');
}

bool sameJson(Object? left, Object? right) {
  if (identical(left, right)) return true;
  if (left is Map && right is Map) {
    return left.length == right.length &&
        left.keys.every(
          (key) => right.containsKey(key) && sameJson(left[key], right[key]),
        );
  }
  if (left is List && right is List) {
    return left.length == right.length &&
        List.generate(
          left.length,
          (i) => i,
        ).every((i) => sameJson(left[i], right[i]));
  }
  return left == right;
}

int? _messageTextLimit(JsonMap json) =>
    switch (json[_accessCapabilities['messageTextLimitBytes']]) {
      final int bytes when bytes > 0 => bytes,
      _ => null,
    };

/// The byte budget is negotiated with this host and can be narrowed by the
/// current execution route. The original character limit applies on old hosts.
bool validMessage(String text, {Access? access, int? routeLimitBytes}) {
  final legacyBytes = _messageLimits['legacyBytes']!;
  final maximum = _messageLimits['bytes']!;
  final advertised = access != null && access.approved
      ? access.messageTextLimitBytes ?? legacyBytes
      : legacyBytes;
  final route = routeLimitBytes ?? maximum;
  final bytes = min(advertised, min(route, maximum));
  return (bytes > legacyBytes ||
          text.length <= _messageLimits['legacyCharacters']!) &&
      text.length <= bytes &&
      utf8.encode(text).length <= bytes;
}
