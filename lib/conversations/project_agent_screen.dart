import 'dart:async';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:go_router/go_router.dart';

import '../core/strings.dart';
import '../hosts/host_repository.dart';
import '../ui/activity_indicator.dart';
import '../ui/app_theme.dart';
import '../ui/chrome.dart';
import '../ui/common.dart';
import '../ui/group.dart';
import '../ui/settings_row.dart';
import '../ui/status_tag.dart';
import '../ui/toast.dart';
import '../ui/tokens.dart';
import 'conversation_controller.dart';
import 'project_agent_reasons.dart';
import 'project_agent_review_panel.dart';
import 'worker_assignment_sheet.dart';
import 'worker_display_name.dart';
import 'worker_role_editor.dart';

/// A conversation as a Project Agent: its workers, roles, stopping one's turn
/// or letting one go, and changing its settings, pausing, resuming or ending
/// it; or setting it up. The computer decides what this device may do; the page
/// offers only that (AgentKib's docs/agents/project-agent.md).
class ProjectAgentScreen extends StatefulWidget {
  const ProjectAgentScreen({super.key, required this.controller});
  final ConversationController controller;

  @override
  State<ProjectAgentScreen> createState() => _ProjectAgentScreenState();
}

class _ProjectAgentScreenState extends State<ProjectAgentScreen> {
  static const _readBackoffDelays = [
    Duration(milliseconds: 400),
    Duration(milliseconds: 800),
  ];

  ProjectAgentStatus? _status;
  Object? _error;
  ProjectAgentFailure? _failure;
  bool _busy = false;
  bool _showLoading = false;
  _Form? _form;
  String? _editingRoleWorkerId;
  bool _roleEditorDirty = false;
  bool _confirmingDiscard = false;
  Timer? _timer;
  Timer? _loadingTimer;
  Timer? _retryTimer;
  int _readToken = 0;
  int _latestAcceptedReadToken = 0;
  String? _latestAcceptedIdentity;
  Future<ProjectAgentStatus?>? _latestReadFlight;
  static const int _maxDriftRetries = 2;
  final ValueNotifier<ProjectAgentStatus?> _statusNotifier =
      ValueNotifier<ProjectAgentStatus?>(null);

  ConversationController get c => widget.controller;

  @override
  void initState() {
    super.initState();
    // The computer refuses Project Agent requests over a local network
    // connection: setting one up takes full access, which it never has.
    if (_lan) return;
    _loadingTimer = Timer(const Duration(milliseconds: 300), () {
      if (mounted && _status == null && _error == null) {
        setState(() => _showLoading = true);
      }
    });
    unawaited(_read(allowBackoff: true));
    // Workers change by themselves; the page is open only for a while.
    _timer = Timer.periodic(
      const Duration(seconds: 5),
      (_) => unawaited(_read()),
    );
  }

  @override
  void dispose() {
    _readToken++;
    _latestReadFlight = null;
    _loadingTimer?.cancel();
    _retryTimer?.cancel();
    _timer?.cancel();
    _statusNotifier.dispose();
    super.dispose();
  }

  bool _acceptedStatusStillCurrent(ProjectAgentStatus? candidate) {
    if (candidate == null || !identical(_status, candidate)) return false;
    final currentIdentity = c.host.verifiedHostIdentity;
    if (_latestAcceptedIdentity != null || currentIdentity != null) {
      if (currentIdentity == null ||
          currentIdentity != _latestAcceptedIdentity) {
        return false;
      }
      return identical(c.projectAgentStatus, candidate);
    }
    return true;
  }

  Future<ProjectAgentStatus?> _awaitSupersededRead(int token) async {
    while (mounted) {
      if (_latestAcceptedReadToken > token &&
          _acceptedStatusStillCurrent(_status)) {
        return _status;
      }
      final newer = _latestReadFlight;
      if (newer == null) {
        throw const ApiException(
          'control_outcome_unconfirmed',
          controlOutcome: 'unknown',
        );
      }
      try {
        final result = await newer;
        if (!mounted) return null;
        if (_latestAcceptedReadToken > token &&
            _acceptedStatusStillCurrent(_status)) {
          return _status;
        }
        if (result != null &&
            _latestAcceptedReadToken > token &&
            _acceptedStatusStillCurrent(result)) {
          return result;
        }
      } catch (_) {
        if (!mounted) return null;
        if (_latestAcceptedReadToken > token &&
            _acceptedStatusStillCurrent(_status)) {
          return _status;
        }
        if (_latestReadFlight == null || identical(_latestReadFlight, newer)) {
          rethrow;
        }
        continue;
      }
      if (identical(_latestReadFlight, newer)) {
        throw const ApiException(
          'control_outcome_unconfirmed',
          controlOutcome: 'unknown',
        );
      }
    }
    return null;
  }

  Future<ProjectAgentStatus?> _read({
    bool allowBackoff = false,
    int attempt = 0,
    bool rethrowErrors = false,
    int driftRetry = 0,
  }) {
    final token = attempt == 0 ? ++_readToken : _readToken;
    if (attempt == 0) _retryTimer?.cancel();
    late final Future<ProjectAgentStatus?> flight;
    flight = _performRead(
      token: token,
      allowBackoff: allowBackoff,
      attempt: attempt,
      rethrowErrors: rethrowErrors,
      driftRetry: driftRetry,
      onFinished: () {
        if (identical(_latestReadFlight, flight)) {
          _latestReadFlight = null;
        }
      },
    );
    _latestReadFlight = flight;
    return flight;
  }

  Future<ProjectAgentStatus?> _performRead({
    required int token,
    required bool allowBackoff,
    required int attempt,
    required bool rethrowErrors,
    required int driftRetry,
    required VoidCallback onFinished,
  }) async {
    final requestIdentity = c.host.verifiedHostIdentity;
    final requestCatalogEvidence = requestIdentity == null
        ? null
        : c.host.visibleLeadCatalogEvidence(c.session.id);
    try {
      final status = await c.client.projectAgent(c.session.id);
      if (!mounted) return null;
      if (token != _readToken) {
        if (_latestAcceptedReadToken > token &&
            _acceptedStatusStillCurrent(_status)) {
          return _status;
        }
        if (rethrowErrors) {
          return await _awaitSupersededRead(token);
        }
        return null;
      }
      _loadingTimer?.cancel();
      _retryTimer?.cancel();
      final acceptedForCache = c.updateProjectAgentStatus(
        status,
        expectedIdentity: requestIdentity,
        requestCatalogEvidence: requestCatalogEvidence,
      );
      final catalogDriftedDuringRead =
          acceptedForCache == false &&
          requestIdentity != null &&
          requestCatalogEvidence != null &&
          c.host.verifiedHostIdentity == requestIdentity &&
          c.host.didProjectAgentCatalogDrift(
            c.session.id,
            status,
            requestCatalogEvidence,
          );
      if (catalogDriftedDuringRead) {
        // Catalog membership or alias identity changed while this GET was in
        // flight and the late response contradicts it: do not return stale
        // _status; wait for a verified follow-up GET (or fail explicitly once
        // retries are exhausted so callers keep outcome-unknown intact).
        if (driftRetry < _maxDriftRetries) {
          if (rethrowErrors) {
            return await _read(
              rethrowErrors: true,
              driftRetry: driftRetry + 1,
            );
          }
          unawaited(_read(driftRetry: driftRetry + 1));
          return null;
        }
        if (rethrowErrors) {
          throw const ApiException(
            'control_outcome_unconfirmed',
            controlOutcome: 'unknown',
          );
        }
        return null;
      }
      if (acceptedForCache == false) {
        if (rethrowErrors) {
          throw const ApiException(
            'control_outcome_unconfirmed',
            controlOutcome: 'unknown',
          );
        }
        if (_status == null &&
            HostRepository.extractValidProjectAgentMembers(status) == null) {
          setState(() {
            _error = const FormatException('Invalid project agent status');
            _showLoading = false;
          });
        }
        return null;
      }
      _latestAcceptedReadToken = token;
      _latestAcceptedIdentity = c.host.verifiedHostIdentity;
      _statusNotifier.value = status;
      setState(() {
        _status = status;
        _error = null;
        _showLoading = false;
        if (_editingRoleWorkerId != null &&
            !(status.lead?.workers.any(
                  (w) => w.sessionId == _editingRoleWorkerId,
                ) ??
                false)) {
          _editingRoleWorkerId = null;
          _roleEditorDirty = false;
        }
      });
      return status;
    } catch (error) {
      if (!mounted) return null;
      if (rethrowErrors) {
        if (_latestAcceptedReadToken > token &&
            _acceptedStatusStillCurrent(_status)) {
          return _status;
        }
        if (token != _readToken && _latestReadFlight != null) {
          return await _awaitSupersededRead(token);
        }
        rethrow;
      }
      if (token != _readToken) return null;
      // Asking a computer from before Project Agents again changes nothing.
      if (_olderComputer(error)) {
        _timer?.cancel();
        _retryTimer?.cancel();
        if (_status == null) {
          _loadingTimer?.cancel();
          setState(() {
            _error = error;
            _showLoading = false;
          });
        }
        return null;
      }
      final parsed = extractProjectAgentFailure(error, const Locale('en'));
      if (allowBackoff &&
          _status == null &&
          parsed.retry == ProjectAgentRetryPolicy.afterBackoff &&
          attempt < _readBackoffDelays.length) {
        _retryTimer?.cancel();
        _retryTimer = Timer(_readBackoffDelays[attempt], () {
          if (mounted && token == _readToken) {
            unawaited(_read(allowBackoff: true, attempt: attempt + 1));
          }
        });
        return null;
      }
      if (_status == null) {
        _loadingTimer?.cancel();
        setState(() {
          _error = error;
          _showLoading = false;
        });
      }
      return null;
    } finally {
      onFinished();
    }
  }

  void _applyAuthoritativeStatus(ProjectAgentStatus next) {
    final token = ++_readToken;
    _latestAcceptedReadToken = token;
    _latestAcceptedIdentity = c.host.verifiedHostIdentity;
    _latestReadFlight = null;
    _loadingTimer?.cancel();
    _retryTimer?.cancel();
    _statusNotifier.value = next;
    c.updateProjectAgentStatus(next);
    setState(() {
      _busy = false;
      _status = next;
      _error = null;
      _failure = null;
      _showLoading = false;
      if (_editingRoleWorkerId != null &&
          !(next.lead?.workers.any(
                (w) => w.sessionId == _editingRoleWorkerId,
              ) ??
              false)) {
        _editingRoleWorkerId = null;
        _roleEditorDirty = false;
      }
    });
  }

  bool get _lan => c.client.connection.isLan;

  /// A computer whose AgentKib predates Project Agents answers 404 `not_found`.
  static bool _olderComputer(Object? error) =>
      error is ApiException &&
      error.statusCode == 404 &&
      error.code == 'not_found';

  /// Runs one write mutation without automatic replay. A refusal stays on screen
  /// with its short reason phrase; an unknown control outcome reconciles via a
  /// read-only refresh (`GET`).
  Future<bool> _run(
    String operation, {
    Map<String, Object?>? scope,
    String? worker,
    WorkerRoleInput? role,
    bool clearRole = false,
  }) async {
    setState(() {
      _busy = true;
      _failure = null;
    });
    try {
      final status = await c.client.manageProjectAgent(
        c.session.id,
        operation,
        scope: scope,
        worker: worker,
        role: role,
        clearRole: clearRole,
      );
      if (!mounted) return false;
      _applyAuthoritativeStatus(status);
      return true;
    } catch (error) {
      if (!mounted) return false;
      final parsed = extractProjectAgentFailure(
        error,
        Localizations.localeOf(context),
      );
      setState(() {
        _busy = false;
        _failure = parsed;
      });
      if (parsed.outcomeUnknown) {
        unawaited(_read());
      }
      return false;
    }
  }

  DeviceAccess? get _device => c.host.access?.device;
  bool get _full => _device?.accessMode == 'full';

  /// What a Project Agent does in this device's name: open and manage
  /// conversations, send and queue.
  bool get _mayLead =>
      _full && _device!.send && _device!.manage && _device!.advancedControl;

  bool _mayEditLead(ProjectAgent lead) =>
      _mayLead && (lead.scope.approvals.isEmpty || _device!.approve);

  bool get _supportsAssignment =>
      !_lan &&
      c.host.access?.approved == true &&
      c.host.access?.supportsProjectAgentAssignment == true;

  bool _mayAssign(ProjectAgent? lead) =>
      !_lan && mayAssignProjectAgentWorkers(c.host.access, lead: lead);

  Future<void> _restoreClearedRole(
    String workerSessionId,
    WorkerRole previousRole,
  ) async {
    final lead = _status?.lead;
    if (!mounted ||
        _busy ||
        lead == null ||
        !_mayEditLead(lead) ||
        !lead.workers.any((w) => w.sessionId == workerSessionId)) {
      return;
    }
    await _run(
      'worker-role',
      worker: workerSessionId,
      role: WorkerRoleInput(
        label: previousRole.label,
        description: previousRole.description,
      ),
    );
  }

  Future<void> _openAssignWorkers(ProjectAgentStatus status) async {
    final updated = await showWorkerAssignmentSheet(
      context,
      client: c.client,
      host: c.host,
      catalog: c.host.catalog,
      leadSession: c.session,
      lead: status.lead,
      mayAssign: _mayAssign(status.lead),
      leadStatusListenable: _statusNotifier,
      loadLead: () async {
        final fresh = await _read(rethrowErrors: true);
        if (fresh == null) {
          throw StateError('ProjectAgentScreen unmounted during lead read');
        }
        return fresh;
      },
      onStatusUpdated: (next) {
        if (!mounted) return;
        _applyAuthoritativeStatus(next);
      },
    );
    if (updated != null && mounted) {
      _applyAuthoritativeStatus(updated);
    }
  }

  Widget? _recoveryButton(
    BuildContext context,
    ProjectAgentFailure failure, {
    ProjectAgent? lead,
  }) {
    final s = context.strings;
    return switch (failure.recovery) {
      ProjectAgentRecoveryKind.refresh => TextButton(
        key: const ValueKey('project-agent-recovery-refresh'),
        onPressed: _busy
            ? null
            : () {
                setState(() => _failure = null);
                unawaited(_read());
              },
        child: Text(s.retry),
      ),
      ProjectAgentRecoveryKind.reconcile => null,
      ProjectAgentRecoveryKind.retry => TextButton(
        key: const ValueKey('project-agent-recovery-refresh'),
        onPressed: _busy
            ? null
            : () {
                setState(() => _failure = null);
                unawaited(_read());
              },
        child: Text(s.retry),
      ),
      ProjectAgentRecoveryKind.resumeDelegation
          when lead != null && lead.paused && _mayEditLead(lead) =>
        TextButton(
          key: const ValueKey('project-agent-recovery-resume'),
          onPressed: _busy ? null : () => unawaited(_run('resume')),
          child: Text(s.projectAgentResume),
        ),
      ProjectAgentRecoveryKind.resumeDelegation ||
      ProjectAgentRecoveryKind.none => null,
    };
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: c.host,
    builder: (context, _) => _buildPage(context),
  );

  Widget _buildPage(BuildContext context) {
    final s = context.strings;
    final status = _status;
    final lead = status?.lead;
    final catalog = c.host.catalog;
    final workerDisplay = lead == null
        ? const <String, WorkerDisplayInfo>{}
        : resolveProjectAgentWorkerDisplayMap(
            lead,
            strings: s,
            catalog: catalog,
            host: c.host,
          );
    ProjectAgentWorker? editingRoleWorker;
    if (lead != null && _editingRoleWorkerId != null) {
      for (final worker in lead.workers) {
        if (worker.sessionId == _editingRoleWorkerId) {
          editingRoleWorker = worker;
          break;
        }
      }
    }
    final editingWorkerName = editingRoleWorker == null
        ? null
        : (workerDisplay[editingRoleWorker.sessionId]?.displayName ??
              editingRoleWorker.name);
    final title = editingWorkerName != null
        ? s.projectAgentRoleEditTitle(editingWorkerName)
        : s.projectAgent;
    final activeForm = editingRoleWorker == null ? _form : null;
    final hasSubView = editingRoleWorker != null || activeForm != null;
    final subViewDirty = editingRoleWorker != null
        ? _roleEditorDirty
        : (activeForm?.isDirty ?? false);
    Future<void> leaveSubView({required bool dirty}) async {
      if (_busy || _confirmingDiscard) return;
      if (dirty) {
        _confirmingDiscard = true;
        final confirmed = await confirmAction(
          context,
          s.discardChangesTitle,
          s.discardChangesHint,
          destructive: true,
          confirmLabel: s.discardChanges,
        );
        _confirmingDiscard = false;
        if (!confirmed || !mounted) return;
      }
      setState(() {
        _editingRoleWorkerId = null;
        _roleEditorDirty = false;
        _form = null;
        _failure = null;
      });
    }

    Future<void> submitForm(_Form form) async {
      final operation = form.update ? 'update' : 'designate';
      if (await _run(operation, scope: form.scope()) && mounted) {
        setState(() => _form = null);
      }
    }

    return PopScope(
      canPop: !_busy && !hasSubView,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop || _busy || !hasSubView) return;
        unawaited(leaveSubView(dirty: subViewDirty));
      },
      child: Scaffold(
        appBar: appNavigationBar(
          context,
          title: title,
          actions: [
            if (activeForm != null) ...[
              LiquidGlassAction(
                id: 'project-agent-cancel',
                label: s.cancel,
                onPressed: _busy
                    ? null
                    : () => unawaited(leaveSubView(dirty: activeForm.isDirty)),
              ),
              LiquidGlassAction(
                id: 'project-agent-save',
                label: activeForm.update ? s.save : s.projectAgentDesignate,
                onPressed: _busy ? null : () => unawaited(submitForm(activeForm)),
              ),
            ],
          ],
        ),
        body: ListView(
          padding: const EdgeInsets.fromLTRB(
            AppSpace.gutter,
            8,
            AppSpace.gutter,
            32,
          ),
          children: [
            if (_lan || status == null && _olderComputer(_error))
              _disabledDesignate(s)
            else if (status == null && _error == null)
              if (_showLoading)
                const Padding(
                  padding: EdgeInsets.only(top: 24),
                  child: Center(child: AppActivityIndicator()),
                )
              else
                const SizedBox.shrink()
            else if (status == null)
              _readFailureView(context, _error!)
            else if (lead != null)
              ...(editingRoleWorker != null
                  ? [
                      WorkerRoleEditor(
                        workerSessionId: editingRoleWorker.sessionId,
                        workerName: editingWorkerName!,
                        initialRole: editingRoleWorker.role,
                        busy: _busy,
                        editable: _mayEditLead(lead),
                        failure: _failure,
                        recoveryAction: _failure == null
                            ? null
                            : _recoveryButton(context, _failure!, lead: lead),
                        onDirtyChanged: (dirty) {
                          if (_roleEditorDirty != dirty && mounted) {
                            setState(() => _roleEditorDirty = dirty);
                          }
                        },
                        onSave: (role) async {
                          final saved = await _run(
                            'worker-role',
                            worker: editingRoleWorker!.sessionId,
                            role: role,
                          );
                          if (saved && mounted) {
                            setState(() {
                              _editingRoleWorkerId = null;
                              _roleEditorDirty = false;
                            });
                          }
                        },
                        onClear: () async {
                          final workerId = editingRoleWorker!.sessionId;
                          final workerName = editingWorkerName;
                          final previousRole = editingRoleWorker.role;
                          final cleared = await _run(
                            'worker-role',
                            worker: workerId,
                            clearRole: true,
                          );
                          if (cleared && mounted) {
                            setState(() {
                              _editingRoleWorkerId = null;
                              _roleEditorDirty = false;
                            });
                            if (previousRole != null && context.mounted) {
                              showAppToast(
                                context,
                                s.projectAgentRoleClearedToast(workerName),
                                actionLabel: s.undo,
                                onAction: () => unawaited(
                                  _restoreClearedRole(workerId, previousRole),
                                ),
                              );
                            }
                          }
                        },
                        onCancel: () =>
                            unawaited(leaveSubView(dirty: _roleEditorDirty)),
                      ),
                    ]
                  : _form != null
                  ? _formView(_form!, lead: lead)
                  : _lead(
                      context,
                      status,
                      lead,
                      catalog: catalog,
                      workerDisplay: workerDisplay,
                    ))
            else
              ..._setUp(context, status),
          ],
        ),
      ),
    );
  }

  Widget _readFailureView(BuildContext context, Object error) {
    final failure = extractProjectAgentFailure(
      error,
      Localizations.localeOf(context),
    );
    final canRetry =
        failure.recovery == ProjectAgentRecoveryKind.retry ||
        failure.recovery == ProjectAgentRecoveryKind.refresh ||
        failure.recovery == ProjectAgentRecoveryKind.reconcile;
    return ErrorNotice(
      error,
      message: failure.phrase,
      retry: canRetry
          ? () {
              setState(() => _error = null);
              unawaited(_read(allowBackoff: true));
            }
          : null,
    );
  }

  Widget _disabledDesignate(AppLocalizations s) => LiquidGlassButton(
    prominent: true,
    label: s.projectAgentDesignate,
    onPressed: null,
  );

  List<Widget> _setUp(BuildContext context, ProjectAgentStatus status) {
    final s = context.strings;
    final eligibility = status.eligibility;
    if (!status.capable && eligibility == null) return [];
    final canDesignate = _mayLead && status.leadAvailable;
    final form = _form;
    if (form == null) {
      return [
        if (eligibility != null &&
            _LeadStatusBadges.hasContent(eligibility)) ...[
          AppGroup(
            children: [
              Padding(
                padding: const EdgeInsets.all(14),
                child: _LeadStatusBadges(eligibility: eligibility),
              ),
            ],
          ),
          const SizedBox(height: 16),
        ],
        if (_failure case final failure?) ...[
          ProjectAgentFailureBanner(
            failure: failure,
            recoveryAction: _recoveryButton(context, failure),
          ),
          const SizedBox(height: 12),
        ],
        if (!canDesignate)
          _disabledDesignate(s)
        else
          LiquidGlassButton(
            prominent: true,
            label: '${s.projectAgentDesignate}…',
            onPressed: () => setState(() {
              _failure = null;
              _form = _Form();
            }),
          ),
        if (_supportsAssignment) ...[
          const SizedBox(height: 12),
          AppGroup(
            children: [
              SettingsRow(
                key: const ValueKey('project-agent-assign-workers'),
                icon: Icons.person_add_alt_1_outlined,
                label: s.projectAgentAssignWorkers,
                onTap: _busy
                    ? null
                    : () => unawaited(_openAssignWorkers(status)),
              ),
            ],
          ),
        ],
      ];
    }
    return _formView(form);
  }

  /// Setting one up, or changing the settings of the one there is: what it
  /// may decide, automatic turn cap, and model inactivity threshold.
  List<Widget> _formView(_Form form, {ProjectAgent? lead}) {
    final s = context.strings;
    final approve = _device?.approve == true;
    return [
      AppGroup(
        header: s.projectAgentDecides,
        children: [
          SettingsRow.toggle(
            label: s.projectAgentApproveFiles,
            selected: form.files,
            onChanged: approve ? (on) => setState(() => form.files = on) : null,
          ),
          SettingsRow.toggle(
            label: s.projectAgentApproveCommands,
            selected: form.commands,
            onChanged: approve
                ? (on) => setState(() => form.commands = on)
                : null,
          ),
          SettingsRow.toggle(
            label: s.projectAgentAnswers,
            selected: form.answers,
            onChanged: (on) => setState(() => form.answers = on),
          ),
        ],
      ),
      const SizedBox(height: 16),
      AppGroup(
        children: [
          _Stepper(
            key: const ValueKey('project-agent-max-auto-turns'),
            label: s.projectAgentMaxAutoTurns,
            value: form.maxAutoTurns,
            min: 1,
            max: 100,
            onChanged: (value) => setState(() => form.maxAutoTurns = value),
          ),
          _Stepper(
            key: const ValueKey('project-agent-stall-minutes'),
            label: s.projectAgentStallMinutes,
            value: form.stallMinutes,
            min: _Form.minStallMinutes,
            max: _Form.maxStallMinutes,
            onChanged: (value) => setState(() => form.stallMinutes = value),
          ),
        ],
      ),
      if (_failure case final failure?) ...[
        const SizedBox(height: 14),
        ProjectAgentFailureBanner(
          failure: failure,
          recoveryAction: _recoveryButton(context, failure, lead: lead),
        ),
      ],
    ];
  }

  List<Widget> _lead(
    BuildContext context,
    ProjectAgentStatus status,
    ProjectAgent lead, {
    required ConversationCatalog? catalog,
    required Map<String, WorkerDisplayInfo> workerDisplay,
  }) {
    final s = context.strings, colors = AppColors.of(context);
    final decided = [
      if (lead.scope.approvals.contains('file-change'))
        s.projectAgentApproveFiles,
      if (lead.scope.approvals.contains('command'))
        s.projectAgentApproveCommands,
      if (lead.scope.answers) s.projectAgentAnswers,
    ];
    final paused = switch (lead.reason) {
      _ when lead.recovering => s.delegationRecovering,
      'restart-confirmation-required' => s.projectAgentPausedRestart,
      'authorization-changed' => s.projectAgentPausedAuthorization,
      'auto-turn-limit' => s.projectAgentPausedLimit,
      'usage-limit' => s.projectAgentPausedUsageLimit,
      'report-undelivered' => s.projectAgentPausedUndelivered,
      _ => s.projectAgentPausedUser,
    };
    final pauseAlert =
        lead.paused &&
        !lead.recovering &&
        lead.reason != null &&
        lead.reason != 'user-paused';
    // Resuming answers for all the Project Agent then does, as setting it up;
    // so does changing its settings and Worker roles.
    final mayResume = _mayEditLead(lead);
    final mayPause = _full && _device!.send;
    final mayRelease = _full && _device!.manage;
    final showToggle = !lead.recovering && (lead.paused ? mayResume : mayPause);
    final supportsRoleEditing =
        lead.roleChanges != null || lead.workers.any((w) => w.role != null);
    final reviews = ProjectAgentReviewProjection(
      lead,
      strings: s,
      catalog: catalog,
      host: c.host,
      workerDisplay: workerDisplay,
    );
    final roleChanges = lead.roleChanges == null
        ? const <WorkerRoleChange>[]
        : lead.roleChanges!.reversed.toList();

    return [
      AppGroup(
        key: const ValueKey('project-agent-summary'),
        children: [
          Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  [
                    s.projectAgentWorkers(lead.workers.length),
                    if (lead.pendingReports > 0)
                      s.projectAgentPendingReports(lead.pendingReports),
                  ].join(' · '),
                  style: AppText.rowTitle.copyWith(color: colors.textPrimary),
                ),
                if (status.eligibility case final eligibility?
                    when _LeadStatusBadges.hasContent(eligibility)) ...[
                  const SizedBox(height: 8),
                  _LeadStatusBadges(eligibility: eligibility),
                ],
                if (decided.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Text(
                    s.projectAgentDecided(
                      decided.join(
                        Localizations.localeOf(context).languageCode == 'en'
                            ? ', '
                            : '、',
                      ),
                    ),
                    style: AppText.rowSubtitle.copyWith(
                      height: 1.4,
                      color: colors.textSecondary,
                    ),
                  ),
                ],
                if (lead.paused) ...[
                  const SizedBox(height: 8),
                  Text(
                    paused,
                    style: AppText.rowSubtitle.copyWith(
                      height: 1.4,
                      color: pauseAlert
                          ? colors.waiting.text
                          : colors.textSecondary,
                    ),
                  ),
                ],
                ProjectAgentNoticeRow(notice: lead.notice),
              ],
            ),
          ),
          if (!mayResume)
            SettingsRow(
              label: s.projectAgentStall,
              value: s.durationMinutesShort(
                lead.scope.stallMinutes ?? _Form.defaultStallMinutes,
              ),
              chevron: false,
            ),
        ],
      ),
      if (reviews.rows.isNotEmpty) ...[
        const SizedBox(height: 16),
        ProjectAgentReviews(
          rows: reviews.rows,
          open: (id) =>
              context.push('/conversation/${Uri.encodeComponent(id)}'),
        ),
      ],
      if (lead.workers.isNotEmpty) ...[
        const SizedBox(height: 16),
        AppGroup(
          children: [
            for (final worker in lead.workers)
              _workerRow(
                context,
                s,
                worker,
                display:
                    workerDisplay[worker.sessionId] ??
                    (
                      displayName: worker.name,
                      baseName: worker.name,
                      disambiguator: null,
                      visibleRoleLabel: worker.role?.label.trim().isNotEmpty == true
                          ? worker.role!.label.trim()
                          : null,
                    ),
                // Stopping a turn is a stop like any other; letting a
                // worker go is as ending the Project Agent is.
                mayStop: mayPause,
                mayRemove: mayRelease,
                supportsRoleEditing: supportsRoleEditing,
                mayEditRole: mayResume,
                reviewBadge: reviews.workerBadges[worker.sessionId],
              ),
          ],
        ),
      ],
      if (roleChanges.isNotEmpty) ...[
        const SizedBox(height: 16),
        AppGroup(
          key: const ValueKey('project-agent-role-changes'),
          header: s.projectAgentRoleChangesTitle,
          children: [
            for (final change in roleChanges)
              _roleChangeRow(
                context,
                s,
                change,
                workers: lead.workers,
                catalog: catalog,
              ),
          ],
        ),
      ],
      if (_failure case final failure?) ...[
        const SizedBox(height: 14),
        ProjectAgentFailureBanner(
          failure: failure,
          recoveryAction: _recoveryButton(context, failure, lead: lead),
        ),
      ],
      if (_supportsAssignment || showToggle || mayResume) ...[
        const SizedBox(height: 16),
        AppGroup(
          separatorIndent: SettingsRow.textInset,
          children: [
            if (_supportsAssignment)
              SettingsRow(
                key: const ValueKey('project-agent-assign-workers'),
                icon: Icons.person_add_alt_1_outlined,
                label: s.projectAgentAssignWorkers,
                onTap: _busy
                    ? null
                    : () => unawaited(_openAssignWorkers(status)),
              ),
            if (showToggle)
              SettingsRow(
                key: const ValueKey('project-agent-pause-toggle'),
                icon: lead.paused
                    ? Icons.play_arrow_outlined
                    : Icons.pause_outlined,
                label: lead.paused ? s.projectAgentResume : s.projectAgentPause,
                chevron: false,
                onTap: _busy
                    ? null
                    : () => unawaited(_run(lead.paused ? 'resume' : 'pause')),
              ),
            if (mayResume)
              SettingsRow(
                key: const ValueKey('project-agent-edit'),
                icon: Icons.tune,
                label: s.projectAgentEdit,
                onTap: _busy
                    ? null
                    : () => setState(() {
                        _failure = null;
                        _form = _Form.of(lead.scope);
                      }),
              ),
          ],
        ),
      ],
      if (mayRelease) ...[
        const SizedBox(height: AppSpace.section),
        AppGroup(
          children: [
            SettingsRow(
              key: const ValueKey('project-agent-release'),
              icon: Icons.link_off,
              label: s.projectAgentRelease,
              destructive: true,
              chevron: false,
              onTap: _busy
                  ? null
                  : () async {
                      if (await confirmAction(
                        context,
                        s.projectAgentRelease,
                        s.projectAgentReleaseConfirm,
                        destructive: true,
                        confirmLabel: s.projectAgentRelease,
                      )) {
                        await _run('release');
                      }
                    },
            ),
          ],
        ),
      ],
    ];
  }

  Widget _workerRow(
    BuildContext context,
    AppLocalizations s,
    ProjectAgentWorker worker, {
    required WorkerDisplayInfo display,
    required bool mayStop,
    required bool mayRemove,
    required bool supportsRoleEditing,
    required bool mayEditRole,
    ReviewBadge? reviewBadge,
  }) {
    final colors = AppColors.of(context);
    final locale = Localizations.localeOf(context);
    final modelSummary = s.workerModelSummary(worker.settings);
    final title = worker.title;
    final lastReportAt = worker.lastReportAt;
    final meta = [
      if (title != null && title.isNotEmpty) title,
      if (lastReportAt != null)
        displayTime(context, lastReportAt.toIso8601String()),
    ].join(' · ');
    final metaLine = meta.isEmpty ? null : meta;
    final roleLabel = display.visibleRoleLabel;
    final executionBadge = switch (worker.eligibility?.executionSide) {
      'terminal' => s.projectAgentExecutionTerminal,
      'external' => s.projectAgentExecutionExternal,
      _ => null,
    };
    final unavailablePhrase =
        worker.eligibility != null &&
            !worker.eligibility!.availability.available
        ? projectAgentReasonPhrase(
            locale,
            worker.eligibility!.availability.reason,
          )
        : null;
    final hasBadges =
        roleLabel != null ||
        executionBadge != null ||
        unavailablePhrase != null ||
        reviewBadge != null;
    final trailingActions = _workerActions(
      worker,
      displayName: display.displayName,
      mayStop: mayStop,
      mayRemove: mayRemove,
    );
    final statusTone = switch (worker.status) {
      'running' || 'starting' => StatusTone.running,
      'awaiting-approval' || 'waiting-input' => StatusTone.waiting,
      _ => StatusTone.neutral,
    };

    return Column(
      key: ValueKey('worker-row-${worker.sessionId}'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        InkWell(
          onTap: () => unawaited(
            context.push(
              '/conversation/${Uri.encodeComponent(worker.sessionId)}',
            ),
          ),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48),
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                14,
                12,
                14,
                supportsRoleEditing ? 6 : 12,
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            StatusMark(statusTone, size: 7, spinning: false),
                            const SizedBox(width: 8),
                            Expanded(
                              child: WorkerDisplayNameText(
                                info: display,
                                style: AppText.rowTitle.copyWith(
                                  fontWeight: FontWeight.w500,
                                  color: colors.textPrimary,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Text(
                              _workerStatus(s, worker.status),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: AppText.rowSubtitle.copyWith(
                                color: colors.textSecondary,
                              ),
                            ),
                          ],
                        ),
                        if (hasBadges) ...[
                          const SizedBox(height: 6),
                          Padding(
                            padding: const EdgeInsetsDirectional.only(
                              start: 15,
                            ),
                            child: Wrap(
                              spacing: 6,
                              runSpacing: 4,
                              children: [
                                if (roleLabel != null)
                                  _BadgePill(
                                    key: ValueKey(
                                      'worker-role-badge-${worker.sessionId}',
                                    ),
                                    label: roleLabel,
                                    background: colors.running.soft,
                                    border: colors.running.main.withValues(
                                      alpha: 0.25,
                                    ),
                                    foreground: colors.running.text,
                                  ),
                                if (executionBadge != null)
                                  _BadgePill(
                                    key: ValueKey(
                                      'worker-execution-${worker.sessionId}',
                                    ),
                                    label: executionBadge,
                                    background: colors.surface2,
                                    border: colors.separator,
                                    foreground: colors.textSecondary,
                                  ),
                                if (reviewBadge != null)
                                  _BadgePill(
                                    label: reviewBadge.label(s),
                                    background: colors
                                        .status(reviewBadge.tone)
                                        .soft,
                                    border: colors
                                        .status(reviewBadge.tone)
                                        .main
                                        .withValues(alpha: 0.25),
                                    foreground: colors
                                        .status(reviewBadge.tone)
                                        .text,
                                  ),
                                if (unavailablePhrase != null)
                                  _BadgePill(
                                    key: ValueKey(
                                      'worker-unavailable-${worker.sessionId}',
                                    ),
                                    label: unavailablePhrase,
                                    background: colors.waiting.soft,
                                    border: colors.waiting.main.withValues(
                                      alpha: 0.3,
                                    ),
                                    foreground: colors.waiting.text,
                                  ),
                              ],
                            ),
                          ),
                        ],
                        if (metaLine != null) ...[
                          const SizedBox(height: 4),
                          Padding(
                            padding: const EdgeInsetsDirectional.only(
                              start: 15,
                            ),
                            child: Text(
                              metaLine,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: AppText.meta.copyWith(
                                color: colors.textSecondary,
                              ),
                            ),
                          ),
                        ],
                        if (modelSummary != null) ...[
                          const SizedBox(height: 2),
                          Padding(
                            padding: const EdgeInsetsDirectional.only(
                              start: 15,
                            ),
                            child: Text(
                              modelSummary,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: AppText.meta.copyWith(
                                color: colors.textTertiary,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  if (trailingActions != null) ...[
                    const SizedBox(width: 4),
                    trailingActions,
                  ],
                  const SizedBox(width: 4),
                  Icon(
                    Icons.chevron_right,
                    size: AppIconSize.tiny,
                    color: colors.textTertiary,
                  ),
                ],
              ),
            ),
          ),
        ),
        if (supportsRoleEditing)
          Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(29, 0, 14, 10),
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: OutlinedButton(
                key: ValueKey('worker-role-edit-${worker.sessionId}'),
                style: OutlinedButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  minimumSize: const Size(0, 32),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 6,
                  ),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                onPressed: _busy || !mayEditRole
                    ? null
                    : () => setState(() {
                        _failure = null;
                        _roleEditorDirty = false;
                        _editingRoleWorkerId = worker.sessionId;
                      }),
                child: Text(s.projectAgentRoleEdit),
              ),
            ),
          ),
      ],
    );
  }

  Widget _roleChangeRow(
    BuildContext context,
    AppLocalizations s,
    WorkerRoleChange change, {
    required List<ProjectAgentWorker> workers,
    required ConversationCatalog? catalog,
  }) {
    final colors = AppColors.of(context);
    final rawActor = change.updatedBy == 'project-agent'
        ? s.projectAgentRoleActorProjectAgent
        : s.projectAgentRoleActorUser;
    final locale = Localizations.localeOf(context);
    final actor =
        locale.languageCode == 'zh' &&
            RegExp(r'[A-Za-z0-9]$').hasMatch(rawActor)
        ? '$rawActor '
        : rawActor;
    final workerName = resolveRoleChangeWorkerName(
      workerSessionId: change.workerSessionId,
      workers: workers,
      strings: s,
      catalog: catalog,
      host: c.host,
    );
    final summary = change.roleLabel != null
        ? s.projectAgentRoleChangedSet(actor, workerName, change.roleLabel!)
        : s.projectAgentRoleChangedCleared(actor, workerName);
    final time = displayTime(
      context,
      change.updatedAt?.toIso8601String() ?? change.updatedAtRaw,
    );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.baseline,
        textBaseline: TextBaseline.alphabetic,
        children: [
          Expanded(
            child: Text(
              summary,
              style: AppText.rowSubtitle.copyWith(color: colors.textPrimary),
            ),
          ),
          const SizedBox(width: 10),
          Text(
            time,
            style: AppText.meta.copyWith(
              fontFeatures: const [FontFeature.tabularFigures()],
              color: colors.textSecondary,
            ),
          ),
        ],
      ),
    );
  }

  /// What this device may do with one worker besides opening it: stop the
  /// turn it runs, or let it go. Nothing when it may do neither.
  Widget? _workerActions(
    ProjectAgentWorker worker, {
    required String displayName,
    required bool mayStop,
    required bool mayRemove,
  }) {
    final stopAction = worker.eligibility?.hasAction('stop') == true
        ? worker.eligibility!.actions['stop']
        : null;
    final showStop =
        mayStop &&
        (worker.stopEnabledFlag == true ||
            (worker.stopEnabledFlag == null && stopAction != null));
    final stopAllowed = stopAction == null || stopAction == true;
    if (!showStop && !mayRemove) return null;
    final s = context.strings;
    return Builder(
      builder: (anchor) => IconButton(
        key: ValueKey('worker-actions-${worker.sessionId}'),
        tooltip: s.moreOptions,
        icon: const Icon(Icons.more_horiz),
        onPressed: _busy
            ? null
            : () async {
                final choice = await showLiquidGlassMenu<String>(
                  context: context,
                  anchorContext: anchor,
                  semanticLabel: displayName,
                  fitContent: true,
                  items: [
                    if (showStop)
                      LiquidGlassMenuItem(
                        value: 'worker-stop',
                        label: s.projectAgentStopWorker,
                        icon: Icons.stop_circle_outlined,
                        sfSymbol: 'stop.circle',
                        enabled: stopAllowed,
                      ),
                    if (mayRemove)
                      LiquidGlassMenuItem(
                        value: 'worker-remove',
                        label: s.projectAgentRemoveWorker,
                        icon: Icons.person_remove_outlined,
                        sfSymbol: 'person.badge.minus',
                        destructive: true,
                      ),
                  ],
                );
                if (!mounted || choice == null) return;
                if (choice == 'worker-stop') {
                  await _run('stop-worker', worker: worker.sessionId);
                } else if (await confirmAction(
                  context,
                  s.projectAgentRemoveWorker,
                  s.projectAgentRemoveConfirm(displayName),
                  destructive: true,
                  confirmLabel: s.projectAgentRemoveWorker,
                )) {
                  await _run('remove-worker', worker: worker.sessionId);
                }
              },
      ),
    );
  }

  String _workerStatus(AppLocalizations s, String status) => switch (status) {
    'running' => s.running,
    'starting' => s.projectAgentWorkerStarting,
    'idle' => s.idle,
    'awaiting-approval' => s.projectAgentWorkerAwaitingApproval,
    'waiting-input' => s.projectAgentWorkerWaitingInput,
    'unavailable' => s.projectAgentWorkerUnavailable,
    _ => '—',
  };
}

class _LeadStatusBadges extends StatelessWidget {
  const _LeadStatusBadges({required this.eligibility});

  final ProjectAgentLeadEligibility eligibility;

  static bool hasContent(ProjectAgentLeadEligibility eligibility) =>
      !eligibility.availability.available || eligibility.toolsReady == false;

  @override
  Widget build(BuildContext context) {
    final s = context.strings;
    final colors = AppColors.of(context);
    final locale = Localizations.localeOf(context);
    final availabilityPhrase = !eligibility.availability.available
        ? projectAgentReasonPhrase(locale, eligibility.availability.reason)
        : null;
    return Wrap(
      key: const ValueKey('project-agent-lead-badges'),
      spacing: 6,
      runSpacing: 6,
      children: [
        if (availabilityPhrase != null)
          _BadgePill(
            key: const ValueKey('project-agent-lead-availability'),
            label: availabilityPhrase,
            background: colors.waiting.soft,
            border: colors.waiting.main.withValues(alpha: 0.3),
            foreground: colors.waiting.text,
          ),
        if (eligibility.toolsReady == false)
          _BadgePill(
            key: const ValueKey('project-agent-lead-tools-ready'),
            label: s.projectAgentToolsNotReady,
            background: colors.waiting.soft,
            border: colors.waiting.main.withValues(alpha: 0.3),
            foreground: colors.waiting.text,
          ),
      ],
    );
  }
}

class _BadgePill extends StatelessWidget {
  const _BadgePill({
    super.key,
    required this.label,
    required this.background,
    required this.border,
    required this.foreground,
  });

  final String label;
  final Color background;
  final Color border;
  final Color foreground;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      color: background,
      borderRadius: BorderRadius.circular(AppRadius.sm),
      border: Border.all(color: border),
    ),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      child: Text(
        label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: AppText.tag.copyWith(color: foreground),
      ),
    ),
  );
}

/// The setup form: what a new Project Agent may decide, automatic turn limit,
/// and model inactivity threshold, or what the existing one may ([update]).
class _Form {
  static const int defaultStallMinutes = 10;
  static const int minStallMinutes = 3;
  static const int maxStallMinutes = 120;

  _Form()
    : update = false,
      _initialFiles = false,
      _initialCommands = false,
      _initialAnswers = false,
      _initialMaxAutoTurns = 25,
      _initialStallMinutes = defaultStallMinutes;

  /// A Project Agent's settings as they are, to change.
  _Form.of(ProjectAgentScope scope)
    : update = true,
      _initialFiles = scope.approvals.contains('file-change'),
      _initialCommands = scope.approvals.contains('command'),
      _initialAnswers = scope.answers,
      _initialMaxAutoTurns = scope.maxAutoTurns.clamp(1, 100),
      _initialStallMinutes = (scope.stallMinutes ?? defaultStallMinutes).clamp(
        minStallMinutes,
        maxStallMinutes,
      ) {
    files = _initialFiles;
    commands = _initialCommands;
    answers = _initialAnswers;
    maxAutoTurns = _initialMaxAutoTurns;
    stallMinutes = _initialStallMinutes;
  }

  final bool update;
  final bool _initialFiles, _initialCommands, _initialAnswers;
  final int _initialMaxAutoTurns, _initialStallMinutes;
  bool files = false, commands = false, answers = false;
  int maxAutoTurns = 25;
  int stallMinutes = defaultStallMinutes;

  bool get isDirty =>
      files != _initialFiles ||
      commands != _initialCommands ||
      answers != _initialAnswers ||
      maxAutoTurns != _initialMaxAutoTurns ||
      stallMinutes != _initialStallMinutes;

  Map<String, Object?> scope() => {
    'maxAutoTurns': maxAutoTurns,
    'stallMinutes': stallMinutes.clamp(minStallMinutes, maxStallMinutes),
    'approvals': [if (files) 'file-change', if (commands) 'command'],
    'answers': answers,
  };
}

/// A whole number from [min] to [max], using the adaptive glass stepper.
class _Stepper extends StatelessWidget {
  const _Stepper({
    super.key,
    required this.label,
    required this.value,
    this.min = 1,
    required this.max,
    required this.onChanged,
  });
  final String label;
  final int value, min, max;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) => SettingsRow(
    label: label,
    trailing: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          '$value',
          style: AppText.rowTitle.copyWith(
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
        const SizedBox(width: 12),
        LiquidGlassStepper(
          value: value.toDouble().clamp(min.toDouble(), max.toDouble()),
          min: min.toDouble(),
          max: max.toDouble(),
          step: 1,
          semanticLabel: label,
          onChanged: (next) => onChanged(next.round().clamp(min, max)),
        ),
      ],
    ),
  );
}
