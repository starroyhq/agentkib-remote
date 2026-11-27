import 'dart:async';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../core/strings.dart';
import '../ui/app_theme.dart';
import '../ui/chrome.dart';
import '../ui/common.dart';
import '../ui/group.dart';
import '../ui/popover_menu.dart';
import '../ui/settings_row.dart';
import '../ui/tokens.dart';
import 'conversation_controller.dart';

/// A conversation as a Project Agent: its workers, stopping one's turn or
/// letting one go, and changing its settings, pausing, resuming or ending it;
/// or setting it up. The computer decides what this device may do; the page
/// offers only that (AgentKib's docs/agents/project-agent.md).
class ProjectAgentScreen extends StatefulWidget {
  const ProjectAgentScreen({super.key, required this.controller});
  final ConversationController controller;

  @override
  State<ProjectAgentScreen> createState() => _ProjectAgentScreenState();
}

class _ProjectAgentScreenState extends State<ProjectAgentScreen> {
  ProjectAgentStatus? _status;
  Object? _error;
  bool _busy = false;
  bool _showLoading = false;
  _Form? _form;
  Timer? _timer;
  Timer? _loadingTimer;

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
    unawaited(_read());
    // Workers change by themselves; the page is open only for a while.
    _timer = Timer.periodic(const Duration(seconds: 5), (_) => _read());
  }

  @override
  void dispose() {
    _loadingTimer?.cancel();
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _read() async {
    try {
      final status = await c.client.projectAgent(c.session.id);
      if (mounted) {
        _loadingTimer?.cancel();
        setState(() {
          _status = status;
          _error = null;
          _showLoading = false;
        });
      }
    } catch (error) {
      // Asking a computer from before Project Agents again changes nothing.
      if (_olderComputer(error)) _timer?.cancel();
      if (mounted && _status == null) {
        _loadingTimer?.cancel();
        setState(() {
          _error = error;
          _showLoading = false;
        });
      }
    }
  }

  bool get _lan => c.client.connection.isLan;

  /// A computer whose AgentKib predates Project Agents answers 404 `not_found`.
  static bool _olderComputer(Object? error) =>
      error is ApiException &&
      error.statusCode == 404 &&
      error.code == 'not_found';

  /// Runs one change; a refusal stays on the page with the computer's reason.
  /// [worker] is the session of the worker a change is about.
  Future<bool> _run(
    String operation, {
    Map<String, Object?>? scope,
    String? worker,
  }) async {
    setState(() => _busy = true);
    final status = await perform(
      context,
      () => c.client.manageProjectAgent(
        c.session.id,
        operation,
        scope: scope,
        worker: worker,
      ),
    );
    if (!mounted) return false;
    setState(() {
      _busy = false;
      if (status != null) _status = status;
    });
    return status != null;
  }

  DeviceAccess? get _device => c.host.access?.device;
  bool get _full => _device?.accessMode == 'full';

  /// What a Project Agent does in this device's name: open and manage
  /// conversations, send and queue.
  bool get _mayLead =>
      _full && _device!.send && _device!.manage && _device!.advancedControl;

  @override
  Widget build(BuildContext context) {
    final s = context.strings;
    final status = _status;
    return Scaffold(
      appBar: appNavigationBar(context, title: s.projectAgent),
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
                child: Center(child: CircularProgressIndicator.adaptive()),
              )
            else
              const SizedBox.shrink()
          else if (status == null)
            ErrorNotice(_error!, retry: _read)
          else if (status.lead case final lead?)
            ...(_form == null ? _lead(context, lead) : _formView(_form!))
          else
            ..._setUp(context, status),
        ],
      ),
    );
  }

  Widget _disabledDesignate(AppLocalizations s) =>
      FilledButton(onPressed: null, child: Text(s.projectAgentDesignate));

  List<Widget> _setUp(BuildContext context, ProjectAgentStatus status) {
    final s = context.strings, colors = AppColors.of(context);
    if (!status.capable) return [];
    if (!_mayLead) return [_disabledDesignate(s)];
    final form = _form;
    if (form == null) {
      return [
        AppGroup(
          children: [
            Padding(
              padding: const EdgeInsets.all(14),
              child: Text(
                s.projectAgentHint,
                style: AppText.rowSubtitle.copyWith(
                  height: 1.4,
                  color: colors.textSecondary,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 16),
        FilledButton(
          onPressed: () => setState(() => _form = _Form()),
          child: Text('${s.projectAgentDesignate}…'),
        ),
      ];
    }
    return _formView(form);
  }

  /// Setting one up, or changing the settings of the one there is: what it
  /// may decide, automatic turn cap, and model inactivity threshold.
  List<Widget> _formView(_Form form) {
    final s = context.strings;
    final approve = _device?.approve == true;
    return [
      AppGroup(
        header: s.projectAgentDecides,
        footer: s.projectAgentDecidesNote,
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
      const SizedBox(height: 16),
      FilledButton(
        onPressed: _busy
            ? null
            : () async {
                final operation = form.update ? 'update' : 'designate';
                if (await _run(operation, scope: form.scope()) && mounted) {
                  setState(() => _form = null);
                }
              },
        child: Text(form.update ? s.save : s.projectAgentDesignate),
      ),
      const SizedBox(height: 10),
      TextButton(
        onPressed: () => setState(() => _form = null),
        child: Text(s.cancel),
      ),
    ];
  }

  List<Widget> _lead(BuildContext context, ProjectAgent lead) {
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
    // so does changing its settings.
    final mayResume =
        _mayLead && (lead.scope.approvals.isEmpty || _device!.approve);
    final mayPause = _full && _device!.send;
    final mayRelease = _full && _device!.manage;
    final showToggle = !lead.recovering && (lead.paused ? mayResume : mayPause);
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
                if (!lead.recovering && lead.workers.isEmpty) ...[
                  const SizedBox(height: 8),
                  Text(
                    s.projectAgentNone,
                    style: AppText.rowSubtitle.copyWith(
                      height: 1.4,
                      color: colors.textSecondary,
                    ),
                  ),
                ],
              ],
            ),
          ),
          if (!mayResume)
            SettingsRow(
              label: s.projectAgentStallMinutes,
              value: '${lead.scope.stallMinutes ?? _Form.defaultStallMinutes}',
              chevron: false,
            ),
        ],
      ),
      if (lead.workers.isNotEmpty) ...[
        const SizedBox(height: 16),
        AppGroup(
          children: [
            for (final worker in lead.workers)
              _workerRow(
                context,
                s,
                worker,
                // Stopping a turn is a stop like any other; letting a
                // worker go is as ending the Project Agent is.
                mayStop: mayPause,
                mayRemove: mayRelease,
              ),
          ],
        ),
      ],
      if (showToggle || mayResume) const SizedBox(height: 16),
      if (showToggle)
        OutlinedButton(
          onPressed: _busy
              ? null
              : () => _run(lead.paused ? 'resume' : 'pause'),
          child: Text(lead.paused ? s.projectAgentResume : s.projectAgentPause),
        ),
      if (showToggle && mayResume) const SizedBox(height: 10),
      if (mayResume)
        OutlinedButton(
          key: const ValueKey('project-agent-edit'),
          onPressed: _busy
              ? null
              : () => setState(() => _form = _Form.of(lead.scope)),
          child: Text(s.projectAgentEdit),
        ),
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
    required bool mayStop,
    required bool mayRemove,
  }) {
    final modelSummary = s.workerModelSummary(worker.settings);
    final title = worker.title;
    final lastReportAt = worker.lastReportAt;
    final meta = [
      if (title != null && title.isNotEmpty) title,
      if (lastReportAt != null) displayTime(context, lastReportAt.toIso8601String()),
    ].join(' · ');
    final metaLine = meta.isEmpty ? null : meta;
    return SettingsRow(
      label: worker.name,
      value: _workerStatus(s, worker.status),
      subtitle: modelSummary ?? metaLine,
      detail: modelSummary != null ? metaLine : null,
      chevron: true,
      trailing: _workerActions(worker, mayStop: mayStop, mayRemove: mayRemove),
      // In place of this conversation and its page: one
      // conversation is on screen at a time and owns the stream.
      onTap: () => context.pushReplacement(
        '/conversation/${Uri.encodeComponent(worker.sessionId)}',
      ),
    );
  }

  /// What this device may do with one worker besides opening it: stop the
  /// turn it runs, or let it go. Nothing when it may do neither.
  Widget? _workerActions(
    ProjectAgentWorker worker, {
    required bool mayStop,
    required bool mayRemove,
  }) {
    final stop = mayStop && worker.stopEnabled;
    if (!stop && !mayRemove) return null;
    final s = context.strings;
    return Builder(
      builder: (anchor) => IconButton(
        key: ValueKey('worker-actions-${worker.sessionId}'),
        tooltip: s.moreOptions,
        icon: const Icon(Icons.more_horiz),
        onPressed: _busy
            ? null
            : () async {
                final choice = await showPopoverMenu<String>(
                  context,
                  anchorContext: anchor,
                  semanticLabel: worker.name,
                  sections: [
                    [
                      if (stop)
                        PopoverMenuItem(
                          id: 'worker-stop',
                          value: 'stop',
                          label: s.projectAgentStopWorker,
                          icon: Icons.stop_circle_outlined,
                        ),
                      if (mayRemove)
                        PopoverMenuItem(
                          id: 'worker-remove',
                          value: 'remove',
                          label: s.projectAgentRemoveWorker,
                          icon: Icons.person_remove_outlined,
                          destructive: true,
                        ),
                    ],
                  ],
                );
                if (!mounted || choice == null) return;
                if (choice == 'stop') {
                  await _run('stop-worker', worker: worker.sessionId);
                } else if (await confirmAction(
                  context,
                  s.projectAgentRemoveWorker,
                  s.projectAgentRemoveConfirm(worker.name),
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

/// The setup form: what a new Project Agent may decide, automatic turn limit,
/// and model inactivity threshold, or what the existing one may ([update]).
class _Form {
  static const int defaultStallMinutes = 10;
  static const int minStallMinutes = 3;
  static const int maxStallMinutes = 120;

  _Form() : update = false;

  /// A Project Agent's settings as they are, to change.
  _Form.of(ProjectAgentScope scope) : update = true {
    files = scope.approvals.contains('file-change');
    commands = scope.approvals.contains('command');
    answers = scope.answers;
    maxAutoTurns = scope.maxAutoTurns.clamp(1, 100);
    stallMinutes = (scope.stallMinutes ?? defaultStallMinutes).clamp(
      minStallMinutes,
      maxStallMinutes,
    );
  }

  final bool update;
  bool files = false, commands = false, answers = false;
  int maxAutoTurns = 25;
  int stallMinutes = defaultStallMinutes;

  Map<String, Object?> scope() => {
    'maxAutoTurns': maxAutoTurns,
    'stallMinutes': stallMinutes.clamp(minStallMinutes, maxStallMinutes),
    'approvals': [if (files) 'file-change', if (commands) 'command'],
    'answers': answers,
  };
}

/// A whole number from [min] to [max], one step at a time.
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
        IconButton(
          tooltip: '−',
          onPressed: value > min ? () => onChanged(value - 1) : null,
          icon: const Icon(Icons.remove),
        ),
        Text('$value'),
        IconButton(
          tooltip: '+',
          onPressed: value < max ? () => onChanged(value + 1) : null,
          icon: const Icon(Icons.add),
        ),
      ],
    ),
  );
}
