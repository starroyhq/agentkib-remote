import 'dart:async';
import 'dart:convert';
import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/foundation.dart';
import 'package:uuid/uuid.dart';
import '../hosts/host_repository.dart';
import '../core/diagnostics.dart';
import '../core/reason_codes.dart';
import 'composer_attachments.dart';
import 'photo_copies.dart';
import 'worker_display_name.dart';

enum DraftUploadStatus { uploading, failed }

typedef _AdmissionTurn = ({String requestId, String runtimeBootId});

typedef _InteractionReceiptEntry = ({
  (String, Object, String) key,
  String id,
  (int, Object?) binding,
  JsonMap? json,
  bool unconfirmed,
});

typedef _InteractionReceiptFailure = ({
  Object error,
  _InteractionReceiptEntry receipt,
});

class _DeferredInteractionReceiptError {
  const _DeferredInteractionReceiptError(this.error, this.receipt);
  final Object error;
  final _InteractionReceiptEntry receipt;
}

/// One attachment currently uploading or failed on the composer strip, holding
/// its local preview and an optional re-openable stream factory so failed cards
/// can retry inline. One-shot streams (`openStream == null`) cannot retry and
/// offer removal only when they fail.
class DraftAttachmentUpload {
  DraftAttachmentUpload({
    required this.id,
    required this.name,
    required this.mime,
    required this.size,
    this.openStream,
    this.compressed = false,
    this.previewFilePath,
    this.previewBytes,
    this.contentPreview,
    this.photoCopy,
    this.status = DraftUploadStatus.uploading,
    this.progress = 0,
    this.error,
    this.cancellation,
  });

  final String id;
  final String name;
  final String mime;
  final int size;
  final Stream<List<int>> Function()? openStream;
  final bool compressed;
  final String? previewFilePath;
  final Uint8List? previewBytes;
  final AttachmentContentPreview? contentPreview;

  /// The photo picker's temporary copy behind this upload; see [PhotoCopies].
  final String? photoCopy;
  DraftUploadStatus status;
  double? progress;
  Object? error;
  CancellationToken? cancellation;

  bool get canRetry => openStream != null;
}

enum ComposerAvailability {
  ended,
  verifying,
  loading,
  reconnecting,
  readOnlyProtocol,
  readOnlyHost,
  readOnlyPermission,
  submitting,
  resolving,
  uploading,
  invalidAttachments,
  compacting,
  awaitingApproval,
  awaitingAnswer,
  running,
  unavailable,
  ready,
}

class ConversationReadingPosition {
  bool followLatest = true;
  String? itemId, historyCacheEpoch;
  double viewportOffset = 0, scrollOffset = 0;
  void reset() {
    followLatest = true;
    itemId = historyCacheEpoch = null;
    viewportOffset = scrollOffset = 0;
  }
}

/// A page can never regain an authorization once its original identity ended.
class ConversationController extends ChangeNotifier {
  /// With [loadHistory] false the controller reads only the live state and
  /// its pending controls, for acting on approvals and questions away from
  /// the conversation; it never loads messages or settings.
  ///
  /// [watch] 为 false 时不打开这个会话的事件流（电脑对每台设备只给两条流，
  /// 留给目录和正在看的会话）：[initialize] 读一次实时状态，之后由所有者在
  /// 电脑报告变化时调用 [refreshLive] 重读。读到的状态即视为已连接，审批与
  /// 回答仍走同一条控制路径：请求 ID、boot ID、期望 revision 与待确认控制存储。
  ConversationController(
    this.host,
    this.session, {
    this.loadHistory = true,
    this.watch = true,
  }) : client = host.client!,
       hostGeneration = host.generation,
       _bootId = host.access?.bootId,
       _deviceId = host.access?.device?.id,
       _routeRecovery = host.routeRecovery,
       _historyScope = host.access?.historySearchScope,
       _openedCatalogTitle = _catalogTitleOf(host, session) {
    host.addListener(_hostChanged);
  }
  final HostRepository host;
  final SessionSummary session;
  final bool loadHistory, watch;

  /// The title the conversation opened with, until the catalog's title for it
  /// changes; then the catalog's, so a rename made here or elsewhere shows at
  /// once.
  String get title {
    final now = _catalogTitleOf(host, session);
    return now != null && now != _openedCatalogTitle ? now : session.title;
  }

  final String? _openedCatalogTitle;
  static String? _catalogTitleOf(HostRepository host, SessionSummary session) =>
      host.catalog?.sessions
          .where((item) => item.id == session.id)
          .firstOrNull
          ?.title;
  final AgentKibClient client;
  final int hostGeneration;
  final String? _bootId, _deviceId;
  String? _historyScope;
  StreamSubscription<ConversationUpdate>? _subscription;
  ConversationState? _historyProofScope;
  late final history = ConversationHistory(
    onPageApplied: (page) => _rememberHistoryBlocks(page.events),
    onHistoryReplaced: _replaceDraftHistory,
  );

  void _rememberHistoryBlocks(List<ConversationItem> rows) {
    final scope = _historyProofScope;
    if (valid &&
        !_suspended &&
        scope != null &&
        scope.historyCacheEpoch == history.historyCacheEpoch) {
      client.rememberSessionHistoryBlocks(
        scope,
        rows,
        latestScopes: history.provedHistoryScopes,
        blockSourceScope: history.provedBlockSourceScope,
      );
    }
  }

  List<ConversationItem> get items => history.items;
  List<String> get historyWarnings => history.warnings;
  LiveState? live;
  SessionCapabilities? capabilities;
  SessionSettings? settings;
  SessionSettings? _acknowledgedModelSettings;
  final _modelEdits = <String, (int, Object?)>{};
  LiveState? _stagedModelBinding;
  (LiveState, int)? _confirmedModelRevision;
  LiveState? _modelWriteAwaitingLive;
  (String?, LiveState, JsonMap)? _uncertainModelSettings;
  int _modelEdit = 0;
  Timer? _modelEditTimer;
  Future<void>? _modelWrite;
  Future<void>? _modelDeparture;
  bool _leavingModel = false;
  bool _disposeAfterModel = false;
  bool _composerModelWait = false;
  bool get _savingModel => _modelWrite != null;
  Object? modelSettingsError;

  bool get stagesModelChoice =>
      canControl &&
      _uncertainModelSettings == null &&
      !_leavingModel &&
      _canWriteModelSettings;

  bool get _canWriteModelSettings =>
      valid &&
      host.access?.experimentalEnabled == true &&
      host.access?.device?.settings == true &&
      live?.status == 'idle' &&
      live?.activity != 'compacting' &&
      live?.executionMode == 'claude-managed' &&
      capabilities?.sessionId == session.id &&
      capabilities?.allows('settings') == true;

  SessionSettings? get _baseModelSettings {
    final accepted = _acknowledgedModelSettings;
    return accepted != null &&
            live != null &&
            _confirmedModelRevision?.$1.matchesModelSettingsExecution(live!) ==
                true &&
            accepted.revision >= live!.revision
        ? accepted
        : settings;
  }

  SessionSettings? get composerModelSettings {
    final base = _baseModelSettings;
    if (base == null || _modelEdits.isEmpty) return base;
    final selected = <String, Object?>{...?base.selected?.json};
    for (final MapEntry(key: field, value: (_, value)) in _modelEdits.entries) {
      selected[field == 'model' ? 'modelId' : field] = value;
    }
    return SessionSettings.fromJson({...base.json, 'selected': selected});
  }

  void stageModelChoice(JsonMap fields) {
    if (!stagesModelChoice || fields.isEmpty) return;
    modelSettingsError = null;
    _stagedModelBinding = live;
    final edit = ++_modelEdit;
    for (final MapEntry(key: field, :value) in fields.entries) {
      _modelEdits[field] = (edit, value);
    }
    _modelEditTimer?.cancel();
    _modelEditTimer = Timer(const Duration(milliseconds: 150), () {
      _modelEditTimer = null;
      unawaited(_commitModelChoice());
    });
    _changed();
  }

  ControlContext _contextAfterModelSettings(
    ControlContext context,
    LiveState current,
  ) {
    final confirmed = _confirmedModelRevision;
    return confirmed != null &&
            confirmed.$1.matchesModelSettingsExecution(current) &&
            current.revision >= confirmed.$1.revision &&
            current.revision <= confirmed.$2
        ? context.withConfirmedSettingsRevision(confirmed.$2, confirmed.$1)
        : context;
  }

  Future<void> _commitModelChoice() {
    if (_modelWrite case final active?) return active;
    if (_modelEdits.isEmpty || _uncertainModelSettings != null) {
      return Future.value();
    }
    late final Future<void> write;
    write = _writeModelChoice().whenComplete(() {
      if (identical(_modelWrite, write)) _modelWrite = null;
      if (!_disposed) _changed();
    });
    return _modelWrite = write;
  }

  Future<void> _writeModelChoice() async {
    final fields = Map.of(_modelEdits);
    var binding = live;
    final staged = _stagedModelBinding;
    final parameters = {
      for (final entry in fields.entries) entry.key: entry.value.$2,
    };
    try {
      if (_modelWriteAwaitingLive != null) {
        await _readLiveAfterModelWrite(_loadEpoch);
        binding = live;
      }
      if (binding == null ||
          staged == null ||
          (binding != staged &&
              !staged.matchesModelSettingsExecution(binding)) ||
          !_canWriteModelSettings ||
          (!_leavingModel && !canControl)) {
        throw const ApiException(
          'stale_state',
          controlOutcome: 'not-dispatched',
        );
      }
      final result = await client.sessionAction(
        'settings',
        _contextAfterModelSettings(
          ControlContext.from(host.access!, binding),
          binding,
        ),
        agent: session.agent,
        parameters: parameters,
      );
      if (!valid) return;
      if (!result.accepted) {
        _rememberUncertainModel(result.requestId, binding, parameters);
      } else {
        await _applyModelResult(result, binding, parameters);
      }
    } catch (e) {
      if (valid) {
        if (e is ApiException && e.controlOutcome == 'not-dispatched') {
          if (fields.entries.any(
            (entry) => _modelEdits[entry.key] == entry.value,
          )) {
            modelSettingsError = e;
          }
        } else if (binding != null) {
          _rememberUncertainModel(
            e is ApiException ? e.requestId : null,
            binding,
            parameters,
          );
        }
      }
    } finally {
      for (final entry in fields.entries) {
        if (_modelEdits[entry.key] == entry.value) {
          _modelEdits.remove(entry.key);
        }
      }
      if (!_leavingModel &&
          !_composerModelWait &&
          _modelEdits.isNotEmpty &&
          _uncertainModelSettings == null &&
          _modelEditTimer == null) {
        _modelEditTimer = Timer(Duration.zero, () {
          _modelEditTimer = null;
          unawaited(_commitModelChoice());
        });
      }
    }
  }

  void _rememberUncertainModel(String? id, LiveState binding, JsonMap fields) {
    _uncertainModelSettings = (id, binding, fields);
    _controlRefresh = true;
  }

  Future<void> _applyModelResult(
    ControlResult result,
    LiveState binding,
    JsonMap fields,
  ) async {
    final current = live;
    // An old ACK may settle its request but cannot seed a new execution.
    if (!valid ||
        current == null ||
        (current != binding &&
            !binding.matchesModelSettingsExecution(current))) {
      return;
    }
    final revision = result.json['revision'];
    final applied = result.json['settings'];
    final prior = _baseModelSettings;
    if (binding.matchesModelSettingsExecution(current) &&
        result.sessionId == session.id &&
        result.json['appliesTo'] == 'next-turn' &&
        revision is int &&
        revision >= current.revision &&
        revision <= 9007199254740991 &&
        applied is Map) {
      final values = jsonObject(applied);
      final model = values['modelId'] ?? values['model'];
      final effort = values['effort'];
      if ((!fields.containsKey('model') || model is String) &&
          (!fields.containsKey('effort') ||
              values.containsKey('effort') &&
                  (effort == null || effort is String))) {
        _confirmedModelRevision = (binding, revision);
        if (prior != null) {
          _acknowledgedModelSettings = SessionSettings.fromJson({
            ...prior.json,
            'revision': revision,
            'applicationStatus': 'pending',
            'selected': {
              ...?prior.selected?.json,
              if (model is String) 'modelId': model,
              if (values.containsKey('effort')) 'effort': effort,
            },
          });
          ++_settingsEpoch;
        }
        return;
      }
    }
    _modelWriteAwaitingLive = binding;
    await refreshSettings();
  }

  Future<void> _checkModelReceipt() async {
    final pending = _uncertainModelSettings;
    if (pending == null || pending.$1 == null || !valid || _suspended) return;
    final receipt = await _readDiagnosticReceipt(pending.$1!, _loadEpoch);
    if (!valid ||
        _suspended ||
        _uncertainModelSettings != pending ||
        !receipt.found ||
        receipt.requestId != pending.$1 ||
        receipt.sessionId != session.id ||
        receipt.operation != 'settings') {
      return;
    }
    if (receipt.status == 'accepted') {
      _uncertainModelSettings = null;
      if (receipt.ack case final ack?) {
        await _applyModelResult(ack, pending.$2, pending.$3);
      } else {
        _modelWriteAwaitingLive = pending.$2;
        await refreshSettings();
      }
    } else if (receipt.status == 'not-dispatched') {
      _uncertainModelSettings = null;
      modelSettingsError = const ApiException(
        'operation_unavailable',
        controlOutcome: 'not-dispatched',
      );
    }
  }

  void _cancelModelTimer() {
    _modelEditTimer?.cancel();
    _modelEditTimer = null;
  }

  Future<void> _drainModelChoices() async {
    _cancelModelTimer();
    while (_uncertainModelSettings == null &&
        (_savingModel || _modelEdits.isNotEmpty)) {
      await _commitModelChoice();
      if (modelSettingsError case final failure?) throw failure;
    }
    if (_uncertainModelSettings != null) {
      throw const ApiException(
        'control_outcome_unconfirmed',
        controlOutcome: 'unknown',
      );
    }
  }

  Future<void> _readLiveAfterModelWrite(int epoch) async {
    final written = _modelWriteAwaitingLive;
    final before = live;
    if (written == null || before == null) return;
    if (written != before && !written.matchesModelSettingsExecution(before)) {
      _modelWriteAwaitingLive = null;
      return;
    }
    // An accepted settings ACK without a usable revision needs a
    // control-state read. The settings form read does not update live state.
    const stale = ApiException('stale_state', controlOutcome: 'not-dispatched');
    final delivery = _liveDelivery;
    final LiveState next;
    try {
      final read = await client.live(session.id);
      next = delivery == _liveDelivery ? read : live ?? read;
    } catch (error) {
      if (_current(epoch)) {
        _recordConnectionFailure(error, DiagnosticRequest.live);
      }
      // This read happens before any attempt to dispatch the composer action.
      throw stale;
    }
    if (!_current(epoch) ||
        !connected ||
        _modelWriteAwaitingLive != written ||
        !written.matchesModelSettingsExecution(next) ||
        next.revision <= written.revision ||
        next.revision < before.revision) {
      throw stale;
    }
    live = next;
    streamText = next.streamText;
    _modelWriteAwaitingLive = null;
    _changed();
  }

  Future<void>? _prepareComposerMutation({
    bool draftSubmitted = false,
    bool useSendAdmission = false,
  }) {
    if (_composerModelWait) {
      throw const ApiException(
        'operation_unavailable',
        controlOutcome: 'not-dispatched',
      );
    }
    if (!_savingModel &&
        _modelEdits.isEmpty &&
        _uncertainModelSettings == null &&
        _modelWriteAwaitingLive == null) {
      return null;
    }
    final before = live;
    final epoch = _loadEpoch;
    final editor = (_referenceEpoch, attachments, references, _draftResources);
    _composerModelWait = true;
    return _drainModelChoices()
        .then((_) async {
          if (useSendAdmission) return;
          await _readLiveAfterModelWrite(epoch);
          final current = live;
          if (!_current(epoch) ||
              before == null ||
              current == null ||
              (before != current &&
                  !before.matchesModelSettingsExecution(current)) ||
              (!draftSubmitted &&
                  editor !=
                      (
                        _referenceEpoch,
                        attachments,
                        references,
                        _draftResources,
                      ))) {
            throw const ApiException(
              'stale_state',
              controlOutcome: 'not-dispatched',
            );
          }
        })
        .whenComplete(() {
          _composerModelWait = false;
          if (_modelEdits.isNotEmpty &&
              !_leavingModel &&
              _uncertainModelSettings == null) {
            unawaited(_commitModelChoice());
          }
        });
  }

  Future<void>? _flushModelOnDeparture() {
    if (_modelDeparture case final active?) return active;
    if (!valid || (!_savingModel && _modelEdits.isEmpty)) return null;
    _leavingModel = true;
    return _modelDeparture = _drainModelChoices()
        .then<void>((_) {}, onError: (Object _, StackTrace _) {})
        .whenComplete(() {
          _leavingModel = false;
          _modelDeparture = null;
          if (!_disposed) _changed();
        });
  }

  /// Composer-only projection. Wire settings are lazy models and may contain
  /// malformed optional fields; none of those getters may escape into build.
  SessionSettings? get effectiveSettings {
    if (!valid || live == null) return null;
    if (_modelEdits.isNotEmpty || _acknowledgedModelSettings != null) {
      try {
        final value = composerModelSettings;
        if (value != null && value.sessionId == session.id) return value;
      } on FormatException {
        // Fall through to the validated live projection.
      } on TypeError {
        // Optional fields from older hosts may have an unknown shape.
      }
    }
    // Whether the live state carries settings at all; a malformed value does.
    var carried = true;
    try {
      final value = live!.settings;
      carried = value != null;
      final embedded = _projectSettings(value);
      if (embedded != null) return embedded;
    } on FormatException {
      // A malformed optional live projection cannot hide a valid HTTP read.
    } on TypeError {
      // Treat unknown wire shapes as unavailable, never as writable defaults.
    }
    try {
      // Settings cannot change while a turn runs, so for an agent whose live
      // state carries none the last read still names the model.
      return _projectSettings(
        settings,
        duringTurn: !carried && live!.status != 'idle',
      );
    } on FormatException {
      return null;
    } on TypeError {
      return null;
    }
  }

  SessionSettings? _projectSettings(
    SessionSettings? value, {
    bool duringTurn = false,
  }) {
    final revision = live?.revision;
    if (value == null ||
        value.sessionId != session.id ||
        (value.revision != revision &&
            !(duringTurn && revision != null && value.revision < revision))) {
      return null;
    }
    final current = value.current;
    final selected = value.selected;
    final options = value.options;
    return SessionSettings.fromJson({
      'sessionId': value.sessionId,
      'revision': value.revision,
      'available': value.available,
      // Whether a pending choice took effect with the turn is known after it.
      'applicationStatus': value.revision == revision
          ? value.applicationStatus
          : null,
      'current': {
        'modelId': current.modelId,
        'effort': current.effort,
        if (current.policyId != null) 'policyId': current.policyId,
        if (current.permissionMode != null)
          'permissionMode': current.permissionMode,
      },
      if (selected != null)
        'selected': {
          'modelId': selected.modelId,
          if (selected.json.containsKey('effort')) 'effort': selected.effort,
          if (selected.policyId != null) 'policyId': selected.policyId,
          if (selected.permissionMode != null)
            'permissionMode': selected.permissionMode,
        },
      'options': {
        'models': [
          for (final model in options.models)
            {
              'id': model.id,
              'name': model.name,
              if (model.json.containsKey('efforts')) 'efforts': model.efforts,
              'resolvedModel': ?model.resolvedModel,
              'defaultEffort': ?model.defaultEffort,
            },
        ],
        'policies': [
          for (final item in options.policies)
            {'id': item.id, 'name': item.name},
        ],
        'permissionModes': [
          for (final item in options.permissionModes)
            {
              'id': item.id,
              'name': item.name,
              if (item.json.containsKey('available'))
                'available': item.available,
            },
        ],
      },
    });
  }

  /// Optional usage reports must not make the conversation unrenderable.
  ContextUsage? get effectiveUsage {
    if (!valid || live == null) return null;
    try {
      final direct = _projectUsage(live!.usage);
      if (direct != null) return direct;
    } on FormatException {
      // A settings report can still be usable if the direct report is not.
    } on TypeError {
      // Unknown wire shapes remain unavailable.
    }
    try {
      return _projectUsage(live!.settings?.usage);
    } on FormatException {
      return null;
    } on TypeError {
      return null;
    }
  }

  ContextUsage? _projectUsage(ContextUsage? value) {
    if (value == null) return null;
    final updatedAt = value.optionalString('updatedAt');
    if (updatedAt != null && updatedAt.length > 128) {
      throw const FormatException('Invalid usage timestamp');
    }
    final percent = value.percent;
    if (percent != null && !percent.isFinite) {
      throw const FormatException('Invalid usage percent');
    }
    return ContextUsage.fromJson({
      'available': value.available,
      'state': value.state,
      'reason': value.reason,
      'usedTokens': value.usedTokens,
      'contextWindow': value.contextWindow,
      'totalTokens': value.totalTokens,
      'percent': percent,
      'reportGeneration': value.reportGeneration,
      'reportId': value.reportId,
      'updatedAt': updatedAt,
    });
  }

  final readingPosition = ConversationReadingPosition();
  final invalidAttachmentIds = <String>{};
  final _pendingAttachmentValidationIds = <String>{};
  bool get hasPendingAttachmentValidation => attachments.any(
    (item) => _pendingAttachmentValidationIds.contains(item.id),
  );
  bool _initialized = false;
  bool _controlsInitialized = false;
  int _liveDelivery = 0;

  ({
    String identity,
    String? recordedLeadCanonicalId,
    ProjectAgentStatus status,
    List<WorkerDisplayEntry> members,
    Set<String> recordedCatalogWorkerIds,
    Map<String, String?> recordedMemberResolutions,
  })? _projectAgentTeam;

  String? _currentVerifiedHostIdentity() {
    final fromHost = host.verifiedHostIdentity;
    if (fromHost != null) return fromHost;
    final identity = host.access;
    final bootId = identity?.bootId;
    final deviceId = identity?.device?.id;
    if (identity == null ||
        !identity.approved ||
        bootId == null ||
        bootId.isEmpty ||
        deviceId == null ||
        deviceId.isEmpty) {
      return null;
    }
    return '${host.current?.address ?? ''}\n$bootId\n$deviceId';
  }

  static List<WorkerDisplayEntry>? _extractValidTeamMembers(
    ProjectAgentStatus status,
  ) => HostRepository.extractValidProjectAgentMembers(status);

  Set<String> _visibleCatalogLeadWorkerIds(
    VisibleCatalogSessionIndex sessionIndex,
  ) {
    final canonicalLead = sessionIndex.canonicalId(session.id);
    if (canonicalLead == null || canonicalLead.isEmpty) return const {};
    return {
      for (final row in sessionIndex.sessions)
        if (row.orchestration?.isWorker == true &&
            sessionIndex.canonicalId(row.orchestration?.leadId) ==
                canonicalLead)
          row.id,
    };
  }

  static Map<String, String?> _resolveLocalMemberIdentities(
    List<WorkerDisplayEntry> members,
    VisibleCatalogSessionIndex sessionIndex,
  ) => {
    for (final member in members)
      ?member.sessionId: sessionIndex.resolve(member.sessionId)?.id,
  };

  /// Most recently loaded Project Agent status for this conversation (populated
  /// when the Project Agent panel reads or mutates lead state), or `null` when
  /// the panel has not been loaded yet or its host/boot/device identity,
  /// catalog membership, or alias resolution has since changed.
  ProjectAgentStatus? get projectAgentStatus {
    if (!valid) return null;
    final identity = _currentVerifiedHostIdentity();
    if (identity == null) {
      _projectAgentTeam = null;
      return null;
    }
    if (host.verifiedHostIdentity != null) {
      final cached = host.cachedProjectAgentStatus(session.id);
      if (cached == null) {
        _projectAgentTeam = null;
        return null;
      }
      return cached;
    }
    final local = _projectAgentTeam;
    if (local == null || local.identity != identity) {
      _projectAgentTeam = null;
      return null;
    }
    final sessionIndex = VisibleCatalogSessionIndex.fromCatalog(host: host);
    final liveWorkers = _visibleCatalogLeadWorkerIds(sessionIndex);
    final currentLeadCanonicalId = sessionIndex.resolve(session.id)?.id;
    final currentMemberResolutions = _resolveLocalMemberIdentities(
      local.members,
      sessionIndex,
    );
    final identityBroken =
        (local.recordedLeadCanonicalId != null &&
            currentLeadCanonicalId != local.recordedLeadCanonicalId) ||
        local.recordedMemberResolutions.entries.any(
          (entry) =>
              entry.value != null &&
              currentMemberResolutions[entry.key] != entry.value,
        );
    if (identityBroken) {
      _projectAgentTeam = null;
      return null;
    }
    final panelVisibleWorkers = {
      for (final id in currentMemberResolutions.values) ?id,
    };
    final identityChanged =
        currentLeadCanonicalId != local.recordedLeadCanonicalId ||
        !mapEquals(currentMemberResolutions, local.recordedMemberResolutions);
    if (!setEquals(liveWorkers, panelVisibleWorkers) &&
        (identityChanged ||
            !setEquals(liveWorkers, local.recordedCatalogWorkerIds))) {
      _projectAgentTeam = null;
      return null;
    }
    return local.status;
  }

  /// Loaded team members from the Project Agent panel for single-card
  /// disambiguation, or `null` when panel data has not been loaded yet (or was
  /// malformed or invalidated by host reboot, device identity change,
  /// membership drift, or alias revocation). Confirmed empty rosters return
  /// `const []`.
  List<WorkerDisplayEntry>? get projectAgentTeamMembers {
    if (!valid) return null;
    final identity = _currentVerifiedHostIdentity();
    if (identity == null) {
      _projectAgentTeam = null;
      return null;
    }
    if (host.verifiedHostIdentity != null) {
      final members = host.cachedProjectAgentMembers(session.id);
      if (members == null) {
        _projectAgentTeam = null;
        return null;
      }
      return members;
    }
    final status = projectAgentStatus;
    if (status == null) return null;
    final local = _projectAgentTeam;
    if (local != null && identical(local.status, status)) {
      return local.members;
    }
    final members = _extractValidTeamMembers(status);
    if (members == null) {
      _projectAgentTeam = null;
      return null;
    }
    final sessionIndex = VisibleCatalogSessionIndex.fromCatalog(host: host);
    _projectAgentTeam = (
      identity: identity,
      recordedLeadCanonicalId: sessionIndex.resolve(session.id)?.id,
      status: status,
      members: members,
      recordedCatalogWorkerIds: _visibleCatalogLeadWorkerIds(sessionIndex),
      recordedMemberResolutions: _resolveLocalMemberIdentities(
        members,
        sessionIndex,
      ),
    );
    return members;
  }

  /// Validates and stores the latest loaded Project Agent status for this
  /// conversation and notifies transcript listeners so report cards stay
  /// aligned with the panel. Returns `false` if rejected (malformed payload,
  /// stale host identity, or superseded by a newer catalog membership or alias
  /// change).
  bool? updateProjectAgentStatus(
    ProjectAgentStatus status, {
    String? expectedIdentity,
    Set<String>? requestCatalogWorkerIds,
    ProjectAgentCatalogEvidence? requestCatalogEvidence,
  }) {
    if (!valid) return false;
    final identity = _currentVerifiedHostIdentity();
    if (identity == null ||
        (expectedIdentity != null && identity != expectedIdentity)) {
      if (identity == null) {
        _projectAgentTeam = null;
        _changed();
      }
      return false;
    }
    final members = _extractValidTeamMembers(status);
    if (members == null) {
      _projectAgentTeam = null;
      host.rememberProjectAgentStatus(
        session.id,
        status,
        expectedIdentity: expectedIdentity,
        requestCatalogWorkerIds: requestCatalogWorkerIds,
        requestCatalogEvidence: requestCatalogEvidence,
      );
      _changed();
      return false;
    }
    final sessionIndex = VisibleCatalogSessionIndex.fromCatalog(host: host);
    final liveWorkers = _visibleCatalogLeadWorkerIds(sessionIndex);
    final currentLeadCanonicalId = sessionIndex.resolve(session.id)?.id;
    final currentMemberResolutions = _resolveLocalMemberIdentities(
      members,
      sessionIndex,
    );
    final panelVisibleWorkers = {
      for (final id in currentMemberResolutions.values) ?id,
    };
    final effectiveRequestWorkers =
        requestCatalogEvidence?.workerIds ?? requestCatalogWorkerIds;
    final membershipChanged =
        effectiveRequestWorkers != null &&
        !setEquals(liveWorkers, effectiveRequestWorkers);
    var relevantAliasChanged = false;
    if (requestCatalogEvidence != null) {
      final usedIds = <String>{
        session.id.trim(),
        for (final member in members) ?member.sessionId,
      }..remove('');
      for (final rawId in usedIds) {
        final resolved = sessionIndex.resolve(rawId);
        final currentAliasTarget = resolved != null && resolved.id != rawId
            ? resolved.id
            : null;
        if (requestCatalogEvidence.aliasTargets[rawId] != currentAliasTarget) {
          relevantAliasChanged = true;
          break;
        }
      }
    }
    if (relevantAliasChanged ||
        (membershipChanged && !setEquals(panelVisibleWorkers, liveWorkers))) {
      _projectAgentTeam = null;
      host.rememberProjectAgentStatus(
        session.id,
        status,
        expectedIdentity: expectedIdentity,
        requestCatalogWorkerIds: requestCatalogWorkerIds,
        requestCatalogEvidence: requestCatalogEvidence,
      );
      _changed();
      return false;
    }
    if (host.verifiedHostIdentity != null) {
      final accepted = host.rememberProjectAgentStatus(
        session.id,
        status,
        expectedIdentity: expectedIdentity,
        requestCatalogWorkerIds: requestCatalogWorkerIds,
        requestCatalogEvidence: requestCatalogEvidence,
      );
      if (accepted == false) {
        _projectAgentTeam = null;
        _changed();
        return false;
      }
    } else {
      host.rememberProjectAgentStatus(
        session.id,
        status,
        expectedIdentity: expectedIdentity,
        requestCatalogWorkerIds: requestCatalogWorkerIds,
        requestCatalogEvidence: requestCatalogEvidence,
      );
    }
    _projectAgentTeam = (
      identity: identity,
      recordedLeadCanonicalId: currentLeadCanonicalId,
      status: status,
      members: members,
      recordedCatalogWorkerIds: liveWorkers,
      recordedMemberResolutions: currentMemberResolutions,
    );
    _changed();
    return true;
  }

  /// How many times the computer said this conversation's queue changed.
  int queueChanges = 0;
  List<PendingControl> pending = [];
  static const terminalInteractionRetention = Duration(seconds: 5);

  // Only native request identities are kept. Answers and approval parameters
  // never become part of a receipt record.
  final _finishedInteractions =
      <(String, Object, String), List<({Object? bootId, JsonMap? json})>>{};
  final _expiredInteractions =
      <(String, Object, String), ({(int, Object?) binding, JsonMap json})>{};
  final _handledElsewhereInteractions =
      <(String, Object, String), ({(int, Object?) binding, JsonMap json})>{};
  final _retainedApprovals =
      <(String, Object, String), ({
        Approval request,
        bool handledElsewhere,
        (int, Object?) binding,
        Timer timer,
      })>{};
  final _retainedQuestions =
      <(String, Object, String), ({
        UserQuestionRequest request,
        bool handledElsewhere,
        (int, Object?) binding,
        Timer timer,
      })>{};
  final _dismissedTerminalInteractions =
      <(String, Object, String), ({Object? bootId, JsonMap json})>{};
  final _notDeliveredInteractions =
      <(String, Object, String), ({Object? bootId, JsonMap? json})>{};
  final _interactionReceipts = <String, _InteractionReceiptEntry>{};
  bool get hasUncertainInteraction => _interactionReceipts.isNotEmpty;
  String? get interactionReceiptId =>
      _interactionReceipts.values.lastOrNull?.id;
  Set<String> get visibleInteractionReceiptIds => {
    for (final approval in live?.approvals ?? const <Approval>[])
      if (_matchingInteractionReceipt(
            ('approve', approval.requestId, approval.turnId),
            approval: approval,
          )
          case final receipt?)
        receipt.id,
    for (final question in live?.questions ?? const <UserQuestionRequest>[])
      if (_matchingInteractionReceipt(
            ('answer', question.requestId, question.turnId),
            question: question,
          )
          case final receipt?)
        receipt.id,
  };
  bool get interactionReceiptVisible => visibleInteractionReceiptIds.isNotEmpty;

  List<UploadedAttachment> attachments = [];
  List<DraftAttachmentUpload> draftUploads = [];
  final attachmentImagePaths = <String, String>{};
  final attachmentImagePreviews = <String, Uint8List>{};
  final attachmentContentPreviews = <String, AttachmentContentPreview>{};
  int _nextDraftUploadId = 0;
  List<HistoryReference> references = [];
  List<ResolvedHistoryReference> resolvedReferences = [];
  List<_DraftResource> _draftResources = [];
  List<String> get resourceIds => [
    for (final resource in _draftResources) resource.id,
  ];
  String streamText = '';
  String get visibleStreamText {
    if (live == null ||
        live!.status == 'idle' ||
        (live!.blockIdentityProjection &&
            live!.executionMode == 'claude-managed') ||
        streamText.isEmpty) {
      return '';
    }
    final transcriptTurnId = live!.transcriptTurnId;
    if (transcriptTurnId != null && transcriptTurnId.isNotEmpty) {
      return terminalStreamRemainder(streamText, items, transcriptTurnId);
    }
    final nativeReply =
        live!.turnId != null &&
        items.any(
          (item) => item.kind == 'agent-message' && item.turnId == live!.turnId,
        );
    return nativeReply ? '' : streamText;
  }

  String? get nextCursor => history.nextCursor;
  Object? _error;
  bool _errorFromHistoryReload = false;

  Object? get error => _error;
  set error(Object? value) {
    _error = value;
    _errorFromHistoryReload = false;
  }

  ApiException? relaySendFailure;
  bool loading = false,
      loadingMore = false,
      acting = false,
      connected = false,
      resolvingReferences = false;
  bool _disposed = false, _ended = false, _suspended = false;
  bool _resumeRequested = false, _resumeRetryPending = false;
  bool _resumePreserveLive = false;
  Future<void>? _resumeFlight;
  Access? _resumeStreamAccess;
  bool _resumeNeedsRead = false;
  Object? _refocusFailure;
  int? _retryAfterCatalogRead;
  int _resumeEpoch = 0;
  bool _streamWasReady = false;
  bool _recoveryRefresh = false, _controlRefresh = false;
  bool _receiptRecoveryRefresh = false;
  static const _recoveryRefreshInterval = Duration(seconds: 15);
  Timer? _connectedRefreshTimer, _recoveryWindow;
  bool _refreshRunning = false;
  int _routeRecovery;
  int _loadEpoch = 0,
      _referenceEpoch = 0,
      _capabilityEpoch = 0,
      _settingsEpoch = 0,
      _historyReloadEpoch = 0;
  Future<void>? _historyReloadFlight;
  Object? _referenceFlight;
  bool _reconciling = false;
  bool get reconciling => _reconciling;
  int draftPresentationRevision = 0;
  final _submitted = <_SubmittedDraft>[];
  final _nativePresentationIds = <String, String>{};
  final _handoffCancellations = <_SubmittedDraft, CancellationToken>{};
  static const _nativeHandoffLimit = Duration(seconds: 2);
  int _draftHistoryGeneration = 0, _confirmedDraftHistoryGeneration = 0;
  List<ConversationItem>? _nativeDraftSource;
  int _nativeDraftRevision = -1;
  List<ConversationItem>? _displaySource, _displayCache;
  int _displayRevision = 0, _displaySeen = -1;
  bool get sendingDraft =>
      _submitted.any((draft) => draft.phase == _DraftPhase.sending);
  bool get hasSubmittedDrafts => _submitted.isNotEmpty;

  // Keep the presentation key while the authoritative row takes over. Its
  // actual ID and payload still belong to history (including image handles).
  String messagePresentationId(ConversationItem item) {
    if (item.kind != 'user-message' || item.ephemeral) return item.id;
    _bindLoadedDrafts();
    return _nativePresentationIds[item.id] ?? item.id;
  }

  void _bindLoadedDrafts() {
    final source = items;
    if (identical(_nativeDraftSource, source) &&
        _nativeDraftRevision == _displayRevision) {
      return;
    }
    _nativeDraftSource = source;
    _nativeDraftRevision = _displayRevision;
    if (_submitted.isEmpty) {
      _prunePresentationAliases(source);
      return;
    }
    final byId = <String, ConversationItem>{};
    final byRequest = <String, ConversationItem>{};
    final ambiguous = <String>{};
    for (final item in source) {
      if (item.kind != 'user-message' || item.ephemeral) continue;
      byId[item.id] = item;
      if (item.clientUserMessageId case final request?) {
        if (byRequest.containsKey(request)) ambiguous.add(request);
        byRequest[request] = item;
      }
    }
    for (final request in ambiguous) {
      byRequest.remove(request);
    }
    final claimed = <String>{};
    for (final draft in _submitted) {
      if (draft.nativeWaitEnded) {
        if (draft.nativeMessageId case final id?) claimed.add(id);
        continue;
      }
      final byNativeId = byId[draft.nativeMessageId];
      final row =
          byRequest[draft.requestId] ??
          (byNativeId?.clientUserMessageId == null ||
                  byNativeId?.clientUserMessageId == draft.requestId
              ? byNativeId
              : null);
      if (row == null || !claimed.add(row.id)) continue;
      _rememberNativeRow(row.id, draft.previewId);
      // Once history has taken over, eviction or a transcript reset cannot
      // put the preview back. The receipt still owns the dispatch outcome.
      draft.nativeMessageId = row.id;
      draft.nativeWaitEnded = true;
      _handoffCancellations[draft]?.cancel();
    }
    _prunePresentationAliases(source);
  }

  void _rememberNativeRow(String nativeId, String presentationId) {
    if (nativeId == presentationId) return;
    _nativePresentationIds[nativeId] = presentationId;
  }

  void _prunePresentationAliases(List<ConversationItem> source) {
    const retainedOffPage = 256;
    if (_nativePresentationIds.length <= retainedOffPage) return;
    final loaded = source.map((item) => item.id).toSet();
    final offPage = _nativePresentationIds.keys
        .where((id) => !loaded.contains(id))
        .toList();
    if (offPage.length <= retainedOffPage) return;
    for (final id in offPage.take(offPage.length - retainedOffPage)) {
      _nativePresentationIds.remove(id);
    }
  }

  List<ConversationItem> get displayItems {
    final source = items;
    if (_submitted.isEmpty) return source;
    if (identical(source, _displaySource) && _displaySeen == _displayRevision) {
      return _displayCache!;
    }
    _displaySource = source;
    _displaySeen = _displayRevision;
    _bindLoadedDrafts();
    final anchored = <String, List<ConversationItem>>{};
    final tail = <ConversationItem>[];
    final anchors = {
      for (final item in source) ...{
        item.id: item.id,
        ?_nativePresentationIds[item.id]: item.id,
      },
    };
    for (final draft in _submitted) {
      if (draft.nativeWaitEnded || anchors.containsKey(draft.previewId)) {
        continue;
      }
      final preview = draft.preview();
      final anchor = anchors[draft.anchor];
      if (anchor != null) {
        (anchored[anchor] ??= []).add(preview);
      } else {
        tail.add(preview);
      }
    }
    return _displayCache = [
      for (final item in source) ...[item, ...?anchored[item.id]],
      ...tail,
    ];
  }

  _SubmittedDraft? _submittedFor(ConversationItem item) {
    if (_submitted.isEmpty || item.kind != 'user-message') return null;
    final id = messagePresentationId(item);
    return _submitted.where((draft) => id == draft.previewId).firstOrNull;
  }

  bool draftSendingFor(ConversationItem item) =>
      _submittedFor(item)?.phase == _DraftPhase.sending;
  bool draftWaitingForSettings(ConversationItem item) =>
      _submittedFor(item)?.waitsForSettings == true;
  bool draftFailedFor(ConversationItem item) =>
      _submittedFor(item)?.phase == _DraftPhase.failed;
  bool recoverDraft(ConversationItem item) {
    final draft = _submittedFor(item);
    if (draft == null ||
        draft.phase != _DraftPhase.failed ||
        hasDraft ||
        !valid) {
      return false;
    }
    _restoreDraft(draft);
    _submitted.remove(draft);
    _displayRevision++;
    unawaited(_revalidateAttachments(_loadEpoch));
    _changed();
    return true;
  }

  void _restoreDraft(_SubmittedDraft draft) {
    _draftText = draft.text;
    attachments = [...draft.attachments];
    references = [...draft.references];
    resolvedReferences = [...draft.resolved];
    _draftResources = [...draft.resourceSelections];
    _pendingAttachmentValidationIds.clear();
    invalidAttachmentIds.clear();
    ++_referenceEpoch;
    ++draftPresentationRevision;
  }

  void _refuseDraft(_SubmittedDraft draft) {
    draft.phase = _DraftPhase.failed;
    _displayRevision++;
    if (!hasDraft) {
      _restoreDraft(draft);
      _submitted.remove(draft);
    }
  }

  String _draftText = '';
  _SubmittedDraft? _uncertainSend;
  final _priorUncertainSends = <_SubmittedDraft>[];
  String? _lastNotDispatchedOperation;
  int draftAcknowledgement = 0;
  String? acknowledgedDraft;
  bool get hasUncertainSend => _uncertainSend != null;

  /// Request IDs of prior uncertain sends retained for read-only receipt
  /// reconciliation after the user submits a subsequent message.
  List<String> get trackedUncertainSendRequestIds => [
    ?_uncertainSend?.requestId,
    for (final prior in _priorUncertainSends) ?prior.requestId,
  ];

  DateTime? messageReceiptDeadline(ConversationItem item) {
    if (!valid || item.kind != 'user-message') return null;
    final sent = _submittedFor(item);
    if (sent?.phase == _DraftPhase.unknown) return sent?.messageReceiptDeadline;
    return null;
  }

  /// True after an uncertain send receipt is confirmed `not-dispatched` so the
  /// Slot B bar can surface a short "Not sent" status and manual Retry action
  /// without ever replaying automatically.
  bool get lastSendNotDispatched => _lastNotDispatchedOperation != null;

  /// The draft operation (`send`, `steer`, or `queue-add`) whose receipt was
  /// confirmed `not-dispatched`, if any.
  String? get lastNotDispatchedOperation => _lastNotDispatchedOperation;

  void clearNotDispatchedSend() {
    if (_lastNotDispatchedOperation == null) return;
    _lastNotDispatchedOperation = null;
    _changed();
  }

  String get draftText => _draftText;
  bool get suspended => _suspended;
  bool get resuming => _resumeFlight != null;

  /// A deliberate suspension releases the stream without reporting a loss.
  bool get shouldReportConnectionLoss => !_suspended || _resumeRequested;
  bool get connectionRestoring =>
      _suspended ||
      !connected ||
      client.routeState == ConnectionRouteState.recovering;
  bool get hasUploadingDrafts =>
      draftUploads.any((item) => item.status == DraftUploadStatus.uploading);
  bool get hasFailedDraftUploads =>
      draftUploads.any((item) => item.status == DraftUploadStatus.failed);
  bool get hasDraft =>
      _draftText.isNotEmpty ||
      attachments.isNotEmpty ||
      draftUploads.isNotEmpty ||
      references.isNotEmpty ||
      resourceIds.isNotEmpty;
  ComposerAvailability get composerAvailability {
    if (!valid) return ComposerAvailability.ended;
    if (loading) return ComposerAvailability.loading;
    if (!client.supportsControl) return ComposerAvailability.readOnlyProtocol;
    if (host.access?.experimentalEnabled != true) {
      return ComposerAvailability.readOnlyHost;
    }
    if (host.access?.device?.send != true) {
      return ComposerAvailability.readOnlyPermission;
    }
    if (connectionRestoring) {
      return ComposerAvailability.reconnecting;
    }
    if (acting) return ComposerAvailability.submitting;
    if (resolvingReferences) return ComposerAvailability.resolving;
    if (hasUploadingDrafts) return ComposerAvailability.uploading;
    if (invalidAttachmentIds.isNotEmpty) {
      return ComposerAvailability.invalidAttachments;
    }
    if (live?.activity == 'compacting') return ComposerAvailability.compacting;
    if (live?.approvals.isNotEmpty == true) {
      return ComposerAvailability.awaitingApproval;
    }
    if (live?.questions.isNotEmpty == true) {
      return ComposerAvailability.awaitingAnswer;
    }
    // `unsupported` means the conversation cannot be continued here now, such
    // as when its DeepSeek Harness is not running; nothing runs.
    if (live != null && !{'idle', 'unsupported'}.contains(live?.status)) {
      return ComposerAvailability.running;
    }
    return canSend
        ? ComposerAvailability.ready
        : ComposerAvailability.unavailable;
  }

  bool canSubmitDraft(String operation, {String? text}) {
    final uncertain = _uncertainSend;
    final draftText = text ?? _draftText;
    final useSendAdmission =
        operation == 'send' && _usesSendAdmission(draftText);
    if (_composerModelWait ||
        hasUploadingDrafts ||
        hasFailedDraftUploads ||
        invalidAttachmentIds.isNotEmpty ||
        !attachments.every((item) => _acceptsAttachment(item.mime)) ||
        // Semantic admission accepts a new editor draft even if its text is
        // identical. A stale action without that draft cannot resend it.
        uncertain != null &&
            (!useSendAdmission || !hasDraft || draftText != _draftText) &&
            ((!hasDraft &&
                    (draftText.trim().isEmpty || uncertain.text == text)) ||
                _matchesDraftPayload(uncertain, draftText))) {
      return false;
    }
    if (hasPendingAttachmentValidation) return false;
    if (operation == 'send') {
      return useSendAdmission ? _canSendWithAdmission : _canSendLegacy;
    }
    if (!{'steer', 'queue-add'}.contains(operation) ||
        !canControl ||
        !AgentKibClient.controlledAgents.contains(session.agent) ||
        host.access?.device?.advancedControl != true ||
        operation == 'queue-add' &&
            capabilities?.queueActions?.contains('add') == false ||
        capabilities?.sessionId != session.id ||
        capabilities?.allows(operation) != true) {
      return false;
    }
    if (operation == 'steer') {
      return live?.turnId != null && live?.activity != 'compacting';
    }
    return session.agent != 'codex' || live?.status == 'running';
  }

  /// History can be evicted independently of drafts and uncertain submissions.
  void evictHistory() {
    if (!_suspended) return;
    history.clear();
    streamText = '';
    readingPosition.reset();
  }

  bool _matches(Access? access) =>
      access?.approved == true &&
      access?.bootId == _bootId &&
      access?.device?.id == _deviceId;
  bool get _sameIdentity =>
      host.generation == hostGeneration &&
      identical(host.client, client) &&
      !client.isClosed &&
      _matches(host.access) &&
      _matches(client.accessState);
  bool get valid =>
      !_disposed &&
      !_ended &&
      _sameIdentity &&
      isSessionVisible(session) &&
      !host.isSessionExcluded(session.id);
  void reportResumeFailure(Object failure) {
    if (!valid) return;
    if (_resumeStreamAccess != null) {
      // A transient access check must not replace an operation's own error.
      if (error != null && !identical(error, _refocusFailure)) return;
      _refocusFailure = failure;
    }
    error = failure;
    _changed();
  }

  bool get _canKeepStream =>
      watch &&
      host.isForeground &&
      _subscription != null &&
      _controlsInitialized &&
      !connectionRestoring;

  /// Kept separate from suspension: an off-page draft must never reopen SSE,
  /// while a visible page awaiting network recovery should resume itself.
  Future<void> resume({bool preserveLive = false, bool fromLifecycle = false}) {
    if (!valid) return Future<void>.value();
    final flight = _resumeFlight;
    if (flight != null) {
      if (!fromLifecycle && _resumeStreamAccess != null) {
        // Promote the read without losing the original grant on a failed check.
        _resumeNeedsRead = true;
        host.requireCatalogOnCurrentRefresh();
      }
      return flight;
    }
    _retryAfterCatalogRead = null;
    _resumeRequested = true;
    _resumePreserveLive = preserveLive;
    _resumeNeedsRead |= !fromLifecycle;
    final epoch = ++_resumeEpoch;
    // Keep the stream's original grant across a failed access check. A later
    // catalog retry may already have installed a different grant on the host.
    if (_canKeepStream) {
      _resumeStreamAccess ??= host.access;
    } else {
      _resumeStreamAccess = null;
    }
    bool current() => valid && epoch == _resumeEpoch && host.isForeground;
    final operation = () async {
      try {
        await host.resume(forceRefresh: _resumeNeedsRead);
        if (!current()) return;
        final previous = _resumeStreamAccess;
        final needsRead = _resumeNeedsRead;
        _resumeNeedsRead = false;
        _resumeStreamAccess = null;
        final cleared =
            _refocusFailure != null && identical(error, _refocusFailure);
        if (cleared) error = null;
        _refocusFailure = null;
        final retryHistory =
            needsRead &&
            !preserveLive &&
            loadHistory &&
            historyWarnings.isNotEmpty;
        if (previous != null &&
            (!needsRead || retryHistory) &&
            _canKeepStream &&
            sameJson(previous.json, host.access?.json)) {
          // Keep the healthy stream and its cursor. A requested history read
          // survives a failed check and runs once, alongside receipt checks.
          _resumeRequested = false;
          _receiptRecoveryRefresh |=
              _hasUnsettledControls || attachments.isNotEmpty;
          if (cleared) {
            _changed();
          } else {
            _scheduleConnectedRefresh();
          }
          if (retryHistory) await _refreshHistory();
          return;
        }
        await initialize(preserveLive: preserveLive);
        if (current() && error == null) _resumeRequested = false;
      } catch (e) {
        if (current()) {
          // A later directory retry can succeed without a route change.
          if (_suspended || _resumeStreamAccess != null) {
            _retryAfterCatalogRead = host.catalogReadsStarted;
          }
          reportResumeFailure(e);
        }
      }
    }();
    _resumeFlight = operation;
    if (_suspended) _changed();
    return operation.whenComplete(() {
      if (!identical(_resumeFlight, operation)) return;
      _resumeFlight = null;
      final retry = _resumeRetryPending;
      _resumeRetryPending = false;
      if (retry &&
          current() &&
          _resumeRequested &&
          client.routeState != ConnectionRouteState.recovering) {
        _retryResume();
      }
    });
  }

  void _retryResume() {
    unawaited(
      resume(
        preserveLive: _resumePreserveLive,
        fromLifecycle: _resumeStreamAccess != null,
      ),
    );
  }

  void _cancelResume() {
    ++_resumeEpoch;
    _resumeRequested = _resumeRetryPending = false;
    _resumeFlight = null;
    _resumeStreamAccess = null;
    _resumeNeedsRead = false;
    _refocusFailure = null;
    _retryAfterCatalogRead = null;
  }

  void invalidate() {
    _end();
    _changed();
  }

  bool get canControl =>
      valid &&
      !_suspended &&
      _controlsInitialized &&
      connected &&
      client.routeState != ConnectionRouteState.recovering &&
      !acting &&
      !resolvingReferences &&
      client.supportsControl &&
      host.access?.experimentalEnabled == true &&
      live?.sessionId == session.id;
  bool _usesSendAdmission(String text) =>
      session.agent == 'claude-code' &&
      !text.trimLeft().startsWith('/') &&
      live?.supportsSendAdmission(host.access) == true;

  bool get _hasSendAdmissionRoute =>
      valid &&
      !_suspended &&
      !loading &&
      host.isForeground &&
      client.supportsControl &&
      client.routeState != ConnectionRouteState.recovering &&
      host.access?.experimentalEnabled == true &&
      host.access?.device?.send == true;

  _AdmissionTurn? _lastAcceptedAdmissionTurn;

  bool _hasDisplayedReplyToLocalTurn(LiveState snapshot) {
    final turnId = snapshot.turnId;
    if (turnId == null || snapshot.ownershipReason != null) return false;
    final turn = _admissionTurn(turnId, snapshot);
    if (turn == null ||
        (_lastAcceptedAdmissionTurn != turn &&
            _uncertainSend?.admissionAttempt != turn &&
            !_priorUncertainSends.any(
              (draft) => draft.admissionAttempt == turn,
            ))) {
      return false;
    }
    // Managed Claude's displayed rows use the live turn ID. An earlier reply
    // does not qualify if a tool or another visible item follows it.
    final last = items.reversed
        .where(
          (item) =>
              item.turnId == turnId &&
              !isHiddenBlankMessage(item) &&
              (!isHiddenWrapperTool(item) || item.toolStatus == 'running'),
        )
        .firstOrNull;
    return last != null &&
        last.kind == 'agent-message' &&
        last.toolName == null &&
        !last.ephemeral &&
        !last.cliOutput &&
        last.questionnaire == null &&
        last.messagePhase != 'commentary' &&
        !last.flag('claude_update_summary') &&
        last.content.trim().isNotEmpty;
  }

  _AdmissionTurn? _admissionTurn(String requestId, LiveState? snapshot) {
    final runtime = snapshot?.json['runtimeBootId'];
    return runtime is String && runtime.isNotEmpty
        ? (requestId: requestId, runtimeBootId: runtime)
        : null;
  }

  void _rememberAcceptedAdmissionTurn(_SubmittedDraft draft, Object? runtime) {
    final attempt = draft.admissionAttempt;
    if (attempt != null &&
        draft.requestId == attempt.requestId &&
        runtime == attempt.runtimeBootId) {
      _lastAcceptedAdmissionTurn = attempt;
    }
  }

  bool get _canSendWithAdmission {
    final snapshot = live!;
    return _hasSendAdmissionRoute &&
        !acting &&
        !resolvingReferences &&
        snapshot.sessionId == session.id &&
        snapshot.activity != 'compacting' &&
        !snapshot.cancelling &&
        snapshot.approvals.isEmpty &&
        snapshot.questions.isEmpty &&
        (snapshot.status == 'running'
            ? _hasDisplayedReplyToLocalTurn(snapshot)
            : snapshot.sendEnabled);
  }

  bool get canSendViaRelaySnapshot =>
      relayConnectionInterrupted &&
      valid &&
      !_suspended &&
      !loading &&
      host.isForeground &&
      !acting &&
      !resolvingReferences &&
      host.access?.experimentalEnabled == true &&
      host.access?.device?.send == true &&
      AgentKibClient.controlledAgents.contains(session.agent) &&
      client.canSendWithHttpSnapshot;

  bool get relayConnectionInterrupted =>
      watch &&
      client.connection.isOfficialRelay &&
      (!connected || client.routeState == ConnectionRouteState.recovering);

  bool get _hasUnconfirmedWriter {
    final current = live;
    if (!valid ||
        connectionRestoring ||
        loading ||
        host.access?.approved != true ||
        current?.sessionId != session.id ||
        current?.executionMode != 'claude-managed' ||
        current?.status != 'outcome-unknown' ||
        current?.json['sendEnabled'] != false ||
        capabilities?.sessionId != session.id) {
      return false;
    }
    if (current!.json['reconciliation'] case {'phase': 'reconciling'}) {
      return false;
    }
    return true;
  }

  /// The restart hint is valid only for the current, still-fenced writer.
  /// A newer live lease or a working send channel supersedes it.
  bool get writerRestartRequired {
    if (!_hasUnconfirmedWriter ||
        capabilities?.allows('writer-cleanup-restart') != true) {
      return false;
    }
    final state = live!.json['state'];
    final lease = state is Map ? state['lease'] : null;
    return lease == null ||
        lease is Map && lease['reason'] == 'writer-unconfirmed';
  }

  bool _endingOwnedProcess = false;
  bool get endingOwnedProcess => _endingOwnedProcess;

  bool get canEndOwnedProcess =>
      !_endingOwnedProcess &&
      _hasUnconfirmedWriter &&
      capabilities?.allows('writer-cleanup-restart') != true &&
      canControl &&
      host.access?.device?.manage == true &&
      live!.revision >= 0 &&
      capabilities?.allows('end-process') == true &&
      !pending.any(
        (entry) => entry.sessionId == session.id && entry.kind == 'reconcile',
      );

  Future<void> endOwnedProcess(int revision) async {
    if (!canEndOwnedProcess || live?.revision != revision) return;
    _endingOwnedProcess = true;
    try {
      await run(
        (_) => client.managedAction(
          'reconcile',
          agent: session.agent,
          sessionId: session.id,
          expectedRevision: revision,
          endOwnedProcess: true,
        ),
      );
    } finally {
      try {
        if (valid) await reconcile();
      } finally {
        _endingOwnedProcess = false;
        _changed();
      }
    }
  }

  bool get canSend =>
      _usesSendAdmission(_draftText) ? _canSendWithAdmission : _canSendLegacy;

  bool get _canSendLegacy =>
      canControl &&
          live!.sendEnabled &&
          live!.status == 'idle' &&
          live!.activity != 'compacting' &&
          host.access?.device?.send == true ||
      canSendViaRelaySnapshot;
  bool get canStop =>
      canControl &&
      live!.stopEnabled &&
      live!.turnId != null &&
      host.access?.device?.send == true;
  bool get canUpload =>
      valid &&
      !_suspended &&
      (!client.supportsControl || _controlsInitialized) &&
      (!client.supportsControl || connected) &&
      client.routeState != ConnectionRouteState.recovering &&
      !acting &&
      !resolvingReferences &&
      host.access?.device?.attachments == true &&
      (_acceptsFiles || _acceptsImages) &&
      !hasUploadingDrafts;
  bool get _acceptsImages =>
      capabilities?.features['attachments']?.allowsImageAttachment == true;
  bool get _acceptsFiles =>
      capabilities?.features['attachments']?.allowsFileAttachment == true;
  bool get canUploadImages => canUpload && _acceptsImages;
  bool get canUploadFiles => canUpload && _acceptsFiles;

  bool _acceptsAttachment(String mime) =>
      _acceptsFiles ||
      _acceptsImages &&
          const {
            'image/png',
            'image/jpeg',
            'image/webp',
            'image/gif',
          }.contains(mime);

  ControlContext get controlContext {
    if (!canControl) {
      throw const ApiException(
        'operation_unavailable',
        controlOutcome: 'not-dispatched',
      );
    }
    return ControlContext.from(host.access!, live!);
  }

  void _changed() {
    if (_disposed || _disposeAfterModel) return;
    _retireConfirmedSubmissions();
    _pruneRetainedInteractions();
    notifyListeners();
    _scheduleConnectedRefresh();
  }

  Object? _liveBootId(
    LiveState snapshot, {
    Approval? approval,
    UserQuestionRequest? question,
  }) {
    if (approval != null) {
      final boot = snapshot
          .interactionFor(
            InteractionKind.approval,
            approval.requestId,
            approval.turnId,
          )
          ?.binding
          .runtimeBootId;
      if (boot != null) return boot;
    }
    if (question != null) {
      final boot = snapshot
          .interactionFor(
            InteractionKind.question,
            question.requestId,
            question.turnId,
          )
          ?.binding
          .runtimeBootId;
      if (boot != null) return boot;
    }
    return snapshot.json['runtimeBootId'];
  }

  bool _bindingMatchesCurrentLive(
    (int, Object?) binding, {
    Approval? approval,
    UserQuestionRequest? question,
  }) {
    final current = live;
    if (current == null ||
        _liveBootId(current, approval: approval, question: question) !=
            binding.$2) {
      return false;
    }
    if (approval != null &&
        current.approvals.any(
          (item) =>
              item.requestId == approval.requestId &&
              item.turnId == approval.turnId &&
              !sameJson(item.json, approval.json),
        )) {
      return false;
    }
    if (question != null &&
        current.questions.any(
          (item) =>
              item.requestId == question.requestId &&
              item.turnId == question.turnId &&
              !sameJson(item.json, question.json),
        )) {
      return false;
    }
    return true;
  }

  static bool _isQuestionRecordedInHistory(
    List<ConversationItem> history,
    UserQuestionRequest question,
  ) {
    final requestId = question.requestId.toString();
    final turnId = question.turnId;
    if (requestId.isEmpty || turnId.isEmpty) return false;
    for (final event in history) {
      final questionnaire = event.questionnaire;
      if (questionnaire == null) continue;
      if (questionnaire.status != 'answered' &&
          questionnaire.status != 'closed') {
        continue;
      }
      if (event.id == requestId && event.turnId == turnId) return true;
    }
    return false;
  }

  void _pruneRetainedInteractions() {
    for (final entry in _retainedApprovals.entries.toList()) {
      if (!_bindingMatchesCurrentLive(
        entry.value.binding,
        approval: entry.value.request,
      )) {
        entry.value.timer.cancel();
        _retainedApprovals.remove(entry.key);
      }
    }
    for (final entry in _retainedQuestions.entries.toList()) {
      if (!_bindingMatchesCurrentLive(
        entry.value.binding,
        question: entry.value.request,
      )) {
        entry.value.timer.cancel();
        _retainedQuestions.remove(entry.key);
        continue;
      }
      if (items.isNotEmpty &&
          _isQuestionRecordedInHistory(items, entry.value.request)) {
        entry.value.timer.cancel();
        _retainedQuestions.remove(entry.key);
        _dismissedTerminalInteractions[entry.key] = (
          bootId: entry.value.binding.$2,
          json: entry.value.request.json,
        );
      }
    }
  }

  void _clearRetainedInteractions() {
    for (final entry in _retainedApprovals.values) {
      entry.timer.cancel();
    }
    _retainedApprovals.clear();
    for (final entry in _retainedQuestions.values) {
      entry.timer.cancel();
    }
    _retainedQuestions.clear();
    _dismissedTerminalInteractions.clear();
    _expiredInteractions.clear();
    _handledElsewhereInteractions.clear();
  }

  void _retainTerminalInteraction(
    (String, Object, String) key, {
    required bool handledElsewhere,
    required (int, Object?) binding,
    Approval? approval,
    UserQuestionRequest? question,
  }) {
    // Reject stale 409 refusals whose boot or request identity no longer
    // matches the current live state.
    if (!_bindingMatchesCurrentLive(
      binding,
      approval: approval,
      question: question,
    )) {
      return;
    }
    final requestJson = approval?.json ?? question?.json;
    if (requestJson != null) {
      if (handledElsewhere) {
        _handledElsewhereInteractions[key] = (
          binding: binding,
          json: requestJson,
        );
        _expiredInteractions.remove(key);
      } else {
        _expiredInteractions[key] = (binding: binding, json: requestJson);
        _handledElsewhereInteractions.remove(key);
      }
    }
    _dismissedTerminalInteractions.remove(key);
    if (approval != null) {
      _retainedApprovals.remove(key)?.timer.cancel();
      final timer = Timer(terminalInteractionRetention, () {
        final removed = _retainedApprovals.remove(key);
        if (removed == null || _disposed || _disposeAfterModel) return;
        _dismissedTerminalInteractions[key] = (
          bootId: removed.binding.$2,
          json: removed.request.json,
        );
        _changed();
      });
      _retainedApprovals[key] = (
        request: approval,
        handledElsewhere: handledElsewhere,
        binding: binding,
        timer: timer,
      );
    }
    if (question != null) {
      _retainedQuestions.remove(key)?.timer.cancel();
      if (_isQuestionRecordedInHistory(items, question)) {
        _dismissedTerminalInteractions[key] = (
          bootId: binding.$2,
          json: question.json,
        );
        return;
      }
      final timer = Timer(terminalInteractionRetention, () {
        final removed = _retainedQuestions.remove(key);
        if (removed == null || _disposed || _disposeAfterModel) return;
        _dismissedTerminalInteractions[key] = (
          bootId: removed.binding.$2,
          json: removed.request.json,
        );
        _changed();
      });
      _retainedQuestions[key] = (
        request: question,
        handledElsewhere: handledElsewhere,
        binding: binding,
        timer: timer,
      );
    }
  }

  List<ConversationItem>? _lastRetirementSource;
  int _lastRetirementRevision = -1;

  bool _previewIsRetired(_SubmittedDraft draft) =>
      draft.nativeWaitEnded ||
      draft.historyGeneration < _confirmedDraftHistoryGeneration;

  void _retireConfirmedSubmissions() {
    if (_submitted.isEmpty) return;
    _bindLoadedDrafts();
    final source = items;
    if (identical(_lastRetirementSource, source) &&
        _lastRetirementRevision == _displayRevision) {
      return;
    }
    _lastRetirementSource = source;
    final previousLength = _submitted.length;
    _submitted.removeWhere((draft) {
      if (draft.phase != _DraftPhase.accepted || !_previewIsRetired(draft)) {
        return false;
      }
      _handoffCancellations[draft]?.cancel();
      return true;
    });
    if (previousLength != _submitted.length) _displayRevision++;
    _lastRetirementRevision = _displayRevision;
  }

  bool _current(int epoch) => valid && !_suspended && epoch == _loadEpoch;
  List<PendingControl> _sessionPending(List<PendingControl> entries) => entries
      .where((item) => item.sessionId == session.id || item.sessionId == null)
      .toList();

  void _setPending(List<PendingControl> entries) {
    pending = _sessionPending(entries);
  }

  void _end() {
    if (_ended || _disposed) return;
    _ended = true;
    _historyProofScope = null;
    _cancelNativeHandoffs();
    _cancelConnectedRefresh();
    _cancelResume();
    ++_loadEpoch;
    ++_referenceEpoch;
    ++_capabilityEpoch;
    ++_historyReloadEpoch;
    unawaited(_subscription?.cancel());
    _subscription = null;
    for (final entry in draftUploads) {
      entry.cancellation?.cancel();
    }
    draftUploads = [];
    attachmentImagePaths.clear();
    attachmentImagePreviews.clear();
    attachmentContentPreviews.clear();
    history.clear();
    live = null;
    capabilities = null;
    settings = null;
    _acknowledgedModelSettings = null;
    _cancelModelTimer();
    _modelEdits.clear();
    _uncertainModelSettings = null;
    _confirmedModelRevision = null;
    _modelWriteAwaitingLive = null;
    invalidAttachmentIds.clear();
    _pendingAttachmentValidationIds.clear();
    readingPosition.reset();
    attachments = [];
    references = [];
    resolvedReferences = [];
    _draftResources = [];
    pending = [];
    _reconciling = false;
    _uncertainSend = null;
    _priorUncertainSends.clear();
    _submitted.clear();
    _nativePresentationIds.clear();
    _nativeDraftSource = null;
    _displaySource = _displayCache = _lastRetirementSource = null;
    _displayRevision++;
    _lastNotDispatchedOperation = null;
    _clearRetainedInteractions();
    _notDeliveredInteractions.clear();
    _interactionReceipts.clear();
    _draftText = '';
    acknowledgedDraft = null;
    streamText = '';
    _controlsInitialized = false;
    connected = loading = loadingMore = acting = resolvingReferences = false;
    relaySendFailure = null;
    error = 'hostChanged';
  }

  void _hostChanged() {
    final recovered = _routeRecovery != host.routeRecovery;
    _routeRecovery = host.routeRecovery;
    if (!valid) _end();
    if (valid &&
        (_historyScope != host.access?.historySearchScope ||
            host.access?.historySearch != true ||
            host.access?.device?.send != true)) {
      _historyScope = host.access?.historySearchScope;
      ++_referenceEpoch;
      references = [];
      resolvedReferences = [];
      resolvingReferences = false;
    }
    if (valid && host.access?.device?.attachments != true) {
      for (final entry in draftUploads) {
        entry.cancellation?.cancel();
      }
      draftUploads = [];
      attachments = [];
      attachmentImagePaths.clear();
      attachmentImagePreviews.clear();
      attachmentContentPreviews.clear();
      invalidAttachmentIds.clear();
      _pendingAttachmentValidationIds.clear();
    }
    // Only a newer full read counts. A cached catalog or access notification
    // cannot resume the page. Join the host's in-flight refresh below.
    final failedRead = _retryAfterCatalogRead;
    final catalogRecovered =
        failedRead != null &&
        (host.catalogRequestOrder ?? 0) > failedRead &&
        !host.catalogIsStale;
    if (valid &&
        _resumeRequested &&
        (recovered || catalogRecovered) &&
        host.isForeground) {
      if (_resumeFlight != null) {
        _resumeRetryPending = true;
      } else {
        _retryResume();
      }
    } else if (valid && watch && recovered && _streamWasReady) {
      _recoveryRefresh = true;
      _receiptRecoveryRefresh |= _hasUnsettledControls;
    }
    _changed();
  }

  /// 收件箱恢复同一身份的临时断线时可以保留旧卡片；重读完成前仍不可操作。
  Future<void> initialize({bool preserveLive = false}) async {
    if (!valid) {
      _end();
      _changed();
      return;
    }
    final resuming = _initialized;
    _initialized = true;
    _suspended = false;
    _liveAgain = false;
    _streamWasReady = false;
    _historyProofScope = null;
    _cancelConnectedRefresh();
    final epoch = ++_loadEpoch;
    ++_historyReloadEpoch;
    _historyReloadFlight = null;
    ++_capabilityEpoch;
    loading = true;
    _controlsInitialized = false;
    error = null;
    relaySendFailure = null;
    connected = false;
    if (!preserveLive) {
      live = null;
      capabilities = null;
      streamText = '';
    }
    _changed();
    final previous = _subscription;
    _subscription = null;
    await previous?.cancel();
    try {
      if (!_current(epoch)) return;
      if (watch && client.supportsControl) {
        _subscription = client
            .watchSession(session.id)
            .listen(
              (update) {
                if (_current(epoch)) _onUpdate(update);
              },
              onError: (Object e) {
                if (_current(epoch)) {
                  // The client emits the structured terminal failure first.
                  if (e is! ApiException ||
                      e.code != 'stream_recovery_failed') {
                    _recordConnectionFailure(
                      e,
                      DiagnosticRequest.conversationStream,
                    );
                  }
                  error = e;
                  connected = false;
                  _changed();
                }
              },
              onDone: () {
                if (_current(epoch)) {
                  host.synchronizeAccess();
                  connected = false;
                  _changed();
                }
              },
            );
      }
      // Start observation before independent HTTP baselines. A slow history or
      // receipt read must not hold back text already produced by the computer.
      final liveDelivery = _liveDelivery;
      final pageEpoch = history.generation;
      final capabilityEpoch = _capabilityEpoch;
      var interactionReceiptFailures = const <_InteractionReceiptFailure>[];
      await Future.wait<void>([
        if (loadHistory)
          () async {
            final latestRead = history.beginLatestPageRead();
            final page = await _diagnoseRequest(
              DiagnosticRequest.history,
              epoch,
              () => client.events(session.id),
            );
            if (!_current(epoch)) return;
            _mergeLatestHistory(
              page,
              generation: pageEpoch,
              latestRead: latestRead,
            );
            _changed();
          }(),
        if (client.supportsControl)
          () async {
            final next = await _diagnoseRequest(
              DiagnosticRequest.live,
              epoch,
              () => client.live(session.id),
            );
            if (!_current(epoch)) return;
            if (next.sessionId != session.id) {
              throw const ApiException('session_mismatch');
            }
            // A stream epoch can reset the native revision. Delivery order, not
            // numeric max(revision), decides whether this HTTP baseline is stale.
            if (liveDelivery == _liveDelivery) {
              live = next;
              streamText = next.streamText;
              _changed();
            }
          }(),
        if (client.supportsControl)
          () async {
            if (AgentKibClient.controlledAgents.contains(session.agent)) {
              try {
                final next = await client.sessionCapabilities(
                  session.id,
                  agent: session.agent,
                );
                if (!_current(epoch)) return;
                if (capabilityEpoch == _capabilityEpoch &&
                    next.sessionId == session.id) {
                  capabilities = next;
                }
              } on ApiException catch (e) {
                if (e.statusCode != 404) {
                  if (_current(epoch)) {
                    _recordConnectionFailure(e, DiagnosticRequest.capabilities);
                  }
                  rethrow;
                }
              }
            }
            if (!_current(epoch)) return;
            await _checkUncertainDraft();
            await _checkModelReceipt();
            if (!_current(epoch)) return;
            interactionReceiptFailures = await _checkInteractionReceipt();
            if (!_current(epoch)) return;
            final nextPending = await _diagnoseRequest(
              DiagnosticRequest.pendingControls,
              epoch,
              client.reconcilePending,
            );
            if (!_current(epoch)) return;
            _setPending(nextPending);
            if (resuming) await _revalidateAttachments(epoch);
          }(),
      ]);
      if (!_current(epoch)) return;
      final visibleReceiptFailure = _firstVisibleInteractionReceiptFailure(
        interactionReceiptFailures,
        epoch,
      );
      if (visibleReceiptFailure != null) {
        throw visibleReceiptFailure.error;
      }
      _controlsInitialized = client.supportsControl;
      if (loadHistory) unawaited(refreshSettings());
      if (!watch && client.supportsControl) {
        // 不开事件流：刚读到的就是当前状态，之后由 refreshLive 重读。
        connected = true;
      }
    } catch (e) {
      if (_current(epoch)) {
        error = e;
        // A ready frame can precede a failed initial read. In that case the
        // connection is already available for one recovery read.
        final category = ConnectionRouteFailureCategory.fromError(e);
        if (watch &&
            connected &&
            (e is ApiException &&
                    (e.code == 'request_failed' || e.statusCode == 429) ||
                category == ConnectionRouteFailureCategory.network ||
                category == ConnectionRouteFailureCategory.timeout)) {
          _recoveryRefresh = true;
        }
      }
    } finally {
      if (!_disposed && epoch == _loadEpoch) {
        loading = false;
        _changed();
        // 读的过程中电脑又报告了变化，刚读到的可能已过时，再读一次；读完才算
        // 加载结束，等着加载结果的人看到的是这次重读的结果。
        if (!watch && _liveAgain) await refreshLive();
      }
    }
  }

  /// 正在进行的重读；期间再来的请求等它（包括为它们补的那次重读）结束。
  /// Obtain an actual latest page for a visible reading receipt. A retained
  /// body or an SSE connection alone is not proof of the terminal snapshot.
  Future<ConversationEventPage?> readLatestForReceipt() async {
    if (!valid || _suspended || loading) return null;
    final epoch = _loadEpoch, pageEpoch = history.generation;
    final latestRead = history.beginLatestPageRead();
    final page = await client.events(session.id);
    if (!_current(epoch) ||
        !_mergeLatestHistory(
          page,
          generation: pageEpoch,
          latestRead: latestRead,
        )) {
      return null;
    }
    _changed();
    return page;
  }

  Completer<void>? _liveFlight;
  bool _liveAgain = false;

  /// 不开事件流（[watch] 为 false）时重读实时状态和这个会话在本地记录的待确认
  /// 控制。重读期间保留上一次读到的状态，界面不闪；正在读时又被要求重读，就在
  /// 这次读完后再读一次，以最后一次为准，返回的 Future 也在那之后才完成；正在
  /// 加载时由 [initialize] 结束前补读。失败时记下 [error] 并视为未连接。
  /// 不核对回执（由调用方统一核对，见 [AgentKibClient.reconcilePending]），
  /// 绝不重发控制。
  Future<void> refreshLive() async {
    _liveAgain = true;
    if (_liveFlight case final flight?) return flight.future;
    final flight = _liveFlight = Completer<void>();
    try {
      // 跟着事件流的会话由流更新状态，这里不碰它的 connected。
      while (_liveAgain &&
          !watch &&
          valid &&
          !_suspended &&
          !loading &&
          _initialized &&
          client.supportsControl) {
        _liveAgain = false;
        final epoch = _loadEpoch;
        try {
          final entries = await _diagnoseRequest(
            DiagnosticRequest.pendingControls,
            epoch,
            client.pendingControls,
          );
          if (!_current(epoch)) continue;
          _setPending(entries);
          final next = await _diagnoseRequest(
            DiagnosticRequest.live,
            epoch,
            () => client.live(session.id),
          );
          if (!_current(epoch)) continue;
          if (next.sessionId != session.id) {
            throw const ApiException('session_mismatch');
          }
          live = next;
          streamText = next.streamText;
          _controlsInitialized = true;
          connected = true;
          error = null;
        } catch (e) {
          if (!_current(epoch)) continue;
          error = e;
          connected = false;
        }
        _changed();
      }
    } finally {
      // 先清掉再完成：之后的请求开新的一次，不会拿到已结束的这次。
      _liveFlight = null;
      flight.complete();
    }
  }

  void _onUpdate(ConversationUpdate update) {
    if (!valid || _suspended || update.state.sessionId != session.id) return;
    final diagnosticState = switch (update.event.type) {
      'connected' => DiagnosticConnectionState.connected,
      'session-ready' => DiagnosticConnectionState.ready,
      'access-ended' => DiagnosticConnectionState.accessEnded,
      _ => null,
    };
    if (update.event.type == 'disconnected' ||
        update.event.type == 'unavailable') {
      host.diagnostics.recordStreamDisconnect(
        hostKey: client.connection.baseUri.origin,
        sessionKey: session.id,
        event: update.event,
      );
    } else if (diagnosticState != null) {
      host.diagnostics.recordConnection(
        hostKey: client.connection.baseUri.origin,
        sessionKey: session.id,
        state: diagnosticState,
      );
    }
    if (update.event.type == 'access-changed' ||
        update.event.type == 'access-ended') {
      host.synchronizeAccess();
      if (!valid) return;
    }
    final previouslyConnected = connected;
    connected =
        update.connected &&
        update.state.ready &&
        update.state.resyncRequired == null;
    if (connected) relaySendFailure = null;
    if (connected && !previouslyConnected) {
      _receiptRecoveryRefresh |= _hasUnsettledControls;
      _recoveryRefresh |=
          _streamWasReady || error != null || _receiptRecoveryRefresh;
      _streamWasReady = true;
    }
    if (update.event.type == 'control-changed' &&
        (update.event.data['sessionId'] == null ||
            update.event.data['sessionId'] == session.id)) {
      _controlRefresh = true;
    }
    final event = update.event.sessionEvent;
    if (event != null) {
      // The protocol reducer can reject a stale frame while retaining its last state.
      if (event.sessionId != session.id ||
          update.state.resyncRequired != null ||
          event.seq != update.state.seq ||
          event.cursor != update.state.cursor) {
        _changed();
        return;
      }
      if (loadHistory) {
        final firstProofScope = _historyProofScope == null;
        _historyProofScope = update.state;
        if (history.applyStream(update)) unawaited(_refreshHistory());
        if (firstProofScope) {
          // The initial HTTP result can precede the first live snapshot.
          _rememberHistoryBlocks(history.items);
        }
      }
      // Non-live frames carry the reducer's existing snapshot. They must
      // not replace a newer snapshot read over HTTP.
      if ((event.type == 'snapshot' || event.type == 'state') &&
          update.state.live?.sessionId == session.id) {
        _liveDelivery++;
        if (event.type == 'state') _settingsLiveUpdate++;
        live = update.state.live;
      }
      streamText = update.state.streamText;
      if (event.type == 'invalidate') {
        unawaited(refreshCapabilities());
        final domains = event.payload['domains'];
        if (domains is List) {
          if (domains.contains('settings')) _settingsLiveUpdate++;
          if (domains.contains('queue') || domains.contains('receipts')) {
            queueChanges++;
          }
        }
      }
    } else if (update.event.type == 'session-ready' &&
        update.state.live?.sessionId == session.id) {
      live = update.state.live;
      _liveDelivery++;
      _settingsLiveUpdate++;
      // Queue changes that occurred while disconnected may not be in this
      // baseline's live revision. Read the queue against it again.
      queueChanges++;
      streamText = update.state.streamText;
    }
    _calibrateSettings();
    if (_controlsInitialized &&
        connected &&
        pending.isEmpty &&
        !hasUncertainSend) {
      error = null;
    }
    _changed();
  }

  bool get _canRefreshConnected =>
      valid &&
      watch &&
      !connectionRestoring &&
      host.isForeground &&
      client.supportsControl &&
      !loading &&
      !acting &&
      !_reconciling &&
      !resolvingReferences;

  bool get _hasUnsettledControls =>
      pending.isNotEmpty ||
      hasUncertainSend ||
      _priorUncertainSends.isNotEmpty ||
      _uncertainModelSettings != null ||
      hasUncertainInteraction;

  bool get _hasConnectedRefresh =>
      _controlRefresh ||
      _receiptRecoveryRefresh ||
      _recoveryRefresh && _recoveryWindow == null;

  void _scheduleConnectedRefresh() {
    if (!_canRefreshConnected || !_hasConnectedRefresh) {
      _connectedRefreshTimer?.cancel();
      _connectedRefreshTimer = null;
      return;
    }
    if (_refreshRunning || _connectedRefreshTimer != null) return;
    // Let the operation that just finished publish its uncertain request ID
    // before checking any receipt. If it is still acting, leave the read queued.
    _connectedRefreshTimer = Timer(client.requestBackoffRemaining, () {
      _connectedRefreshTimer = null;
      if (!_canRefreshConnected || !_hasConnectedRefresh) return;
      if (client.requestBackoffRemaining > Duration.zero) {
        _scheduleConnectedRefresh();
        return;
      }
      unawaited(_refreshConnected());
    });
  }

  Future<void> _refreshConnected() async {
    final epoch = _loadEpoch;
    final recovering = _recoveryRefresh && _recoveryWindow == null;
    final controlChanged = _controlRefresh,
        checkingReceipts = _receiptRecoveryRefresh;
    if (recovering) _recoveryRefresh = false;
    _controlRefresh = _receiptRecoveryRefresh = false;
    _refreshRunning = true;
    if (recovering) {
      // Rapid ready/disconnect cycles leave one trailing state read queued.
      // Unsettled receipts and real control changes are independent of it.
      _recoveryWindow = Timer(_recoveryRefreshInterval, () {
        _recoveryWindow = null;
        _scheduleConnectedRefresh();
      });
    }
    try {
      if (recovering || controlChanged) {
        await Future.wait<void>([
          _reconcile(refreshState: true, deferReceiptError: true),
          refreshCapabilities(),
          if (recovering && loadHistory) _refreshHistory(),
        ]);
      } else {
        await _reconcile(refreshState: false, deferReceiptError: true);
      }
    } catch (e) {
      if (e is _DeferredInteractionReceiptError) {
        if (_current(epoch) &&
            !connectionRestoring &&
            _interactionReceipts.containsKey(e.receipt.id) &&
            _receiptMatchesCurrentLive(e.receipt)) {
          error = e.error;
          _changed();
        }
      } else if (_current(epoch) && !connectionRestoring) {
        error = e;
        _changed();
      }
    } finally {
      // A concurrent read may activate the host budget after the batch
      // starts. Keep its intent for the next permitted read.
      if (_current(epoch) && client.requestBackoffRemaining > Duration.zero) {
        _controlRefresh |= controlChanged;
        _recoveryRefresh |= recovering;
        _receiptRecoveryRefresh |= checkingReceipts;
      }
      _refreshRunning = false;
      _scheduleConnectedRefresh();
    }
  }

  void _cancelConnectedRefresh() {
    _connectedRefreshTimer?.cancel();
    _connectedRefreshTimer = null;
    _recoveryWindow?.cancel();
    _recoveryWindow = null;
    _recoveryRefresh = _controlRefresh = _receiptRecoveryRefresh = false;
  }

  Future<void> _refreshHistory() {
    ++_historyReloadEpoch;
    if (_historyReloadFlight != null) return _historyReloadFlight!;
    late final Future<void> flight;
    flight = _reloadHistory().whenComplete(() {
      if (identical(_historyReloadFlight, flight)) _historyReloadFlight = null;
    });
    return _historyReloadFlight = flight;
  }

  void _replaceDraftHistory() => _draftHistoryGeneration++;

  bool _mergeLatestHistory(
    ConversationEventPage page, {
    int? generation,
    required int latestRead,
  }) {
    if (!history.mergePage(
      page,
      generation: generation,
      latestRead: latestRead,
    )) {
      return false;
    }
    if (_errorFromHistoryReload && history.isLatestPageRead(latestRead)) {
      error = null;
    }
    _confirmDraftHistory(page, latestRead);
    return true;
  }

  void _confirmDraftHistory(ConversationEventPage page, int latestRead) {
    // Retire accepted previews only after the replacement latest page applies.
    // A failed read or a reconnect within the same history leaves them visible.
    if (_confirmedDraftHistoryGeneration == _draftHistoryGeneration ||
        !history.isLatestPageRead(latestRead) ||
        page.warnings.isNotEmpty) {
      return;
    }
    _confirmedDraftHistoryGeneration = _draftHistoryGeneration;
    _displayRevision++;
  }

  Future<void> _reloadHistory() async {
    while (valid && !_suspended) {
      final epoch = _loadEpoch,
          request = _historyReloadEpoch,
          pageEpoch = history.generation,
          latestRead = history.beginLatestPageRead();
      try {
        final page = await client.events(session.id);
        if (!_current(epoch)) return;
        if (request != _historyReloadEpoch) continue;
        _mergeLatestHistory(
          page,
          generation: pageEpoch,
          latestRead: latestRead,
        );
        _changed();
      } catch (e) {
        if (_current(epoch) &&
            request == _historyReloadEpoch &&
            history.generation == pageEpoch &&
            history.isLatestPageRead(latestRead)) {
          _recordConnectionFailure(e, DiagnosticRequest.history);
          error = e;
          _errorFromHistoryReload = true;
          _changed();
        }
      }
      if (request == _historyReloadEpoch) return;
    }
  }

  void suspend() {
    if (_disposed) return;
    final flush = _flushModelOnDeparture();
    if (flush != null) unawaited(flush);
    _suspended = true;
    _cancelNativeHandoffs();
    _historyProofScope = null;
    _cancelConnectedRefresh();
    _cancelResume();
    host.diagnostics.recordConnection(
      hostKey: client.connection.baseUri.origin,
      sessionKey: session.id,
      state: DiagnosticConnectionState.suspended,
    );
    ++_loadEpoch;
    ++_referenceEpoch;
    ++_capabilityEpoch;
    ++_historyReloadEpoch;
    unawaited(_subscription?.cancel());
    _subscription = null;
    for (final entry in draftUploads) {
      entry.cancellation?.cancel();
    }
    draftUploads = draftUploads
        .where((item) => item.status == DraftUploadStatus.failed)
        .toList();
    connected = loading = resolvingReferences = false;
    _controlsInitialized = false;
    _changed();
  }

  Future<void> refreshCapabilities() async {
    if (!valid ||
        _suspended ||
        !AgentKibClient.controlledAgents.contains(session.agent)) {
      return;
    }
    final epoch = _loadEpoch, request = ++_capabilityEpoch;
    try {
      final next = await client.sessionCapabilities(
        session.id,
        agent: session.agent,
      );
      if (_current(epoch) &&
          request == _capabilityEpoch &&
          next.sessionId == session.id) {
        capabilities = next;
        _changed();
      }
    } catch (e) {
      if (_current(epoch) && request == _capabilityEpoch) {
        _recordConnectionFailure(e, DiagnosticRequest.capabilities);
        error = e;
        _changed();
      }
    }
  }

  int _settingsLiveUpdate = 0;
  (int, int)? _settingsCalibration;
  bool _calibratingSettings = false;

  /// The composer refreshes stale settings on idle revisions. An open
  /// DeepSeek Harness form also needs the latest per-field permissions while
  /// the host permits settings during a native turn.
  void _calibrateSettings({bool forForm = false}) {
    final value = live;
    final features = capabilities;
    if (!valid ||
        _suspended ||
        (!loadHistory && !forForm) ||
        value == null ||
        _calibratingSettings ||
        _savingModel ||
        _modelEdits.isNotEmpty ||
        features?.features.containsKey('settings') != true) {
      return;
    }
    final activeForm =
        forForm &&
        session.agent == 'deepseek-harness' &&
        value.status == 'running' &&
        features?.allows('settings') == true;
    final observation = (value.revision, _settingsLiveUpdate);
    if ((value.status != 'idle' && !activeForm) ||
        (!forForm && _carriesOwnSettings(value)) ||
        settings?.revision == value.revision ||
        _acknowledgedModelSettings?.revision == value.revision ||
        _settingsCalibration == observation) {
      return;
    }
    // A retry needs a new host settings signal or revision, even if the
    // previous read failed. Local edits and stream text do not count.
    _settingsCalibration = observation;
    _calibratingSettings = true;
    unawaited(
      refreshSettings().whenComplete(() {
        _calibratingSettings = false;
        if (valid &&
            !_suspended &&
            (live?.revision, _settingsLiveUpdate) != observation) {
          _calibrateSettings();
          _changed(); // An open form may also follow the new observation.
        }
      }),
    );
  }

  /// The form also needs the writable fields and choices that a live summary
  /// may omit even when it identifies this session.
  void calibrateSettingsForForm() => _calibrateSettings(forForm: true);

  /// Whether [value] carries this conversation's settings in full, as a
  /// settings read does.
  bool _carriesOwnSettings(LiveState value) {
    try {
      return value.settings?.sessionId == session.id;
    } on FormatException {
      return false;
    } on TypeError {
      return false;
    }
  }

  Future<void> refreshSettings() async {
    if (!valid ||
        _suspended ||
        capabilities?.features.containsKey('settings') != true) {
      return;
    }
    final epoch = _loadEpoch,
        revision = live?.revision,
        request = ++_settingsEpoch;
    try {
      final value = await client.sessionSettings(
        session.id,
        agent: session.agent,
      );
      if (_current(epoch) &&
          request == _settingsEpoch &&
          value.sessionId == session.id &&
          live?.revision == revision) {
        if (_projectSettings(value) == null) return;
        // The form needs the host's writable fields and full options, while
        // the composer reads only its validated projection.
        settings = value;
        if (value.revision >= (_acknowledgedModelSettings?.revision ?? 0)) {
          _acknowledgedModelSettings = null;
        }
        host.rememberSessionSettings(value);
        _changed();
      }
    } catch (e) {
      // Settings are optional; reading the conversation must still work.
      if (_current(epoch) && request == _settingsEpoch) {
        _recordConnectionFailure(e, DiagnosticRequest.settings);
      }
    }
  }

  /// Pages one "load earlier" may read: after a restart it pages back through
  /// what is shown before it reaches older messages.
  static const _olderPageBudget = 20;

  /// Loads the messages before the oldest one shown. The computer keeps a
  /// cursor only for a while and can drop it sooner (a restart, many newer
  /// reads, history now read from another source); when reading by it fails,
  /// this starts once more from the newest page and pages back until a page
  /// brings messages that are not shown yet. When the newest page shares
  /// nothing with what is shown, the conversation starts over from it.
  Future<void> more() async {
    var cursor = nextCursor;
    final epoch = _loadEpoch;
    var pageEpoch = history.generation;
    if (!valid || _suspended || loadingMore || cursor == null) return;
    loadingMore = true;
    _changed();
    try {
      final shown = {for (final item in history.items) item.id};
      var restarted = false;
      for (var read = 0; cursor != null && read < _olderPageBudget; read++) {
        final ConversationEventPage page;
        try {
          page = await client.events(session.id, cursor: cursor);
        } catch (e) {
          if (!_current(epoch) || history.generation != pageEpoch) return;
          // D04: rebuild from the newest page at most once only for stale cursor
          // errors; other failures retain the loaded page, error, and live state.
          if (restarted || !isStaleHistoryCursorError(e)) {
            rethrow;
          }
          restarted = true;
          final latestRead = history.beginLatestPageRead();
          final latest = await client.events(session.id);
          if (!_current(epoch) ||
              history.generation != pageEpoch ||
              !history.isLatestPageRead(latestRead)) {
            return;
          }
          if (!latest.events.any((item) => shown.contains(item.id))) {
            history.clear();
            _mergeLatestHistory(latest, latestRead: latestRead);
            return;
          }
          if (!history.restartPaging(
            latest,
            generation: pageEpoch,
            latestRead: latestRead,
          )) {
            return;
          }
          _confirmDraftHistory(latest, latestRead);
          pageEpoch = history.generation;
          cursor = history.nextCursor;
          _changed();
          continue;
        }
        if (!_current(epoch) ||
            !history.mergePage(page, older: true, generation: pageEpoch)) {
          return;
        }
        if (page.events.any((item) => !shown.contains(item.id))) break;
        cursor = page.nextCursor;
      }
    } catch (e) {
      if (_current(epoch) && history.generation == pageEpoch) error = e;
    } finally {
      if (!_disposed) {
        loadingMore = false;
        _changed();
      }
    }
  }

  Future<ControlResult> run(
    Future<ControlResult> Function(ControlContext context) action, {
    bool Function(Object error)? recordError,
  }) async {
    final context = controlContext;
    return _runOperation(() => action(context), recordError: recordError);
  }

  Future<ControlResult> _runOperation(
    Future<ControlResult> Function() action, {
    bool refreshSendRefusal = false,
    bool Function(Object error)? recordError,
  }) async {
    final epoch = _loadEpoch;
    acting = true;
    error = null;
    _changed();
    try {
      final delivered = _liveDelivery;
      final result = await action();
      if (!valid) throw const ApiException('connection_closed');
      final next = result.live;
      final before = live;
      if (_current(epoch) &&
          next != null &&
          next.sessionId == session.id &&
          (before != null && !_sameLiveRevisionSource(before, next)
              ? delivered == _liveDelivery
              : next.revision >= (before?.revision ?? -1))) {
        live = next;
      }
      return result;
    } catch (e) {
      if (refreshSendRefusal && e is ApiException) {
        await _refreshAfterSendRefusal(e, epoch);
      }
      if (valid && (recordError?.call(e) ?? true)) error = e;
      rethrow;
    } finally {
      if (valid) {
        try {
          final next = await client.pendingControls();
          if (valid) _setPending(next);
        } catch (e) {
          if (valid) error = e;
        }
      }
      if (!_disposed) {
        acting = false;
        _changed();
        if (valid) unawaited(refreshCapabilities());
      }
    }
  }

  Future<void> _refreshAfterSendRefusal(ApiException refusal, int epoch) async {
    final contract = AgentKibRemoteContract
        .remoteErrorContract['sendAdmissionRevisionUnavailable']!;
    final http = contract['http'] as Map<String, Object?>;
    if (refusal.controlOutcome != 'not-dispatched' ||
        refusal.code != http['reasonFor'] ||
        refusal.reason != contract['code'] ||
        refusal.statusCode != http['status'] ||
        !_current(epoch) ||
        !host.isForeground) {
      return;
    }
    final delivery = _liveDelivery;
    try {
      final next = await _diagnoseRequest(
        DiagnosticRequest.live,
        epoch,
        () => client.live(session.id),
      );
      if (!_current(epoch) ||
          !host.isForeground ||
          next.sessionId != session.id ||
          delivery != _liveDelivery ||
          !_shouldApplyRefreshedLive(next)) {
        return;
      }
      live = next;
      streamText = next.streamText;
      _liveDelivery++;
      _settingsLiveUpdate++;
      _calibrateSettings();
    } catch (_) {
      // Keep the proven refusal and its draft even when this read fails.
    }
  }

  bool _shouldApplyRefreshedLive(LiveState next) {
    final before = live;
    // Each execution source has its own revision counter.
    return before == null ||
        !_sameLiveRevisionSource(before, next) ||
        next.revision >= before.revision;
  }

  bool _sameLiveRevisionSource(LiveState before, LiveState next) =>
      next.json['runtimeBootId'] == before.json['runtimeBootId'] &&
      next.executionMode == before.executionMode &&
      next.json['connectionGeneration'] == before.json['connectionGeneration'];

  void updateDraft(String text) {
    if (_draftText != text) {
      _draftText = text;
      ++_referenceEpoch;
      if (_lastNotDispatchedOperation != null) {
        _lastNotDispatchedOperation = null;
        _changed();
      }
    }
  }

  bool fitsMessage(String text) => validMessage(
    text,
    access: host.access,
    routeLimitBytes: live?.messageTextLimitBytes,
  );

  bool validDraft(String text) =>
      fitsMessage(text) &&
      invalidAttachmentIds.isEmpty &&
      references.length <= 5 &&
      (references.isEmpty ||
          resolvedReferences.length == references.length &&
              List.generate(
                references.length,
                (index) => sameJson(
                  references[index].json,
                  resolvedReferences[index].reference.json,
                ),
              ).every((value) => value) &&
              utf8
                      .encode(
                        resolvedReferences.map((item) => item.content).join(),
                      )
                      .length <=
                  8192 &&
              fitsMessage(_messageWithReferences(text, resolvedReferences)));
  Future<List<ResolvedHistoryReference>> _resolve(
    List<HistoryReference> values,
    String text,
  ) async {
    if (!fitsMessage(text) || values.length > 5) {
      throw const ApiException(
        'invalid_message',
        controlOutcome: 'not-dispatched',
      );
    }
    if (values.isEmpty) return [];
    if (host.access?.historySearch != true ||
        host.access?.device?.send != true ||
        values.any((value) => !_validReference(value))) {
      throw const ApiException(
        'invalid_history_reference',
        controlOutcome: 'not-dispatched',
      );
    }
    final scope = _historyScope;
    final result = await client.historyReferences(values);
    if (!valid ||
        scope != _historyScope ||
        host.access?.historySearchScope != scope ||
        host.access?.historySearch != true ||
        host.access?.device?.send != true) {
      throw const ApiException(
        'history_reference_unavailable',
        controlOutcome: 'not-dispatched',
      );
    }
    final resolved = result.references;
    if (resolved.length != values.length ||
        List.generate(
          values.length,
          (i) =>
              !sameJson(values[i].json, resolved[i].reference.json) ||
              resolved[i].content.length != values[i].end - values[i].start,
        ).any((value) => value) ||
        utf8.encode(resolved.map((item) => item.content).join()).length >
            8192 ||
        !fitsMessage(_messageWithReferences(text, resolved))) {
      throw const ApiException(
        'history_reference_limit',
        controlOutcome: 'not-dispatched',
      );
    }
    return resolved;
  }

  Future<void> addReference(HistoryReference reference, {String? text}) async {
    if (!valid || _suspended || acting || resolvingReferences) {
      throw const ApiException(
        'operation_unavailable',
        controlOutcome: 'not-dispatched',
      );
    }
    if (references.any((value) => sameJson(value.json, reference.json))) return;
    // The picker can pass the same reference again after it was removed.
    // Give each selection its own identity for late receipt cleanup.
    final selection = HistoryReference.fromJson(reference.json);
    final next = [...references, selection],
        epoch = _loadEpoch,
        request = ++_referenceEpoch;
    final input = text ?? _draftText;
    final flight = _referenceFlight = Object();
    resolvingReferences = true;
    _changed();
    try {
      final result = await _resolve(next, input);
      if (!_current(epoch) || request != _referenceEpoch) {
        throw const ApiException(
          'stale_reference',
          controlOutcome: 'not-dispatched',
        );
      }
      // A receipt can settle while resolution is in flight. Keep the new
      // selection without restoring any submitted references it removed.
      final retained = [...references, selection];
      references = retained;
      resolvedReferences = [
        for (final (index, value) in next.indexed)
          if (retained.any((reference) => identical(reference, value)))
            result[index],
      ];
    } finally {
      if (!_disposed && identical(_referenceFlight, flight)) {
        resolvingReferences = false;
        _changed();
      }
    }
  }

  void removeReference(HistoryReference reference) {
    if (!valid || acting) return;
    ++_referenceEpoch;
    references = references
        .where((value) => !sameJson(value.json, reference.json))
        .toList();
    resolvedReferences = resolvedReferences
        .where((value) => !sameJson(value.reference.json, reference.json))
        .toList();
    _changed();
  }

  Future<ControlResult> send(String text) => submitDraft('send', text);

  void recordDraftFailure(Object failure) {
    if (!valid || error != null || relaySendFailure != null) return;
    error = failure;
    _changed();
  }

  /// 斜杠命令触发的无参会话动作（Codex `/compact`、`/stop`）。走 [run]，
  /// 结果未知时只记录、绝不自动重发。
  Future<ControlResult> commandAction(
    String action, {
    JsonMap parameters = const {},
  }) => runComposerAction(
    (context) => client.sessionAction(
      action,
      context,
      agent: session.agent,
      parameters: parameters,
    ),
  );

  Future<ControlResult> runComposerAction(
    Future<ControlResult> Function(ControlContext context) action,
  ) async {
    final preparation = _prepareComposerMutation();
    if (preparation != null) await preparation;
    final context = _contextAfterModelSettings(controlContext, live!);
    return _runOperation(() => action(context));
  }

  Future<ControlResult> _appendDraft(
    ControlContext context,
    JsonMap parameters,
    int epoch,
  ) async {
    final before = live;
    Future<ControlResult> attempt(ControlContext value) => client.sessionAction(
      'queue-add',
      value,
      agent: session.agent,
      parameters: parameters,
    );
    try {
      return await attempt(context);
    } on ApiException catch (error) {
      if (error.controlOutcome != 'not-dispatched' ||
          !{
            'stale_state',
            'stale-Claude-revision',
          }.contains(error.reason ?? error.code) ||
          before == null ||
          before.json['queueAppendScope'] == null ||
          before.json['runtimeBootId'] == null) {
        rethrow;
      }
      bool current() =>
          _current(epoch) &&
          connected &&
          host.isForeground &&
          host.access?.bootId == context.bootId &&
          host.access?.device?.advancedControl == true &&
          capabilities?.allows('queue-add') == true &&
          capabilities?.reason != 'control-outcome-unconfirmed' &&
          host.catalog?.sessions.any(
                (row) =>
                    row.id == session.id &&
                    row.agent == session.agent &&
                    row.workspaceId == session.workspaceId,
              ) ==
              true;
      if (!current()) rethrow;
      final next = await _refreshQueueAppend(current, context.bootId);
      if (next == null || !current() || !_sameQueueAppend(before, next)) {
        rethrow;
      }
      return attempt(ControlContext.from(host.access!, next));
    }
  }

  Future<LiveState?> _refreshQueueAppend(
    bool Function() current,
    String bootId,
  ) async {
    try {
      final access = await client.access();
      if (!current() ||
          !access.approved ||
          access.bootId != bootId ||
          access.device?.id != _deviceId ||
          access.device?.advancedControl != true) {
        return null;
      }
      return await client.live(session.id);
    } on ApiException {
      return null;
    }
  }

  bool _sameQueueAppend(LiveState before, LiveState next) =>
      next.sessionId == before.sessionId &&
      _sameLiveRevisionSource(before, next) &&
      sameJson(
        next.json['queueAppendScope'],
        before.json['queueAppendScope'],
      ) &&
      (before.executionMode != 'claude-managed' ||
          ({null, 'agentkib'}.contains(next.json['executionLocation']) &&
              next.json['ownershipReason'] == null)) &&
      next.status != 'outcome-unknown' &&
      next.reason != 'control-outcome-unconfirmed' &&
      next.revision >= 0 &&
      next.revision <= 9007199254740991;

  Future<ControlResult> submitDraft(String operation, String text) async {
    if (_submitted.where((draft) => !draft.nativeWaitEnded).length >= 100 ||
        !canSubmitDraft(operation, text: text)) {
      throw const ApiException(
        'operation_unavailable',
        controlOutcome: 'not-dispatched',
      );
    }
    final useSendAdmission = operation == 'send' && _usesSendAdmission(text);
    final admissionSnapshot = useSendAdmission ? live : null;
    final admissionContext = admissionSnapshot == null
        ? null
        : ControlContext.from(host.access!, admissionSnapshot);
    final preparation = _prepareComposerMutation(
      draftSubmitted: true,
      useSendAdmission: useSendAdmission,
    );
    final viaRelay =
        !useSendAdmission && operation == 'send' && canSendViaRelaySnapshot;
    // The managed Claude runner uses the host request UUID for the native
    // user-message ID. Other routes do not promise that identity.
    final bindsNativeMessage =
        !viaRelay &&
        session.agent == 'claude-code' &&
        live?.executionMode == 'claude-managed' &&
        operation == 'send' &&
        !text.trimLeft().startsWith('/');
    final draft = _SubmittedDraft(
      operation,
      text,
      [...attachments],
      [...references],
      [..._draftResources],
      viaRelay: viaRelay,
      resolved: [...resolvedReferences],
      waitsForSettings: preparation != null,
    )..requestId = const Uuid().v4();
    if (bindsNativeMessage) draft.nativeMessageId = draft.requestId;
    draft.previewId = draft.nativeMessageId ?? 'submitted:${draft.requestId}';
    if (displayItems.lastOrNull case final previous?) {
      draft.anchor = previous.id;
    }
    draft.messageReceiptDeadline = DateTime.now().add(
      const Duration(minutes: 2),
    );
    final epoch = _loadEpoch;
    final previousUncertain = _uncertainSend;
    if (viaRelay) relaySendFailure = null;
    _lastNotDispatchedOperation = null;
    var dispatched = false;
    _submitted.add(draft);
    _displayRevision++;
    _restoreDraft(_SubmittedDraft('send', '', [], [], [], viaRelay: false));
    _changed();
    void archivePreviousUncertain() {
      if (previousUncertain == null ||
          !identical(_uncertainSend, previousUncertain) ||
          previousUncertain.phase != _DraftPhase.unknown) {
        return;
      }
      final prevId = previousUncertain.requestId;
      if (prevId == null) return;
      if (!_priorUncertainSends.any((item) => item.requestId == prevId)) {
        _priorUncertainSends.add(previousUncertain);
      }
      _uncertainSend = null;
    }

    try {
      // The preview owns the submitted input. Edits made while the settings
      // receipt settles belong to the next draft.
      if (preparation != null) await preparation;
      final turnId = live?.turnId, revision = live?.revision;
      final context = viaRelay
          ? null
          : (admissionContext ??
                    _contextAfterModelSettings(controlContext, live!))
                .withRequestId(draft.requestId!);
      final result = await _runOperation(() async {
        await _resolve(draft.references, text);
        final current = live;
        final sameManagedSteer =
            operation == 'steer' &&
            !viaRelay &&
            session.agent == 'claude-code' &&
            context != null &&
            current?.hasProgressForManagedClaudeSteer(context) == true;
        if (!_current(epoch) ||
            (useSendAdmission &&
                (!_hasSendAdmissionRoute ||
                    current?.supportsSendAdmission(host.access) != true)) ||
            (!useSendAdmission &&
                !viaRelay &&
                (!connected ||
                    (current?.revision != revision && !sameManagedSteer))) ||
            (operation == 'steer' && current?.turnId != turnId) ||
            (operation == 'send'
                ? host.access?.device?.send != true
                : host.access?.device?.advancedControl != true ||
                      capabilities?.allows(operation) != true) ||
            draft.attachments.isNotEmpty &&
                (host.access?.device?.attachments != true ||
                    draft.attachments.any(
                      (item) =>
                          invalidAttachmentIds.contains(item.id) ||
                          _pendingAttachmentValidationIds.contains(item.id),
                    ) ||
                    !draft.attachments.every(
                      (item) => _acceptsAttachment(item.mime),
                    )) ||
            draft.resources.isNotEmpty &&
                capabilities?.allows('resources') != true) {
          throw const ApiException(
            'operation_unavailable',
            controlOutcome: 'not-dispatched',
          );
        }
        dispatched = true;
        draft.historyGeneration = _draftHistoryGeneration;
        if (session.agent == 'claude-code' &&
            (operation == 'send' || operation == 'steer')) {
          draft.nativeHandoff = switch (current?.executionMode) {
            'claude-follower' => _NativeInputHandoff.bridge,
            'claude-managed' when operation == 'steer' =>
              _NativeInputHandoff.steer,
            _ => null,
          };
        }
        if (bindsNativeMessage) {
          // Match the desktop/Web receipt grace period, counted from dispatch.
          draft.messageReceiptDeadline = DateTime.now().add(
            const Duration(minutes: 2),
          );
        }
        final attachmentIds = draft.attachments
            .map((value) => value.id)
            .toList();
        final historyReferences = draft.references
            .map((value) => value.json)
            .toList();
        if (viaRelay) {
          return client.sendWithHttpSnapshot(
            session.id,
            text: text,
            attachmentIds: attachmentIds,
            resourceIds: draft.resources,
            historyReferences: draft.references,
            isCurrent: () => _current(epoch) && host.isForeground,
            requestId: draft.requestId,
          );
        }
        if (operation != 'send') {
          final parameters = <String, Object?>{
            'text': text,
            if (operation == 'steer') 'turnId': turnId,
            if (attachmentIds.isNotEmpty) 'attachmentIds': attachmentIds,
            if (draft.resources.isNotEmpty) 'resourceIds': draft.resources,
            if (historyReferences.isNotEmpty)
              'historyReferences': historyReferences,
          };
          if (operation == 'queue-add') {
            return _appendDraft(context!, parameters, epoch);
          }
          return client.sessionAction(
            operation,
            context!,
            agent: session.agent,
            parameters: parameters,
          );
        }
        if (admissionSnapshot != null) {
          draft.admissionAttempt = _admissionTurn(draft.requestId!, current);
          return client.sendWithAdmission(
            context!,
            shown: admissionSnapshot,
            text: text,
            attachmentIds: attachmentIds,
            resourceIds: draft.resources,
            historyReferences: draft.references,
            isCurrent: () =>
                _current(epoch) &&
                _hasSendAdmissionRoute &&
                live?.supportsSendAdmission(host.access) == true,
            onRefresh: (fresh) {
              live = fresh;
              _liveDelivery++;
              _settingsLiveUpdate++;
              _calibrateSettings();
              host.synchronizeAccess();
              _changed();
            },
            onRetry: (requestId) {
              draft.requestId = requestId;
              draft.admissionAttempt = _admissionTurn(requestId, live);
              if (bindsNativeMessage) draft.nativeMessageId = requestId;
            },
          );
        }
        return client.send(
          context!,
          text: text,
          attachmentIds: attachmentIds,
          resourceIds: draft.resources,
          historyReferences: draft.references,
        );
      }, refreshSendRefusal: operation == 'send');
      if (_current(epoch) &&
          (result.requestId == null || result.requestId == draft.requestId) &&
          (result.sessionId == null || result.sessionId == session.id)) {
        _applyNativeMessageEvidence(draft, result);
      }
      if (result.accepted) {
        if (_current(epoch) &&
            result.requestId == draft.requestId &&
            result.sessionId == session.id) {
          _rememberAcceptedAdmissionTurn(draft, result.json['runtimeBootId']);
        }
        archivePreviousUncertain();
        _acknowledge(draft, receiptChecked: result.reconciled);
      } else {
        archivePreviousUncertain();
        draft.phase = _DraftPhase.unknown;
        _displayRevision++;
        draft.requestId = result.requestId ?? draft.requestId;
        _uncertainSend = draft;
        _recordDraftResult(draft, DiagnosticReceiptOutcome.unknown);
        if (watch && !connectionRestoring) _controlRefresh = true;
        _changed();
        if (viaRelay && connectionRestoring) unawaited(_checkRelayReceipt());
      }
      return result;
    } catch (e) {
      if (_current(epoch) && dispatched) {
        _recordConnectionFailure(e, DiagnosticRequest.forSubmission(operation));
      }
      if (viaRelay && valid && e is ApiException && !e.outcomeUnknown) {
        relaySendFailure = e;
        _changed();
      } else if (viaRelay && valid && !dispatched) {
        relaySendFailure = const ApiException('operation_unavailable');
        _changed();
      }
      if (valid &&
          dispatched &&
          (e is! ApiException || e.controlOutcome != 'not-dispatched')) {
        archivePreviousUncertain();
        final knownIds = <String>{
          ?previousUncertain?.requestId,
          for (final prior in _priorUncertainSends) ?prior.requestId,
        };
        draft.phase = _DraftPhase.unknown;
        _displayRevision++;
        if (e is ApiException && e.requestId != null) {
          draft.requestId = e.requestId;
        }
        // The stored fallback is useful for reading a receipt, but does not
        // identify a native message we can label.
        draft.requestId ??= pending
            .where(
              (item) =>
                  item.kind == operation &&
                  item.sessionId == session.id &&
                  !knownIds.contains(item.requestId),
            )
            .lastOrNull
            ?.requestId;
        _uncertainSend = draft;
        _recordDraftResult(draft, DiagnosticReceiptOutcome.unknown);
        if (watch && !connectionRestoring) _controlRefresh = true;
        _changed();
        if (viaRelay && connectionRestoring) unawaited(_checkRelayReceipt());
      } else if (valid &&
          (!dispatched ||
              e is ApiException && e.controlOutcome == 'not-dispatched')) {
        archivePreviousUncertain();
        if (identical(_uncertainSend, previousUncertain)) {
          _uncertainSend = null;
        }
        _refuseDraft(draft);
        _lastNotDispatchedOperation = hasDraft && !_submitted.contains(draft)
            ? operation
            : null;
        _recordDraftResult(draft, DiagnosticReceiptOutcome.notDispatched);
        _changed();
      }
      if (!dispatched && e is ApiException && e.outcomeUnknown) {
        // Reconciliation belongs to the settings request. This message never
        // reached the host and must only be sent by a new explicit action.
        throw const ApiException(
          'operation_unavailable',
          controlOutcome: 'not-dispatched',
        );
      }
      rethrow;
    } finally {
      if ((viaRelay || useSendAdmission) && identical(host.client, client)) {
        host.synchronizeAccess();
      }
    }
  }

  Future<T> _diagnoseRequest<T>(
    DiagnosticRequest request,
    int epoch,
    Future<T> Function() run,
  ) async {
    try {
      return await run();
    } catch (error) {
      if (_current(epoch)) _recordConnectionFailure(error, request);
      rethrow;
    }
  }

  Future<ControlReceipt> _readDiagnosticReceipt(String requestId, int epoch) =>
      _diagnoseRequest(
        DiagnosticRequest.receipt,
        epoch,
        () => client.receipt(requestId),
      );

  void _recordConnectionFailure(Object error, DiagnosticRequest request) =>
      host.diagnostics.recordError(
        error,
        source: DiagnosticErrorSource.conversation,
        request: request,
        hostKey: client.connection.baseUri.origin,
        sessionKey: session.id,
      );

  Future<void> _checkRelayReceipt() async {
    if (_uncertainSend?.viaRelay != true ||
        !valid ||
        _suspended ||
        !host.isForeground ||
        (!connected && !client.canSendWithHttpSnapshot)) {
      return;
    }
    try {
      // The POST is never replayed. Pending or unavailable receipts stay
      // visible passively and can be checked automatically on reconnect.
      await reconcile();
    } catch (_) {
      // The failed read was recorded at the request boundary.
    }
  }

  void _applyNativeMessageEvidence(_SubmittedDraft draft, ControlResult? ack) {
    if (session.agent != 'claude-code' ||
        (draft.operation != 'send' && draft.operation != 'steer') ||
        ack == null ||
        draft.nativeWaitEnded) {
      return;
    }
    if (ack.endsNativeMessageWait) {
      draft.nativeWaitEnded = true;
      _displayRevision++;
    } else if (ack.nativeMessageId case final id?
        when id != draft.nativeMessageId) {
      draft.nativeMessageId = id;
      _displayRevision++;
    }
  }

  bool _receiptMatchesDraft(ControlReceipt receipt, _SubmittedDraft draft) =>
      receipt.found &&
      receipt.requestId == draft.requestId &&
      receipt.json['recovery'] == null &&
      receipt.sessionId == session.id &&
      receipt.operation == draft.operation;

  void _cancelNativeHandoffs() {
    for (final cancellation in _handoffCancellations.values) {
      cancellation.cancel();
    }
  }

  Future<void> _completeNativeHandoff(_SubmittedDraft draft) async {
    final epoch = _loadEpoch;
    final cancellation = _handoffCancellations[draft] = CancellationToken();
    final deadline = Timer(_nativeHandoffLimit, cancellation.cancel);
    try {
      await Future.any<void>([
        cancellation.whenCancelled,
        _readHandoffEvidence(draft, epoch, cancellation),
      ]);
    } finally {
      deadline.cancel();
      cancellation.cancel();
      _handoffCancellations.remove(draft);
      if (valid) {
        _bindLoadedDrafts();
        if (draft.nativeMessageId == null) {
          draft.nativeWaitEnded = true;
          if (_submitted.remove(draft)) _displayRevision++;
        }
        _changed();
      }
    }
  }

  Future<void> _readHandoffEvidence(
    _SubmittedDraft draft,
    int epoch,
    CancellationToken cancellation,
  ) async {
    try {
      if (draft.nativeHandoff == _NativeInputHandoff.bridge) {
        // The bridge POST doesn't include the native UUID. A single scoped
        // receipt read can supply it without replaying or delaying the POST.
        final receipt = await client.handoffReceipt(
          draft.requestId!,
          cancellation,
        );
        if (!cancellation.isCancelled &&
            _current(epoch) &&
            receipt.status == 'accepted' &&
            _receiptMatchesDraft(receipt, draft)) {
          _applyNativeMessageEvidence(draft, receipt.ack);
        }
      } else {
        // A normal history read has its own owner and may outlive this preview.
        if (_historyReloadFlight case final flight?) {
          await flight;
          return;
        }
        final before = items, generation = history.generation;
        final reload = _historyReloadEpoch;
        final page = await client.handoffEvents(session.id, cancellation);
        if (!cancellation.isCancelled &&
            _current(epoch) &&
            reload == _historyReloadEpoch &&
            identical(before, items)) {
          history.mergePage(page, generation: generation);
        }
      }
    } on ApiException {
      // An enrichment read does not change the successful dispatch result.
    } on FormatException {
      // An invalid receipt cannot identify a native row.
    }
  }

  void _acknowledge(_SubmittedDraft draft, {bool receiptChecked = false}) {
    if (!valid) return;
    _recordDraftResult(draft, DiagnosticReceiptOutcome.accepted);
    draft.phase = _DraftPhase.accepted;
    _displayRevision++;
    _bindLoadedDrafts();
    final retired = _previewIsRetired(draft);
    final readEvidence =
        !retired &&
        draft.nativeMessageId == null &&
        (draft.nativeHandoff == _NativeInputHandoff.steer ||
            draft.nativeHandoff == _NativeInputHandoff.bridge &&
                !receiptChecked) &&
        draft.requestId != null &&
        loadHistory &&
        _current(_loadEpoch);
    if (retired || !readEvidence && draft.nativeMessageId == null) {
      _submitted.remove(draft);
    }
    for (final sent in draft.attachments) {
      if (attachments.any((current) => current.id == sent.id)) continue;
      attachmentImagePaths.remove(sent.id);
      attachmentImagePreviews.remove(sent.id);
      attachmentContentPreviews.remove(sent.id);
      compressedAttachmentIds.remove(sent.id);
      unawaited(PhotoCopies.release(_photoCopies.remove(sent.id)));
    }
    acknowledgedDraft = _draftText == draft.text && hasDraft
        ? null
        : draft.text;
    draftAcknowledgement++;
    if (identical(_uncertainSend, draft)) _uncertainSend = null;
    if (readEvidence) unawaited(_completeNativeHandoff(draft));
    _changed();
  }

  bool _matchesDraftPayload(_SubmittedDraft draft, String text) =>
      draft.text == text &&
      listEquals(draft.resources, resourceIds) &&
      listEquals(
        draft.attachments.map((item) => item.id).toList(),
        attachments.map((item) => item.id).toList(),
      ) &&
      sameJson(
        draft.references.map((item) => item.json).toList(),
        references.map((item) => item.json).toList(),
      );

  Future<void> _checkUncertainDraft() async {
    final epoch = _loadEpoch;
    final draft = _uncertainSend, requestId = _uncertainSend?.requestId;
    if (draft != null && requestId != null) {
      final receipt = await _readDiagnosticReceipt(requestId, epoch);
      if (_current(epoch) &&
          identical(draft, _uncertainSend) &&
          !receipt.found) {
        _recordDraftResult(draft, DiagnosticReceiptOutcome.notFound);
        _changed();
      } else if (_current(epoch) &&
          identical(draft, _uncertainSend) &&
          receipt.found &&
          receipt.requestId == requestId) {
        if (receipt.isLegacyPrepared) {
          _uncertainSend = null;
          _refuseDraft(draft);
          if (attachments.isNotEmpty) {
            _pendingAttachmentValidationIds.addAll(
              attachments.map((item) => item.id),
            );
          }
          _changed();
        } else if (_receiptMatchesDraft(receipt, draft)) {
          _applyNativeMessageEvidence(draft, receipt.ack);
          if (receipt.status == 'accepted') {
            if (live?.turnId == requestId) {
              _rememberAcceptedAdmissionTurn(draft, receipt.runtimeBootId);
            }
            _acknowledge(draft, receiptChecked: true);
            if (attachments.isNotEmpty) {
              _pendingAttachmentValidationIds.addAll(
                attachments.map((item) => item.id),
              );
              _changed();
            }
          } else if (receipt.status == 'not-dispatched') {
            _recordDraftResult(draft, DiagnosticReceiptOutcome.notDispatched);
            _uncertainSend = null;
            _refuseDraft(draft);
            _lastNotDispatchedOperation = !_submitted.contains(draft)
                ? draft.operation
                : null;
            if (attachments.isNotEmpty) {
              _pendingAttachmentValidationIds.addAll(
                attachments.map((item) => item.id),
              );
            }
            _changed();
          }
        }
      }
    }
    for (final prior in List.of(_priorUncertainSends)) {
      if (!_current(epoch)) return;
      final priorId = prior.requestId;
      if (priorId == null) {
        _retirePriorSend(prior);
        continue;
      }
      final receipt = await _readDiagnosticReceipt(priorId, epoch);
      if (!_current(epoch)) return;
      if (!receipt.found) {
        _recordDraftResult(prior, DiagnosticReceiptOutcome.notFound);
        continue;
      }
      if (receipt.requestId != priorId) continue;
      if (receipt.isLegacyPrepared) {
        _retirePriorSend(prior);
        continue;
      }
      if (!_receiptMatchesDraft(receipt, prior)) continue;
      _applyNativeMessageEvidence(prior, receipt.ack);
      if (receipt.status == 'accepted') {
        if (live?.turnId == priorId) {
          _rememberAcceptedAdmissionTurn(prior, receipt.runtimeBootId);
        }
        _acknowledge(prior, receiptChecked: true);
        _retirePriorSend(prior);
      } else if (receipt.status == 'not-dispatched') {
        _recordDraftResult(prior, DiagnosticReceiptOutcome.notDispatched);
        _refuseDraft(prior);
        _retirePriorSend(prior);
      }
    }
  }

  void _retirePriorSend(_SubmittedDraft draft) {
    if (_priorUncertainSends.remove(draft)) _changed();
  }

  void _recordDraftResult(
    _SubmittedDraft draft,
    DiagnosticReceiptOutcome outcome,
  ) {
    host.diagnostics.recordReceipt(
      hostKey: client.connection.baseUri.origin,
      sessionKey: session.id,
      operation: DiagnosticOperation.fromWire(draft.operation),
      outcome: outcome,
    );
  }

  Future<void> reconcile() => _reconcile(refreshState: true);

  Future<void> _reconcile({
    required bool refreshState,
    bool deferReceiptError = false,
  }) async {
    if (!valid || _suspended || _reconciling || resolvingReferences) return;
    final epoch = _loadEpoch;
    final previousError = error;
    final hadUnsettledControls = _hasUnsettledControls;
    _reconciling = true;
    _changed();
    try {
      await _checkUncertainDraft();
      await _checkModelReceipt();
      final receiptFailures = await _checkInteractionReceipt();
      if (!_current(epoch)) return;
      final value = await _diagnoseRequest(
        DiagnosticRequest.pendingControls,
        epoch,
        client.reconcilePending,
      );
      if (!_current(epoch)) return;
      _setPending(value);
      if (!refreshState) {
        await _revalidateAttachments(epoch);
        final visibleFailure = _firstVisibleInteractionReceiptFailure(
          receiptFailures,
          epoch,
        );
        if (visibleFailure != null) {
          throw deferReceiptError
              ? _DeferredInteractionReceiptError(
                  visibleFailure.error,
                  visibleFailure.receipt,
                )
              : visibleFailure.error;
        }
        // Rechecking only the draft's attachments cannot resolve an unrelated
        // operation error.
        if (hadUnsettledControls &&
            _current(epoch) &&
            _controlsInitialized &&
            !_hasUnsettledControls &&
            identical(error, previousError)) {
          error = null;
        }
        return;
      }
      final delivered = _liveDelivery;
      final state = await _diagnoseRequest(
        DiagnosticRequest.live,
        epoch,
        () => client.live(session.id),
      );
      if (_current(epoch) && state.sessionId == session.id) {
        if (delivered == _liveDelivery && _shouldApplyRefreshedLive(state)) {
          live = state;
          streamText = state.streamText;
        }
        _controlsInitialized = client.supportsControl;
      }
      if (_current(epoch)) await _revalidateAttachments(epoch);
      final visibleFailure = _firstVisibleInteractionReceiptFailure(
        receiptFailures,
        epoch,
      );
      if (visibleFailure != null) {
        throw deferReceiptError
            ? _DeferredInteractionReceiptError(
                visibleFailure.error,
                visibleFailure.receipt,
              )
            : visibleFailure.error;
      }
      if (_current(epoch) &&
          state.sessionId == session.id &&
          identical(error, previousError)) {
        error = null;
      }
    } finally {
      if (!_disposed) {
        _reconciling = false;
        _changed();
      }
    }
  }

  bool get _canReconcileManaged =>
      valid &&
      !_suspended &&
      client.supportsControl &&
      host.access?.experimentalEnabled == true &&
      host.access?.device?.manage == true &&
      ['codex', 'claude-code'].contains(session.agent) &&
      (live?.executionMode == 'codex-managed' ||
          live?.executionMode == 'claude-managed' &&
              live?.status != 'released');

  /// Runtime reconciliation is a distinct operation; it never replays a send.
  Future<ControlResult?> reconcileManaged() async {
    if (!_canReconcileManaged || acting || resolvingReferences) {
      throw const ApiException(
        'operation_unavailable',
        controlOutcome: 'not-dispatched',
      );
    }
    final epoch = _loadEpoch;
    acting = true;
    error = null;
    _changed();
    try {
      var entries = await client.pendingControls();
      if (!_current(epoch) || !_canReconcileManaged) {
        throw const ApiException(
          'connection_closed',
          controlOutcome: 'not-dispatched',
        );
      }
      if (_sessionPending(entries).isNotEmpty) {
        await _checkUncertainDraft();
        entries = await client.reconcilePending();
      }
      if (!_current(epoch) || !_canReconcileManaged) {
        throw const ApiException(
          'connection_closed',
          controlOutcome: 'not-dispatched',
        );
      }
      _setPending(entries);
      await _revalidateAttachments(epoch);
      if (!_current(epoch) || !_canReconcileManaged) {
        throw const ApiException(
          'connection_closed',
          controlOutcome: 'not-dispatched',
        );
      }
      // The client permits reconciliation of other uncertain operations, but
      // an uncertain reconciliation itself must be resolved before another one.
      if (pending.any(
        (entry) => entry.sessionId == session.id && entry.kind == 'reconcile',
      )) {
        throw const ApiException(
          'control_outcome_unconfirmed',
          controlOutcome: 'not-dispatched',
        );
      }
      final result = await client.managedAction(
        'reconcile',
        agent: session.agent,
        sessionId: session.id,
      );
      if (!valid) throw const ApiException('connection_closed');
      if (_current(epoch)) await initialize();
      if (valid && result.json['reconciled'] != true) {
        error = const ApiException('control_outcome_unconfirmed');
      }
      return result;
    } catch (e) {
      if (valid) error = e;
      rethrow;
    } finally {
      if (valid) {
        try {
          final entries = await client.pendingControls();
          if (valid) _setPending(entries);
        } catch (e) {
          if (valid) error = e;
        }
      }
      if (!_disposed) {
        acting = false;
        _changed();
      }
    }
  }

  bool _hasUnownedPendingDraft() {
    final knownIds = <String>{
      for (final prior in _priorUncertainSends) ?prior.requestId,
      for (final receipt in _interactionReceipts.values) receipt.id,
    };
    return pending.any(
      (item) =>
          const {'send', 'steer', 'queue-add'}.contains(item.kind) &&
          !knownIds.contains(item.requestId),
    );
  }

  Future<void> _revalidateAttachments(int epoch) async {
    if (!_current(epoch) ||
        attachments.isEmpty ||
        hasUncertainSend ||
        _hasUnownedPendingDraft()) {
      return;
    }
    final ownedByPrior = <String>{
      for (final prior in _priorUncertainSends)
        ...prior.attachments.map((item) => item.id),
    };
    // An unresolved submission owns its attachment snapshot. Validate only
    // after its receipt is known, before loading/acting releases the send gate.
    final checking = attachments
        .where((item) => !ownedByPrior.contains(item.id))
        .toList();
    if (checking.isEmpty) return;
    final checkedIds = checking.map((item) => item.id).toSet();
    if (checkedIds.any((id) => !_pendingAttachmentValidationIds.contains(id))) {
      _pendingAttachmentValidationIds.addAll(checkedIds);
      _changed();
    }
    try {
      final available = await client.attachments(session.id);
      if (!_current(epoch)) return;
      final currentIds = attachments.map((item) => item.id).toSet();
      _pendingAttachmentValidationIds.removeWhere(
        (id) => !currentIds.contains(id) || checkedIds.contains(id),
      );
      invalidAttachmentIds.removeWhere(
        (id) => !currentIds.contains(id) || checkedIds.contains(id),
      );
      for (final item in attachments) {
        if (checking.any(
              (checked) =>
                  checked.id == item.id && checked.version == item.version,
            ) &&
            !available.any(
              (candidate) =>
                  candidate.id == item.id && candidate.version == item.version,
            )) {
          invalidAttachmentIds.add(item.id);
        }
      }
      _changed();
    } catch (e) {
      if (!_current(epoch)) return;
      final currentIds = attachments.map((item) => item.id).toSet();
      _pendingAttachmentValidationIds.removeWhere(
        (id) => !currentIds.contains(id) || checkedIds.contains(id),
      );
      invalidAttachmentIds.addAll(
        attachments
            .where(
              (item) => checking.any(
                (checked) =>
                    checked.id == item.id && checked.version == item.version,
              ),
            )
            .map((item) => item.id),
      );
      error = e;
      _changed();
    }
  }

  /// Uploaded photos the phone scaled down before sending, so the composer
  /// can say so.
  final compressedAttachmentIds = <String>{};

  /// The photo picker's temporary copy behind each uploaded attachment; the
  /// attachment holds it (see [PhotoCopies]) until it is sent or removed.
  final _photoCopies = <String, String>{};

  /// Starts an attachment upload tracked as a card on the composer strip
  /// (uploading progress ring -> uploaded card, or inline failed card).
  /// Pass [openStream] when the source can be reopened for retry, or a one-shot
  /// [stream] when retry is unavailable (failed cards offer removal only).
  Future<bool> startUpload(
    String name,
    String mime, {
    Stream<List<int>> Function()? openStream,
    Stream<List<int>>? stream,
    required int size,
    bool compressed = false,
    String? previewFilePath,
    Uint8List? previewBytes,
    AttachmentContentPreview? contentPreview,
    String? photoCopy,
  }) async {
    assert(openStream != null || stream != null);
    if (!canUpload || !_acceptsAttachment(mime)) return false;
    final entry = DraftAttachmentUpload(
      id: 'draft-${++_nextDraftUploadId}',
      name: name,
      mime: mime,
      size: size,
      openStream: openStream,
      compressed: compressed,
      previewFilePath: previewFilePath,
      previewBytes: previewFilePath == null ? previewBytes : null,
      contentPreview: contentPreview,
      photoCopy: photoCopy,
    );
    // The upload, then the attachment it becomes, holds the copy.
    PhotoCopies.hold(photoCopy);
    draftUploads = [...draftUploads, entry];
    return _runDraftUpload(entry, initialStream: stream);
  }

  /// Retries a failed draft attachment upload card in place.
  Future<bool> retryDraftUpload(String id) async {
    final entry = draftUploads.where((item) => item.id == id).firstOrNull;
    if (entry == null ||
        entry.status != DraftUploadStatus.failed ||
        !entry.canRetry ||
        !canUpload ||
        !_acceptsAttachment(entry.mime)) {
      return false;
    }
    entry
      ..status = DraftUploadStatus.uploading
      ..progress = 0
      ..error = null;
    return _runDraftUpload(entry);
  }

  /// Cancels an active draft upload or dismisses a failed attachment card.
  void removeDraftUpload(String id) {
    final entry = draftUploads.where((item) => item.id == id).firstOrNull;
    if (entry == null) return;
    entry.cancellation?.cancel();
    draftUploads = draftUploads.where((item) => item.id != id).toList();
    unawaited(PhotoCopies.release(entry.photoCopy));
    _changed();
  }

  Future<bool> _runDraftUpload(
    DraftAttachmentUpload entry, {
    Stream<List<int>>? initialStream,
  }) async {
    final token = CancellationToken(), epoch = _loadEpoch;
    entry.cancellation = token;
    _changed();
    try {
      final data = initialStream ?? entry.openStream!();
      final result = await client.uploadAttachment(
        session.id,
        name: entry.name,
        mime: entry.mime,
        stream: data,
        length: entry.size,
        cancellation: token,
        onProgress: (sent, total) {
          if (_current(epoch) &&
              !token.isCancelled &&
              draftUploads.contains(entry)) {
            entry.progress = total == 0 ? 1 : sent / total;
            _changed();
          }
        },
      );
      if (_current(epoch) &&
          !token.isCancelled &&
          draftUploads.contains(entry) &&
          host.access?.device?.attachments == true) {
        draftUploads = draftUploads.where((item) => item != entry).toList();
        attachments = [...attachments, result];
        if (entry.compressed) compressedAttachmentIds.add(result.id);
        if (entry.photoCopy != null) _photoCopies[result.id] = entry.photoCopy!;
        if (entry.previewFilePath != null) {
          attachmentImagePaths[result.id] = entry.previewFilePath!;
        } else if (entry.previewBytes != null) {
          attachmentImagePreviews[result.id] = entry.previewBytes!;
        }
        if (entry.contentPreview != null) {
          attachmentContentPreviews[result.id] = entry.contentPreview!;
        }
        _changed();
        return true;
      }
      await _cleanupAttachments([result]);
      return false;
    } catch (e) {
      if (_current(epoch) && draftUploads.contains(entry)) {
        if (token.isCancelled || (e is ApiException && e.code == 'cancelled')) {
          draftUploads = draftUploads.where((item) => item != entry).toList();
        } else {
          entry
            ..status = DraftUploadStatus.failed
            ..progress = null
            ..error = e
            ..cancellation = null;
        }
        _changed();
      }
      return false;
    } finally {
      if (identical(entry.cancellation, token)) {
        entry.cancellation = null;
      }
    }
  }

  Future<void> removeAttachment(UploadedAttachment value) async {
    if (!valid || acting) return;
    if (!invalidAttachmentIds.contains(value.id)) {
      await client.deleteAttachment(
        session.id,
        value.id,
        version: value.version,
      );
    }
    if (valid) {
      invalidAttachmentIds.remove(value.id);
      _pendingAttachmentValidationIds.remove(value.id);
      compressedAttachmentIds.remove(value.id);
      attachmentImagePaths.remove(value.id);
      attachmentImagePreviews.remove(value.id);
      attachmentContentPreviews.remove(value.id);
      final copy = _photoCopies.remove(value.id);
      attachments = attachments.where((item) => item.id != value.id).toList();
      _changed();
      await PhotoCopies.release(copy);
    }
  }

  Future<void> _cleanupAttachments(List<UploadedAttachment> values) async {
    for (final value in values) {
      if (!_sameIdentity || host.access?.device?.attachments != true) return;
      try {
        await client.deleteAttachment(
          session.id,
          value.id,
          version: value.version,
        );
      } catch (_) {
        /* Host expiry also cleans abandoned uploads; never retry a write. */
      }
    }
  }

  void toggleResource(String id) {
    if (!canControl || capabilities?.allows('resources') != true) return;
    _draftResources = _draftResources.any((resource) => resource.id == id)
        ? _draftResources.where((resource) => resource.id != id).toList()
        : [..._draftResources, _DraftResource(id)];
    _changed();
  }

  bool get hasInteractionContract => host.access?.pendingInteractions != null;

  PendingInteraction? approvalInteraction(Approval value) => live
      ?.interactionFor(InteractionKind.approval, value.requestId, value.turnId);

  PendingInteraction? questionInteraction(UserQuestionRequest value) => live
      ?.interactionFor(InteractionKind.question, value.requestId, value.turnId);

  InteractionDecision? questionDecision(UserQuestionRequest value) =>
      !hasInteractionContract
      ? null
      : questionInteraction(value)?.decisions
            .where(
              (decision) =>
                  decision.kind == InteractionDecisionKind.answer &&
                  decision.available,
            )
            .firstOrNull;

  bool approvalPending(Approval value) =>
      live?.approvals.any((item) => sameJson(item.json, value.json)) == true;
  bool questionPending(UserQuestionRequest value) =>
      live?.questions.any((item) => sameJson(item.json, value.json)) == true;

  void _markInteractionFinished(
    (String, Object, String) key,
    Object? bootId,
    JsonMap? json,
  ) {
    final list = _finishedInteractions.putIfAbsent(key, () => []);
    final alreadyRecorded = list.any(
      (entry) =>
          entry.bootId == bootId &&
          ((entry.json == null && json == null) ||
              (entry.json != null && json != null && sameJson(entry.json!, json))),
    );
    if (!alreadyRecorded) {
      list.add((bootId: bootId, json: json));
    }
  }

  bool _isInteractionFinished(
    (String, Object, String) key, {
    Approval? approval,
    UserQuestionRequest? question,
  }) {
    final entries = _finishedInteractions[key];
    final current = live;
    if (entries == null || current == null) return false;
    final currentBoot = _liveBootId(
      current,
      approval: approval,
      question: question,
    );
    final requestJson = approval?.json ?? question?.json;
    return entries.any(
      (entry) =>
          entry.bootId == currentBoot &&
          (entry.json == null ||
              (requestJson != null && sameJson(entry.json!, requestJson))),
    );
  }

  ({
    (String, Object, String) key,
    String id,
    (int, Object?) binding,
    JsonMap? json,
    bool unconfirmed,
  })?
  _matchingInteractionReceipt(
    (String, Object, String) key, {
    Approval? approval,
    UserQuestionRequest? question,
  }) {
    final current = live;
    if (current == null || _interactionReceipts.isEmpty) return null;
    final currentBoot = _liveBootId(
      current,
      approval: approval,
      question: question,
    );
    final requestJson = approval?.json ?? question?.json;
    for (final receipt in _interactionReceipts.values) {
      if (receipt.key != key || receipt.binding.$2 != currentBoot) continue;
      if (receipt.json == null ||
          (requestJson != null && sameJson(receipt.json!, requestJson))) {
        return receipt;
      }
    }
    return null;
  }

  bool _receiptMatchesCurrentLive(_InteractionReceiptEntry receipt) {
    final current = live;
    if (current == null) return false;
    final kind = receipt.key.$1;
    if (kind == 'approve') {
      for (final approval in current.approvals) {
        if (approval.requestId != receipt.key.$2 ||
            approval.turnId != receipt.key.$3) {
          continue;
        }
        if (receipt.binding.$2 == _liveBootId(current, approval: approval) &&
            (receipt.json == null || sameJson(receipt.json!, approval.json))) {
          return true;
        }
      }
      return false;
    }
    if (kind == 'answer') {
      for (final question in current.questions) {
        if (question.requestId != receipt.key.$2 ||
            question.turnId != receipt.key.$3) {
          continue;
        }
        if (receipt.binding.$2 == _liveBootId(current, question: question) &&
            (receipt.json == null || sameJson(receipt.json!, question.json))) {
          return true;
        }
      }
      return false;
    }
    return false;
  }

  bool approvalResolved(Approval value) => _isInteractionFinished(
    ('approve', value.requestId, value.turnId),
    approval: value,
  );
  bool questionResolved(UserQuestionRequest value) => _isInteractionFinished(
    ('answer', value.requestId, value.turnId),
    question: value,
  );
  List<Approval> get retainedTerminalApprovals => [
    for (final entry in _retainedApprovals.values)
      if (_bindingMatchesCurrentLive(entry.binding, approval: entry.request))
        entry.request,
  ];

  List<UserQuestionRequest> get retainedTerminalQuestions => [
    for (final entry in _retainedQuestions.values)
      if (_bindingMatchesCurrentLive(entry.binding, question: entry.request))
        entry.request,
  ];

  bool approvalDismissed(Approval value) {
    final recorded =
        _dismissedTerminalInteractions[('approve', value.requestId, value.turnId)];
    return recorded != null &&
        live != null &&
        recorded.bootId == _liveBootId(live!, approval: value) &&
        sameJson(recorded.json, value.json);
  }

  bool questionDismissed(UserQuestionRequest value) {
    final recorded =
        _dismissedTerminalInteractions[('answer', value.requestId, value.turnId)];
    return recorded != null &&
        live != null &&
        recorded.bootId == _liveBootId(live!, question: value) &&
        sameJson(recorded.json, value.json);
  }

  bool approvalExpired(Approval value) {
    final key = ('approve', value.requestId, value.turnId);
    final retained = _retainedApprovals[key];
    if (retained != null &&
        _bindingMatchesCurrentLive(retained.binding, approval: retained.request) &&
        sameJson(retained.request.json, value.json)) {
      return !retained.handledElsewhere;
    }
    final recorded = _expiredInteractions[key];
    return recorded != null &&
        live != null &&
        recorded.binding ==
            (live!.revision, _liveBootId(live!, approval: value)) &&
        sameJson(recorded.json, value.json);
  }

  bool questionExpired(UserQuestionRequest value) {
    final key = ('answer', value.requestId, value.turnId);
    final retained = _retainedQuestions[key];
    if (retained != null &&
        _bindingMatchesCurrentLive(retained.binding, question: retained.request) &&
        sameJson(retained.request.json, value.json)) {
      return !retained.handledElsewhere;
    }
    final recorded = _expiredInteractions[key];
    return recorded != null &&
        live != null &&
        recorded.binding ==
            (live!.revision, _liveBootId(live!, question: value)) &&
        sameJson(recorded.json, value.json);
  }

  bool approvalHandledElsewhere(Approval value) {
    final key = ('approve', value.requestId, value.turnId);
    final retained = _retainedApprovals[key];
    if (retained != null &&
        _bindingMatchesCurrentLive(retained.binding, approval: retained.request) &&
        sameJson(retained.request.json, value.json)) {
      return retained.handledElsewhere;
    }
    final recorded = _handledElsewhereInteractions[key];
    return recorded != null &&
        live != null &&
        recorded.binding ==
            (live!.revision, _liveBootId(live!, approval: value)) &&
        sameJson(recorded.json, value.json);
  }

  bool questionHandledElsewhere(UserQuestionRequest value) {
    final key = ('answer', value.requestId, value.turnId);
    final retained = _retainedQuestions[key];
    if (retained != null &&
        _bindingMatchesCurrentLive(retained.binding, question: retained.request) &&
        sameJson(retained.request.json, value.json)) {
      return retained.handledElsewhere;
    }
    final recorded = _handledElsewhereInteractions[key];
    return recorded != null &&
        live != null &&
        recorded.binding ==
            (live!.revision, _liveBootId(live!, question: value)) &&
        sameJson(recorded.json, value.json);
  }

  bool approvalNotDelivered(Approval value) {
    final recorded =
        _notDeliveredInteractions[('approve', value.requestId, value.turnId)];
    final current = live;
    return recorded != null &&
        current != null &&
        recorded.bootId == _liveBootId(current, approval: value) &&
        (recorded.json == null || sameJson(recorded.json!, value.json));
  }

  bool questionNotDelivered(UserQuestionRequest value) {
    final recorded =
        _notDeliveredInteractions[('answer', value.requestId, value.turnId)];
    final current = live;
    return recorded != null &&
        current != null &&
        recorded.bootId == _liveBootId(current, question: value) &&
        (recorded.json == null || sameJson(recorded.json!, value.json));
  }

  void clearQuestionNotDelivered(UserQuestionRequest value) {
    final key = ('answer', value.requestId, value.turnId);
    final recorded = _notDeliveredInteractions[key];
    final current = live;
    if (recorded != null &&
        current != null &&
        recorded.bootId == _liveBootId(current, question: value) &&
        (recorded.json == null || sameJson(recorded.json!, value.json))) {
      _notDeliveredInteractions.remove(key);
      _changed();
    }
  }

  bool approvalChecking(Approval value) =>
      _matchingInteractionReceipt(
        ('approve', value.requestId, value.turnId),
        approval: value,
      ) !=
      null;
  bool questionChecking(UserQuestionRequest value) =>
      _matchingInteractionReceipt(
        ('answer', value.requestId, value.turnId),
        question: value,
      ) !=
      null;
  bool approvalUnconfirmed(Approval value) {
    final entry = _matchingInteractionReceipt(
      ('approve', value.requestId, value.turnId),
      approval: value,
    );
    return entry != null && entry.unconfirmed && !_reconciling;
  }

  bool questionUnconfirmed(UserQuestionRequest value) {
    final entry = _matchingInteractionReceipt(
      ('answer', value.requestId, value.turnId),
      question: value,
    );
    return entry != null && entry.unconfirmed && !_reconciling;
  }

  bool approvalSupported(Approval value) => hasInteractionContract
      ? approvalInteraction(value) != null
      : approvalRenderable(value);

  bool questionSupported(UserQuestionRequest value) => hasInteractionContract
      ? questionInteraction(value) != null && questionContentUsable(value)
      : questionRenderable(value);

  /// Whether this session's host advertised `answerNotesVersion: 1` on
  /// `GET /api/web/v1/access`. Never inferred from `pendingInteractions`,
  /// option previews, or another host.
  bool get supportsAnswerNotes =>
      valid && host.access?.supportsAnswerNotes == true;

  bool approvalOffered(Approval value) =>
      client.supportsControl &&
      host.access?.experimentalEnabled == true &&
      host.access?.device?.approve == true &&
      approvalSupported(value);

  bool questionOffered(UserQuestionRequest value) =>
      client.supportsControl &&
      host.access?.experimentalEnabled == true &&
      host.access?.device?.send == true &&
      questionSupported(value) &&
      (!hasInteractionContract && questionInteraction(value) == null ||
          questionDecision(value) != null);

  bool approvalCurrent(Approval value) =>
      canControl &&
      approvalOffered(value) &&
      approvalPending(value) &&
      !approvalChecking(value) &&
      !approvalResolved(value) &&
      !approvalHandledElsewhere(value) &&
      !approvalExpired(value);

  bool questionCurrent(UserQuestionRequest value) =>
      canControl &&
      questionOffered(value) &&
      questionPending(value) &&
      !questionChecking(value) &&
      !questionResolved(value) &&
      !questionHandledElsewhere(value) &&
      !questionExpired(value);

  Future<ControlResult> _runInteraction(
    (String, Object, String) key,
    InteractionDecision? choice,
    Future<ControlResult> Function(ControlContext) action, {
    Approval? approval,
    UserQuestionRequest? question,
  }) {
    var suppressErrorRecord = false;
    return run(
      (context) async {
        final binding = (
          choice?.binding.revision ?? context.expectedRevision,
          choice?.binding.runtimeBootId ?? live?.json['runtimeBootId'],
        );
        final interactionExpired =
            AgentKibRemoteContract.remoteErrorCodes['interactionExpired']!;
        final interactionHandledElsewhere = AgentKibRemoteContract
            .remoteErrorCodes['interactionHandledElsewhere']!;
        final notDispatched =
            AgentKibRemoteContract.remoteControlOutcomes['notDispatched']!;
        // Local guard thrown by AgentKibClient._control when this device already
        // got the same interaction accepted via another entry (not a remote error).
        const localAlreadySubmitted = 'interaction_already_submitted';
        final requestJson = approval?.json ?? question?.json;
        _notDeliveredInteractions.remove(key);
        try {
          final result = await action(context);
          if (valid && result.accepted) {
            _markInteractionFinished(key, binding.$2, requestJson);
            _notDeliveredInteractions.remove(key);
          }
          return result;
        } on ApiException catch (error) {
          // Check error code before controlOutcome: host interaction_expired
          // refusals and the local SDK duplicate-submission guard both carry
          // controlOutcome: not-dispatched.
          final matchesLive = _bindingMatchesCurrentLive(
            binding,
            approval: approval,
            question: question,
          );
          if (valid && error.outcomeUnknown) {
            if (error.requestId != null) {
              _interactionReceipts[error.requestId!] = (
                key: key,
                id: error.requestId!,
                binding: binding,
                json: requestJson,
                unconfirmed: false,
              );
            }
            if (!matchesLive) {
              // Keep background receipt reconciliation running for the original
              // action/binding without surfacing an error banner or applying
              // old receipt state to a newer request reusing the same IDs.
              if (watch && !connectionRestoring) _receiptRecoveryRefresh = true;
              suppressErrorRecord = true;
              return ControlResult.fromJson(const {'accepted': false});
            }
            if (watch && !connectionRestoring) _controlRefresh = true;
            rethrow;
          }
          final isExplicitTerminal =
              error.code == interactionExpired ||
              error.code == localAlreadySubmitted ||
              error.controlOutcome == notDispatched;
          if (valid && !matchesLive && isExplicitTerminal) {
            // Suppress display of explicit stale terminal refusals whose boot
            // or request body no longer matches the current live interaction,
            // while letting _runOperation complete its normal cleanup.
            suppressErrorRecord = true;
            return ControlResult.fromJson(const {'accepted': false});
          }
          if (valid && error.code == interactionExpired) {
            suppressErrorRecord = true;
            _retainTerminalInteraction(
              key,
              handledElsewhere: error.reason == interactionHandledElsewhere,
              binding: binding,
              approval: approval,
              question: question,
            );
          } else if (valid && error.code == localAlreadySubmitted) {
            suppressErrorRecord = true;
            _markInteractionFinished(key, binding.$2, requestJson);
            _notDeliveredInteractions.remove(key);
          } else if (valid && error.controlOutcome == notDispatched) {
            _notDeliveredInteractions[key] = (
              bootId: binding.$2,
              json: requestJson,
            );
          }
          rethrow;
        }
      },
      recordError: (_) => !suppressErrorRecord,
    );
  }

  Future<void> verifyInteraction() async {
    await reconcile();
    if (valid) await host.refreshPending();
  }

  _InteractionReceiptFailure? _firstVisibleInteractionReceiptFailure(
    List<_InteractionReceiptFailure> failures,
    int epoch,
  ) {
    if (!_current(epoch) || failures.isEmpty) return null;
    for (final failure in failures) {
      if (_interactionReceipts.containsKey(failure.receipt.id) &&
          _receiptMatchesCurrentLive(failure.receipt)) {
        return failure;
      }
    }
    return null;
  }

  Future<List<_InteractionReceiptFailure>> _checkInteractionReceipt() async {
    if (_interactionReceipts.isEmpty) return const [];
    final epoch = _loadEpoch;
    final failures = <_InteractionReceiptFailure>[];
    for (final entry in _interactionReceipts.entries.toList()) {
      if (!_current(epoch)) return const [];
      final receiptId = entry.key;
      final checking = entry.value;
      void markUnconfirmed() {
        if (_current(epoch) &&
            _interactionReceipts[receiptId] == checking &&
            !checking.unconfirmed) {
          _interactionReceipts[receiptId] = (
            key: checking.key,
            id: checking.id,
            binding: checking.binding,
            json: checking.json,
            unconfirmed: true,
          );
          _changed();
        }
      }

      final ControlReceipt receipt;
      try {
        receipt = await _readDiagnosticReceipt(checking.id, epoch);
      } catch (e) {
        markUnconfirmed();
        if (_current(epoch)) {
          failures.add((error: e, receipt: checking));
        }
        continue;
      }
      if (!_current(epoch) || _interactionReceipts[receiptId] != checking) {
        continue;
      }
      if (!receipt.found || receipt.requestId != checking.id) {
        markUnconfirmed();
        continue;
      }
      if (receipt.isLegacyPrepared) {
        _interactionReceipts.remove(receiptId);
        _changed();
        continue;
      }
      if (receipt.sessionId != session.id ||
          receipt.operation != checking.key.$1 ||
          receipt.json['recovery'] != null) {
        markUnconfirmed();
        continue;
      }
      if (receipt.status == 'accepted') {
        _markInteractionFinished(
          checking.key,
          checking.binding.$2,
          checking.json,
        );
        _interactionReceipts.remove(receiptId);
        _changed();
      } else if (receipt.status == 'not-dispatched') {
        _interactionReceipts.remove(receiptId);
        _changed();
      } else {
        markUnconfirmed();
      }
    }
    return failures;
  }

  Future<ControlResult> approve(
    Approval value, {
    String? decision,
    Object? nativeDecision,
    InteractionDecision? interactionDecision,
    bool confirmExtendedScope = false,
  }) {
    if (!approvalCurrent(value) ||
        interactionDecision == null &&
            (hasInteractionContract || approvalInteraction(value) != null)) {
      throw const ApiException(
        'approval_changed',
        controlOutcome: 'not-dispatched',
      );
    }
    return _runInteraction(
      ('approve', value.requestId, value.turnId),
      interactionDecision,
      (context) {
        if (interactionDecision != null) {
          return client.approveInteraction(
            context,
            approval: value,
            interactionDecision: interactionDecision,
            confirmExtendedScope: confirmExtendedScope,
          );
        }
        return client.approve(
          context,
          approval: value,
          decision: decision,
          nativeDecision: nativeDecision,
          confirmExtendedScope: confirmExtendedScope,
        );
      },
      approval: value,
    );
  }

  Future<ControlResult> answer(
    UserQuestionRequest value,
    Map<String, List<String>> answers, {
    Map<String, String>? answerNotes,
    InteractionDecision? interactionDecision,
  }) {
    if (!questionCurrent(value) ||
        interactionDecision == null &&
            (hasInteractionContract || questionInteraction(value) != null)) {
      throw const ApiException(
        'question_changed',
        controlOutcome: 'not-dispatched',
      );
    }
    final notes = supportsAnswerNotes
        ? sanitizeAnswerNotes(value, answers, answerNotes)
        : null;
    return _runInteraction(
      ('answer', value.requestId, value.turnId),
      interactionDecision,
      (context) {
        if (interactionDecision != null) {
          return notes != null
              ? client.answerInteraction(
                  context,
                  question: value,
                  answers: answers,
                  answerNotes: notes,
                  interactionDecision: interactionDecision,
                )
              : client.answerInteraction(
                  context,
                  question: value,
                  answers: answers,
                  interactionDecision: interactionDecision,
                );
        }
        return notes != null
            ? client.answer(
                context,
                question: value,
                answers: answers,
                answerNotes: notes,
              )
            : client.answer(context, question: value, answers: answers);
      },
      question: value,
    );
  }

  @override
  void dispose() {
    if (_disposed || _disposeAfterModel) return;
    _clearRetainedInteractions();
    _cancelNativeHandoffs();
    final flush = _flushModelOnDeparture();
    if (flush != null) {
      _disposeAfterModel = true;
      unawaited(flush.whenComplete(_disposeNow));
    } else {
      _disposeNow();
    }
    super.dispose();
  }

  void _disposeNow() {
    _cancelModelTimer();
    if (valid && !acting && pending.isEmpty) {
      final submittedIds = {
        for (final draft in _submitted)
          for (final attachment in draft.attachments) attachment.id,
      };
      unawaited(
        _cleanupAttachments(
          attachments
              .where((attachment) => !submittedIds.contains(attachment.id))
              .toList(),
        ),
      );
    }
    _end();
    _disposed = true;
    host.removeListener(_hostChanged);
  }
}

class _DraftResource {
  _DraftResource(this.id);

  final String id;
}

enum _DraftPhase { sending, unknown, accepted, failed }

enum _NativeInputHandoff { bridge, steer }

class _SubmittedDraft {
  _SubmittedDraft(
    this.operation,
    this.text,
    this.attachments,
    this.references,
    this.resourceSelections, {
    required this.viaRelay,
    this.resolved = const [],
    this.waitsForSettings = false,
  });
  final String operation, text;
  final List<ResolvedHistoryReference> resolved;
  _DraftPhase phase = _DraftPhase.sending;
  String? anchor;
  late final String previewId;
  ConversationItem preview() => ConversationItem.fromJson({
    'id': previewId,
    'kind': 'user-message',
    'content': text,
    'attachment_count':
        attachments.length + references.length + resourceSelections.length,
  });
  final List<UploadedAttachment> attachments;
  final List<HistoryReference> references;
  final List<_DraftResource> resourceSelections;
  List<String> get resources => [
    for (final resource in resourceSelections) resource.id,
  ];
  final bool viaRelay;
  final bool waitsForSettings;
  String? requestId;
  _AdmissionTurn? admissionAttempt;
  String? nativeMessageId;
  _NativeInputHandoff? nativeHandoff;
  bool nativeWaitEnded = false;
  int historyGeneration = 0;
  DateTime? messageReceiptDeadline;
}

bool _validReference(HistoryReference value) =>
    value.json.length == 7 &&
    value.json.keys.every(
      {
        'sessionId',
        'recordId',
        'chunkId',
        'sourceRevision',
        'start',
        'end',
        'contentHash',
      }.contains,
    ) &&
    value.json['start'] is int &&
    value.json['end'] is int &&
    value.start >= 0 &&
    value.end > value.start &&
    value.end <= 9007199254740991 &&
    RegExp(r'^[a-f0-9]{64}$').hasMatch(value.contentHash) &&
    [
      value.sessionId,
      value.recordId,
      value.chunkId,
      value.sourceRevision,
    ].every(
      (part) =>
          part.isNotEmpty &&
          part.length <= 256 &&
          !RegExp(r'[\x00-\x1f]').hasMatch(part),
    );
String _messageWithReferences(
  String text,
  List<ResolvedHistoryReference> values,
) => [
  text.trim(),
  if (values.isNotEmpty)
    values
        .map((item) {
          final source =
              [
                    item.title.isEmpty ? 'Untitled' : item.title,
                    item.agent,
                    item.kind,
                    if (item.toolName != null) item.toolName!,
                  ]
                  .where((part) => part.isNotEmpty)
                  .join(' · ')
                  .replaceAll(RegExp(r'[\r\n]'), ' ');
          return '[History reference: $source]\n${item.content}\n[/History reference]';
        })
        .join('\n\n'),
].where((part) => part.isNotEmpty).join('\n\n');
bool approvalRenderable(Approval value) {
  try {
    if (!value.supported ||
        value.turnId.isEmpty ||
        !{
          'item/commandExecution/requestApproval',
          'item/fileChange/requestApproval',
          'item/permissions/requestApproval',
          'claude/can_use_tool',
          'session/request_permission',
          // A tool call DeepSeek Harness asks about: allow it once or decline.
          'dsh/approval',
        }.contains(value.method)) {
      return false;
    }
    if (value.decisionOptions.isNotEmpty) {
      return value.decisionOptions.every(
        (option) =>
            option.id.isNotEmpty &&
            option.label.isNotEmpty &&
            _knownDecision(value, option) &&
            {'once', 'session', 'persistent'}.contains(option.scope),
      );
    }
    final allowed = value.method == 'claude/can_use_tool'
        ? ['allow', 'deny']
        : value.method == 'session/request_permission'
        ? value.options.map((option) => option.optionId).toList()
        : value.method == 'dsh/approval'
        ? ['accept', 'decline']
        : ['accept', 'decline', 'cancel'];
    return value.availableDecisions.isNotEmpty &&
        value.availableDecisions.every(allowed.contains);
  } catch (_) {
    return false;
  }
}

bool _keys(Object? value, Set<String> allowed) =>
    value is Map<String, Object?> && value.keys.every(allowed.contains);
bool _bounded(Object? value, int max) =>
    value is String && value.isNotEmpty && value.length <= max;
bool _strings(Object? value) =>
    value is List &&
    value.length <= 100 &&
    value.every((item) => _bounded(item, 4096));
bool _permissions(Object? value) {
  if (!_keys(value, {'network', 'fileSystem'})) return false;
  final permission = jsonObject(value),
      network = permission['network'],
      files = permission['fileSystem'];
  if (network != null &&
      (!_keys(network, {'enabled'}) ||
          jsonObject(network)['enabled'] != null &&
              jsonObject(network)['enabled'] is! bool)) {
    return false;
  }
  if (files == null) return true;
  if (!_keys(files, {'entries', 'read', 'write', 'globScanMaxDepth'})) {
    return false;
  }
  final fs = jsonObject(files);
  if (fs['read'] != null && !_strings(fs['read']) ||
      fs['write'] != null && !_strings(fs['write'])) {
    return false;
  }
  final depth = fs['globScanMaxDepth'];
  if (depth != null &&
      (depth is! int || depth <= 0 || depth > 9007199254740991)) {
    return false;
  }
  final entries = fs['entries'];
  return entries == null ||
      entries is List &&
          entries.length <= 100 &&
          entries.every((entry) {
            if (!_keys(entry, {'access', 'path'})) return false;
            final object = jsonObject(entry), path = object['path'];
            if (!{'read', 'write', 'deny'}.contains(object['access']) ||
                path is! Map<String, Object?>) {
              return false;
            }
            return path['type'] == 'path' &&
                    _keys(path, {'type', 'path'}) &&
                    _bounded(path['path'], 4096) ||
                path['type'] == 'glob_pattern' &&
                    _keys(path, {'type', 'pattern'}) &&
                    _bounded(path['pattern'], 4096);
          });
}

bool _knownDecision(Approval approval, DecisionOption option) {
  final value = option.decision;
  if (value is String) {
    return {
          'accept',
          'decline',
          'cancel',
          'acceptForSession',
        }.contains(value) &&
        (value != 'acceptForSession' || option.scope == 'session') &&
        (!{'decline', 'cancel'}.contains(value) || option.scope == 'once');
  }
  final context = jsonObject(approval.json['requestContext'] ?? {});
  if (approval.method == 'item/permissions/requestApproval' &&
      _keys(value, {'permissions', 'scope'})) {
    final decision = jsonObject(value), permission = decision['permissions'];
    return _permissions(permission) &&
        (sameJson(permission, context['permissions']) ||
            (permission as Map).isEmpty) &&
        (decision['scope'] == 'turn' && option.scope == 'once' ||
            decision['scope'] == 'session' && option.scope == 'session');
  }
  if (approval.method != 'item/commandExecution/requestApproval' ||
      option.scope != 'persistent') {
    return false;
  }
  if (_keys(value, {'acceptWithExecpolicyAmendment'})) {
    final object = jsonObject(value)['acceptWithExecpolicyAmendment'];
    if (!_keys(object, {'execpolicy_amendment'})) return false;
    final command = jsonObject(object)['execpolicy_amendment'];
    return _strings(command) &&
        sameJson(command, context['proposedExecpolicyAmendment']);
  }
  if (_keys(value, {'applyNetworkPolicyAmendment'})) {
    final object = jsonObject(value)['applyNetworkPolicyAmendment'];
    if (!_keys(object, {'network_policy_amendment'})) return false;
    final rule = jsonObject(object)['network_policy_amendment'];
    if (!_keys(rule, {'action', 'host'})) return false;
    final network = jsonObject(rule),
        proposed = context['proposedNetworkPolicyAmendments'];
    return {'allow', 'deny'}.contains(network['action']) &&
        _bounded(network['host'], 1024) &&
        proposed is List &&
        proposed.any((item) => sameJson(item, rule));
  }
  return false;
}

bool questionRenderable(UserQuestionRequest value) {
  try {
    return value.supported &&
        {
          'item/tool/requestUserInput',
          'claude/AskUserQuestion',
          'dsh/question',
        }.contains(value.method) &&
        questionContentUsable(value);
  } catch (_) {
    return false;
  }
}

bool questionContentUsable(UserQuestionRequest value) {
  try {
    final questions = value.questions;
    return value.turnId.isNotEmpty &&
        questions.isNotEmpty &&
        questions.map((question) => question.id).toSet().length ==
            questions.length &&
        questions.every(
          (question) =>
              question.id.isNotEmpty &&
              question.question.isNotEmpty &&
              (question.allowCustom || question.options.isNotEmpty) &&
              question.options.every((option) {
                // Validate optional wire fields are strings when present.
                option.description;
                option.preview;
                return option.label.isNotEmpty;
              }) &&
              question.options.map((option) => option.label).toSet().length ==
                  question.options.length,
        );
  } catch (_) {
    return false;
  }
}
