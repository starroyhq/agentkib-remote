import 'dart:async';
import 'dart:collection';
import 'dart:math' as math;

import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';

import '../core/strings.dart';
import '../hosts/host_repository.dart';
import '../ui/activity_indicator.dart';
import '../ui/agent_identity.dart';
import '../ui/app_theme.dart';
import '../ui/group.dart';
import '../ui/sheets.dart';
import '../ui/tokens.dart';
import 'project_agent_reasons.dart';
import 'session_row_menu.dart';
import 'worker_role_editor.dart';

const _maxCachedLeads = 8;
const _workerNoticeThreshold = 10;

typedef _CachedAssignment = ({
  ProjectAgentAssignmentOptions options,
  ProjectAgent? lead,
});

final LinkedHashMap<String, _CachedAssignment> _optionsCache =
    LinkedHashMap<String, _CachedAssignment>();

String _cacheKey(AgentKibClient client, String leadSessionId) =>
    '${client.connection.storageKey}\u0000$leadSessionId';

_CachedAssignment? _readCachedOptions(String key) => _optionsCache[key];

void _writeCachedOptions(String key, _CachedAssignment entry) {
  _optionsCache.remove(key);
  _optionsCache[key] = entry;
  while (_optionsCache.length > _maxCachedLeads) {
    _optionsCache.remove(_optionsCache.keys.first);
  }
}

void _evictCachedOptions(String key) {
  _optionsCache.remove(key);
}

/// Clears the in-memory Worker assignment candidate cache.
@visibleForTesting
void clearWorkerAssignmentCache() {
  _optionsCache.clear();
}

/// Opens the Worker assignment glass sheet for [leadSession].
///
/// Shows the last cached candidate list immediately and refreshes from the host
/// in the background. Read-only devices can browse candidates while the confirm
/// action stays dimmed (U16). Unknown assignment outcomes never auto-replay;
/// they enter a verification state with a read-only check action.
Future<ProjectAgentStatus?> showWorkerAssignmentSheet(
  BuildContext context, {
  required AgentKibClient client,
  required HostRepository host,
  required ConversationCatalog? catalog,
  required SessionSummary leadSession,
  required ProjectAgent? lead,
  required bool mayAssign,
  ValueListenable<ProjectAgentStatus?>? leadStatusListenable,
  Future<ProjectAgentStatus> Function()? loadLead,
  ValueChanged<ProjectAgentStatus>? onStatusUpdated,
}) => showAppSheet<ProjectAgentStatus>(
  context,
  title: context.strings.projectAgentAssignWorkers,
  builder: (_) => WorkerAssignmentSheet(
    client: client,
    host: host,
    catalog: catalog,
    leadSession: leadSession,
    lead: lead,
    mayAssign: mayAssign,
    leadStatusListenable: leadStatusListenable,
    loadLead: loadLead,
    onStatusUpdated: onStatusUpdated,
  ),
);

class WorkerAssignmentSheet extends StatefulWidget {
  const WorkerAssignmentSheet({
    super.key,
    required this.client,
    this.host,
    required this.catalog,
    required this.leadSession,
    required this.lead,
    required this.mayAssign,
    this.leadStatusListenable,
    this.loadLead,
    this.onStatusUpdated,
  });

  final AgentKibClient client;
  final HostRepository? host;
  final ConversationCatalog? catalog;
  final SessionSummary leadSession;
  final ProjectAgent? lead;
  final bool mayAssign;
  final ValueListenable<ProjectAgentStatus?>? leadStatusListenable;
  final Future<ProjectAgentStatus> Function()? loadLead;
  final ValueChanged<ProjectAgentStatus>? onStatusUpdated;

  @override
  State<WorkerAssignmentSheet> createState() => _WorkerAssignmentSheetState();
}

class _WorkerAssignmentSheetState extends State<WorkerAssignmentSheet> {
  late final String _key;
  ProjectAgent? _lead;
  bool _leadReliable = false;
  ProjectAgentAssignmentOptions? _options;
  ProjectAgentFailure? _loadFailure;
  ProjectAgentFailure? _submitFailure;
  final List<String> _selected = [];
  bool _optionsLoading = false;
  bool _showLoading = false;
  bool _submitting = false;
  bool _reconciling = false;
  bool _outcomeUnknown = false;
  int _loadToken = 0;
  int _leadStatusEpoch = 0;
  Timer? _loadingTimer;

  bool get _loading => _optionsLoading;

  @override
  void initState() {
    super.initState();
    _key = _cacheKey(widget.client, widget.leadSession.id);
    final cached = _readCachedOptions(_key);
    _options = cached?.options;
    _lead = widget.lead ?? cached?.lead;
    widget.leadStatusListenable?.addListener(_onParentLeadStatusChanged);
    if (_options == null) {
      _loadingTimer = Timer(const Duration(milliseconds: 300), () {
        if (mounted && _options == null && _loadFailure == null) {
          setState(() => _showLoading = true);
        }
      });
    }
    unawaited(_loadOptions());
  }

  @override
  void didUpdateWidget(covariant WorkerAssignmentSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.leadStatusListenable != oldWidget.leadStatusListenable) {
      oldWidget.leadStatusListenable?.removeListener(_onParentLeadStatusChanged);
      widget.leadStatusListenable?.addListener(_onParentLeadStatusChanged);
    }
    if (widget.lead != oldWidget.lead) {
      _lead = widget.lead;
    }
  }

  @override
  void dispose() {
    _loadToken++;
    widget.leadStatusListenable?.removeListener(_onParentLeadStatusChanged);
    _loadingTimer?.cancel();
    super.dispose();
  }

  void _onParentLeadStatusChanged() {
    final status = widget.leadStatusListenable?.value;
    if (!mounted || status == null) return;
    _leadStatusEpoch++;
    if (_options != null) {
      _writeCachedOptions(_key, (options: _options!, lead: status.lead));
    }
    setState(() {
      _lead = status.lead;
      _leadReliable = true;
    });
  }

  static bool _isNotDispatched(Object error) =>
      error is ApiException &&
      error.controlOutcome ==
          AgentKibRemoteContract.remoteControlOutcomes['notDispatched'];

  Future<ProjectAgentStatus> _fetchLeadStatus() =>
      widget.loadLead?.call() ??
      widget.client.projectAgent(widget.leadSession.id);

  Future<void> _loadOptions() async {
    final token = ++_loadToken;
    setState(() {
      _optionsLoading = true;
      _leadReliable = false;
      _loadFailure = null;
    });
    await Future.wait([
      _loadCandidateOptions(token),
      _loadLeadDetail(token),
    ]);
  }

  Future<void> _loadCandidateOptions(int token) async {
    try {
      final options = await widget.client.projectAgentAssignmentOptions(
        widget.leadSession.id,
      );
      if (!mounted || token != _loadToken) return;
      _loadingTimer?.cancel();
      _writeCachedOptions(
        _key,
        (options: options, lead: _leadReliable ? _lead : null),
      );
      setState(() {
        _options = options;
        _optionsLoading = false;
        _showLoading = false;
        _loadFailure = null;
        _pruneSelection(options);
      });
    } catch (error) {
      if (!mounted || token != _loadToken) return;
      _loadingTimer?.cancel();
      final failure = extractProjectAgentFailure(
        error,
        Localizations.localeOf(context),
      );
      setState(() {
        _optionsLoading = false;
        _showLoading = false;
        _loadFailure = failure;
      });
    }
  }

  Future<void> _loadLeadDetail(int token) async {
    final startEpoch = _leadStatusEpoch;
    try {
      final status = await _fetchLeadStatus();
      if (!mounted || token != _loadToken) return;
      // If a strictly newer ordered parent update already arrived while this
      // request was in flight, keep the parent's newer status.
      if (_leadStatusEpoch != startEpoch) return;
      if (_options != null) {
        _writeCachedOptions(_key, (options: _options!, lead: status.lead));
      }
      setState(() {
        _lead = status.lead;
        _leadReliable = true;
      });
    } catch (_) {
      if (!mounted || token != _loadToken) return;
      if (_leadStatusEpoch != startEpoch) return;
      setState(() {
        _leadReliable = false;
      });
    }
  }

  static int _selectionLimit(ProjectAgentAssignmentOptions options) =>
      math.min(options.remaining, projectAgentMaxWorkers);

  void _pruneSelection(ProjectAgentAssignmentOptions options) {
    final limit = _selectionLimit(options);
    if (!options.capable || options.reason != null || limit <= 0) {
      _selected.clear();
      return;
    }
    final eligible = {
      for (final candidate in _visibleCandidates(options))
        if (candidate.selectable) candidate.sessionId,
    };
    _selected.removeWhere((id) => !eligible.contains(id));
    if (_selected.length > limit) {
      _selected.removeRange(limit, _selected.length);
    }
  }

  Future<void> _confirm() async {
    final workers = _validSelected(_options);
    if (workers.isEmpty ||
        !widget.mayAssign ||
        _submitting ||
        _reconciling ||
        _outcomeUnknown) {
      return;
    }
    _loadToken++;
    _evictCachedOptions(_key);
    setState(() {
      _submitting = true;
      _submitFailure = null;
      _loadFailure = null;
    });
    try {
      final result = await widget.client.assignProjectAgentWorkers(
        widget.leadSession.id,
        workers,
      );
      if (!mounted) return;
      widget.onStatusUpdated?.call(result);
      Navigator.of(context).pop(result);
    } catch (error) {
      if (!mounted) return;
      if (_isNotDispatched(error)) {
        final failure = extractProjectAgentFailure(
          error,
          Localizations.localeOf(context),
        );
        setState(() {
          _submitting = false;
          _submitFailure = ProjectAgentFailure(
            code: failure.code,
            phrase: failure.phrase,
            retry: failure.retry,
            recovery: failure.recovery,
            outcomeUnknown: false,
          );
          _outcomeUnknown = false;
        });
        unawaited(_loadOptions());
        return;
      }
      // Outcome is unknown: show unconfirmed status, run automatic read-only
      // reconciliation in the background, and never replay the POST.
      setState(() {
        _submitting = false;
        _submitFailure = null;
        _outcomeUnknown = true;
      });
      unawaited(_reconcile());
    }
  }

  /// Read-only reconciliation after an unknown assignment outcome.
  Future<void> _reconcile() async {
    if (_reconciling || _submitting) return;
    final token = ++_loadToken;
    final startEpoch = _leadStatusEpoch;
    setState(() {
      _reconciling = true;
      _loadFailure = null;
    });
    try {
      final results = await Future.wait([
        _fetchLeadStatus(),
        widget.client.projectAgentAssignmentOptions(widget.leadSession.id),
      ]);
      if (!mounted || token != _loadToken) return;
      final status = results[0] as ProjectAgentStatus;
      final options = results[1] as ProjectAgentAssignmentOptions;
      // If a newer ordered parent update already arrived while options were
      // still in flight, preserve the parent's newer lead status and only
      // apply the reconciled options.
      final leadIsCurrent = _leadStatusEpoch == startEpoch;
      final effectiveLead = leadIsCurrent
          ? status.lead
          : (_leadReliable ? _lead : null);
      _writeCachedOptions(_key, (options: options, lead: effectiveLead));
      if (leadIsCurrent && widget.loadLead == null) {
        widget.onStatusUpdated?.call(status);
      }
      setState(() {
        if (leadIsCurrent) {
          _lead = status.lead;
          _leadReliable = true;
        }
        _options = options;
        _selected.clear();
        _reconciling = false;
        _outcomeUnknown = false;
        _loadFailure = null;
        _submitFailure = null;
      });
    } catch (error) {
      if (!mounted || token != _loadToken) return;
      setState(() {
        _reconciling = false;
        // Keep _outcomeUnknown true so the user can check again without
        // re-enabling write replay.
        _loadFailure = extractProjectAgentFailure(
          error,
          Localizations.localeOf(context),
        );
      });
    }
  }

  List<ProjectAgentAssignmentCandidate> _visibleCandidates(
    ProjectAgentAssignmentOptions options,
  ) {
    final disabled =
        (widget.host?.access ?? widget.client.accessState)?.disabledProviderIds;
    if (disabled == null || disabled.isEmpty) return options.candidates;
    final sessions = _sessionsById();
    return options.candidates
        .where((candidate) {
          final agent = candidate.agent ?? sessions[candidate.sessionId]?.agent;
          return agent != null && !disabled.contains(agent);
        })
        .toList(growable: false);
  }

  Map<String, SessionSummary> _sessionsById() {
    final map = <String, SessionSummary>{};
    for (final session
        in widget.catalog?.sessions ?? const <SessionSummary>[]) {
      map[session.id] = session;
    }
    for (final session
        in widget.host?.catalog?.sessions ?? const <SessionSummary>[]) {
      map[session.id] = session;
    }
    return map;
  }

  Map<String, ProjectAgentWorker> _workersById() {
    final map = <String, ProjectAgentWorker>{};
    for (final worker in _lead?.workers ?? const <ProjectAgentWorker>[]) {
      map[worker.sessionId] = worker;
    }
    return map;
  }

  int _assignedCount(ProjectAgentAssignmentOptions options) {
    final assignedInOptions = {
      for (final candidate in options.candidates)
        if (candidate.assigned) candidate.sessionId,
    }.length;
    final lead = _lead;
    if (lead != null) {
      // `lead.workers` from GET /managed/project-agent already lists every
      // assigned Worker once (same-workspace, cross-workspace, policy-disabled
      // providers omitted from options, and legacy index-ID lanes). Never add
      // it to `options.candidates`, where legacy IDs are projected onto
      // canonical catalog IDs.
      final leadWorkers = {
        for (final worker in lead.workers) worker.sessionId,
      }.length;
      return math.max<int>(leadWorkers, assignedInOptions);
    }
    return assignedInOptions;
  }

  List<String> _validSelected(ProjectAgentAssignmentOptions? options) {
    final limit = options == null ? 0 : _selectionLimit(options);
    if (options == null ||
        !options.capable ||
        options.reason != null ||
        limit <= 0) {
      return const [];
    }
    final eligible = {
      for (final candidate in _visibleCandidates(options))
        if (candidate.selectable) candidate.sessionId,
    };
    return _selected
        .where(eligible.contains)
        .take(limit)
        .toList(growable: false);
  }

  @override
  Widget build(BuildContext context) {
    final host = widget.host;
    return host == null
        ? _buildSheet(context)
        : ListenableBuilder(
            listenable: host,
            builder: (context, _) => _buildSheet(context),
          );
  }

  Widget _buildSheet(BuildContext context) {
    final s = context.strings;
    final colors = AppColors.of(context);
    final locale = Localizations.localeOf(context);
    final options = _options;
    if (options != null) _pruneSelection(options);
    final candidates = options == null ? null : _visibleCandidates(options);
    final validSelected = _validSelected(options);
    final selectionLimit = options == null ? 0 : _selectionLimit(options);
    final effectiveRemaining = selectionLimit <= 0
        ? 0
        : (selectionLimit - validSelected.length).clamp(0, selectionLimit);
    final busy = _submitting;
    final canConfirm =
        widget.mayAssign &&
        !busy &&
        validSelected.isNotEmpty &&
        options != null &&
        options.capable &&
        options.reason == null &&
        options.remaining > 0;
    final leadTitle = displaySessionTitle(
      widget.leadSession.title,
      s.untitledSession,
    );
    final sessionsById = _sessionsById();
    final workersById = _workersById();
    final canShowBottomNotice =
        options != null && options.capable && options.reason == null;
    final limitReached = canShowBottomNotice && options.remaining == 0;
    final assignedCount = options == null ? 0 : _assignedCount(options);
    final overTenNotice =
        canShowBottomNotice &&
        options.remaining > 0 &&
        _leadReliable &&
        assignedCount + validSelected.length > _workerNoticeThreshold;

    final Widget? footerNote;
    if (limitReached) {
      footerNote = Padding(
        padding: const EdgeInsets.symmetric(horizontal: 2),
        child: Text(
          projectAgentReasonPhrase(
            locale,
            AgentKibRemoteContract.remoteErrorCodes['workerLimitReached']!,
          ),
          key: const ValueKey('assign-workers-limit-reached'),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: AppText.meta.copyWith(color: colors.textSecondary),
        ),
      );
    } else if (overTenNotice) {
      footerNote = Semantics(
        liveRegion: true,
        child: Padding(
          key: const ValueKey('assign-workers-over-ten-notice'),
          padding: const EdgeInsets.symmetric(horizontal: 2),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 1),
                child: ExcludeSemantics(
                  child: Icon(
                    Icons.warning_amber_rounded,
                    size: 15,
                    color: colors.waiting.main,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  s.projectAgentAssignOverTenNotice,
                  style: AppText.meta.copyWith(
                    color: colors.waiting.text,
                    height: 1.35,
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    } else {
      footerNote = null;
    }

    return PopScope(
      canPop: !busy,
      child: AppSheetPage(
        key: const ValueKey('worker-assignment-sheet'),
        footerNote: footerNote,
        actions: [
          LiquidGlassAction(
            id: 'assign-workers-cancel',
            label: s.cancel,
            onPressed: busy ? null : () => Navigator.of(context).pop(),
          ),
          LiquidGlassAction(
            id: 'assign-workers-confirm',
            label: s.projectAgentAssignConfirm,
            onPressed: canConfirm ? () => unawaited(_confirm()) : null,
          ),
        ],
        children: [
          Row(
            children: [
              Expanded(
                child: Semantics(
                  header: true,
                  child: Text(
                    s.projectAgentAssignWorkers,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                ),
              ),
              if (_showLoading) ...[
                const SizedBox(width: 8),
                const SizedBox.square(
                  dimension: 18,
                  child: AppActivityIndicator(),
                ),
              ],
            ],
          ),
          const SizedBox(height: 2),
          Text(
            leadTitle,
            key: const ValueKey('assign-workers-lead-title'),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AppText.rowSubtitle.copyWith(color: colors.textSecondary),
          ),
          const SizedBox(height: 16),
          if (_outcomeUnknown) ...[
            _UnknownOutcomeBanner(
              label: _reconciling
                  ? s.statusChecking
                  : s.projectAgentAssignOutcomeUnknown,
            ),
            const SizedBox(height: 12),
          ],
          if (_submitFailure case final failure?) ...[
            ProjectAgentFailureBanner(
              failure: failure,
              recoveryAction: TextButton(
                key: const ValueKey('assign-workers-refresh'),
                onPressed: busy || _loading
                    ? null
                    : () {
                        setState(() => _submitFailure = null);
                        unawaited(_loadOptions());
                      },
                child: Text(s.retry),
              ),
            ),
            const SizedBox(height: 12),
          ],
          if (_loadFailure case final failure?) ...[
            ProjectAgentFailureBanner(
              failure: failure,
              recoveryAction: _outcomeUnknown
                  ? null
                  : TextButton(
                      key: const ValueKey('assign-workers-retry'),
                      onPressed: busy || _loading
                          ? null
                          : () => unawaited(_loadOptions()),
                      child: Text(s.retry),
                    ),
            ),
            const SizedBox(height: 12),
          ],
          if (options == null && _loadFailure == null)
            SizedBox(
              height: 120,
              child: Center(
                child: _showLoading
                    ? const AppActivityIndicator()
                    : const SizedBox.shrink(),
              ),
            )
          else if (options != null) ...[
            if (candidates!.isEmpty)
              AppGroup(
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 20,
                    ),
                    child: Text(
                      !options.capable
                          ? projectAgentReasonPhrase(
                              locale,
                              options.reason ?? 'lead-requires-managed-claude',
                            )
                          : s.projectAgentAssignEmpty,
                      key: const ValueKey('assign-workers-empty'),
                      style: AppText.rowSubtitle.copyWith(
                        color: colors.textSecondary,
                      ),
                    ),
                  ),
                ],
              )
            else
              AppGroup(
                separatorIndent: 48,
                children: [
                  for (final candidate in candidates)
                    _candidateRow(
                      context,
                      candidate: candidate,
                      options: options,
                      selected: validSelected.contains(candidate.sessionId),
                      effectiveRemaining: effectiveRemaining,
                      busy: busy,
                      session: sessionsById[candidate.sessionId],
                      worker: workersById[candidate.sessionId],
                    ),
                ],
              ),
          ],
        ],
      ),
    );
  }

  Widget _candidateRow(
    BuildContext context, {
    required ProjectAgentAssignmentCandidate candidate,
    required ProjectAgentAssignmentOptions options,
    required bool selected,
    required int effectiveRemaining,
    required bool busy,
    required SessionSummary? session,
    required ProjectAgentWorker? worker,
  }) {
    final s = context.strings;
    final colors = AppColors.of(context);
    final locale = Localizations.localeOf(context);
    final checked = candidate.assigned || selected;

    final String? unavailableReason;
    if (candidate.assigned) {
      unavailableReason = null;
    } else if (candidate.reason != null) {
      unavailableReason = candidate.reason;
    } else if (!options.capable) {
      unavailableReason = options.reason ?? 'lead-requires-managed-claude';
    } else if (options.reason != null) {
      unavailableReason = options.reason;
    } else if (!checked && options.remaining == 0) {
      unavailableReason =
          AgentKibRemoteContract.remoteErrorCodes['workerLimitReached']!;
    } else {
      unavailableReason = null;
    }

    final reachedSelectionCap =
        unavailableReason == null && !checked && effectiveRemaining <= 0;
    final isUnavailable = unavailableReason != null;
    final statusPhrase = unavailableReason != null
        ? projectAgentReasonPhrase(locale, unavailableReason)
        : null;

    final canToggle =
        !candidate.assigned &&
        !isUnavailable &&
        !reachedSelectionCap &&
        widget.mayAssign &&
        !busy &&
        !_outcomeUnknown;

    final title = session != null
        ? displaySessionTitle(session.title, s.untitledSession)
        : (worker?.title?.trim().isNotEmpty == true
              ? worker!.title!.trim()
              : worker?.name.trim().isNotEmpty == true
              ? worker!.name.trim()
              : s.untitledSession);
    final worktreeText = session?.worktree == null
        ? null
        : worktreeChip(session!.worktree!, s);
    final dimmed = isUnavailable || reachedSelectionCap;

    return Semantics(
      button: !candidate.assigned && widget.mayAssign && !isUnavailable,
      selected: checked,
      enabled: canToggle,
      label: [
        title,
        if (candidate.assigned) s.projectAgentWorkerAssigned,
        ?statusPhrase,
      ].join(' · '),
      child: Material(
        color: selected
            ? colors.prominent.withValues(alpha: 0.08)
            : Colors.transparent,
        child: InkWell(
          key: ValueKey('assign-worker-row-${candidate.sessionId}'),
          onTap: canToggle
              ? () => setState(() {
                  _submitFailure = null;
                  if (selected) {
                    _selected.remove(candidate.sessionId);
                  } else if (effectiveRemaining > 0) {
                    _selected.add(candidate.sessionId);
                  }
                })
              : null,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              child: LayoutBuilder(
                builder: (context, constraints) => Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    SizedBox.square(
                      dimension: 24,
                      child: Center(
                        child: AgentMark(
                          agent: candidate.agent ?? session?.agent,
                          size: 20,
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            title,
                            key: ValueKey(
                              'assign-worker-title-${candidate.sessionId}',
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppText.rowTitle.copyWith(
                              color: dimmed
                                  ? colors.textTertiary
                                  : colors.textPrimary,
                            ),
                          ),
                          if (worktreeText != null) ...[
                            const SizedBox(height: 2),
                            Text(
                              worktreeText,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: AppText.meta.copyWith(
                                color: colors.textTertiary,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    if (statusPhrase != null) ...[
                      const SizedBox(width: 8),
                      ConstrainedBox(
                        constraints: BoxConstraints(
                          maxWidth: constraints.maxWidth * 0.4,
                        ),
                        child: DecoratedBox(
                          key: ValueKey(
                            'assign-worker-reason-${candidate.sessionId}',
                          ),
                          decoration: BoxDecoration(
                            color: colors.surface2,
                            borderRadius: BorderRadius.circular(AppRadius.sm),
                            border: Border.all(color: colors.separator),
                          ),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 2,
                            ),
                            child: Text(
                              statusPhrase,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: AppText.tag.copyWith(
                                color: colors.textSecondary,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ] else if (checked) ...[
                      const SizedBox(width: 8),
                      Icon(
                        Icons.check,
                        key: ValueKey(
                          'assign-worker-check-${candidate.sessionId}',
                        ),
                        size: AppIconSize.small,
                        color: candidate.assigned
                            ? colors.completed.main
                            : colors.prominent,
                        semanticLabel: candidate.assigned
                            ? s.projectAgentWorkerAssigned
                            : null,
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _UnknownOutcomeBanner extends StatelessWidget {
  const _UnknownOutcomeBanner({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    return Semantics(
      liveRegion: true,
      container: true,
      child: Container(
        key: const ValueKey('assign-workers-unknown'),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: colors.surface,
          borderRadius: BorderRadius.circular(AppRadius.md),
          border: Border.all(color: colors.status(StatusTone.verify).main.withValues(alpha: 0.4)),
        ),
        child: Row(
          children: [
            Icon(
              Icons.help_outline,
              size: AppIconSize.small,
              color: colors.status(StatusTone.verify).main,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppText.rowSubtitle.copyWith(
                  fontWeight: FontWeight.w500,
                  color: colors.status(StatusTone.verify).text,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
