import 'dart:async';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../core/strings.dart';
import '../ui/chrome.dart';
import '../ui/common.dart';
import '../ui/group.dart';
import '../ui/settings_row.dart';
import '../ui/tokens.dart';
import 'conversation_controller.dart';

/// A Claude Code conversation as a Project Agent: its workers, and pausing,
/// resuming or ending it; or setting it up. The computer decides what this
/// device may do; the page offers only that (AgentKib's
/// docs/agents/project-agent.md).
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
  _Form? _form;
  Timer? _timer;

  ConversationController get c => widget.controller;

  @override
  void initState() {
    super.initState();
    // The computer refuses Project Agent requests over a local network
    // connection: setting one up takes full access, which it never has.
    if (_lan) return;
    unawaited(_read());
    // Workers change by themselves; the page is open only for a while.
    _timer = Timer.periodic(const Duration(seconds: 5), (_) => _read());
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _read() async {
    try {
      final status = await c.client.projectAgent(c.session.id);
      if (mounted) {
        setState(() {
          _status = status;
          _error = null;
        });
      }
    } catch (error) {
      // Asking a computer from before Project Agents again changes nothing.
      if (_olderComputer(error)) _timer?.cancel();
      if (mounted && _status == null) setState(() => _error = error);
    }
  }

  bool get _lan => c.client.connection.isLan;

  /// A computer whose AgentKib predates Project Agents answers 404 `not_found`.
  static bool _olderComputer(Object? error) =>
      error is ApiException &&
      error.statusCode == 404 &&
      error.code == 'not_found';

  /// Runs one change; a refusal stays on the page with the computer's reason.
  Future<bool> _run(String operation, {Map<String, Object?>? scope}) async {
    setState(() => _busy = true);
    final status = await perform(
      context,
      () => c.client.manageProjectAgent(c.session.id, operation, scope: scope),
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
          if (_lan)
            Text(s.projectAgentLan)
          else if (status == null && _error == null)
            const Center(child: CircularProgressIndicator.adaptive())
          else if (status == null && _olderComputer(_error))
            Text(s.projectAgentHostUpdate)
          else if (status == null)
            ErrorNotice(_error!, retry: _read)
          else if (status.lead case final lead?)
            ..._lead(context, lead)
          else
            ..._setUp(context, status),
        ],
      ),
    );
  }

  List<Widget> _setUp(BuildContext context, ProjectAgentStatus status) {
    final s = context.strings;
    if (!status.capable) return [Text(s.projectAgentUnavailable)];
    final hint = Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Text(s.projectAgentHint),
    );
    if (!_mayLead) return [hint, Text(s.projectAgentNotAllowed)];
    final form = _form;
    if (form == null) {
      return [
        hint,
        FilledButton(
          onPressed: () =>
              setState(() => _form = _Form({c.session.workspaceId})),
          child: Text('${s.projectAgentDesignate}…'),
        ),
      ];
    }
    final workspaces = c.host.catalog?.workspaces ?? const <WorkspaceSummary>[];
    final approve = _device?.approve == true;
    return [
      AppGroup(
        header: s.projectAgentWorkspaces,
        children: [
          for (final workspace in workspaces)
            SettingsRow.toggle(
              label: workspace.name,
              selected: form.workspaces.contains(workspace.id),
              onChanged: (on) => setState(
                () => on
                    ? form.workspaces.add(workspace.id)
                    : form.workspaces.remove(workspace.id),
              ),
            ),
        ],
      ),
      AppGroup(
        children: [
          SettingsRow.toggle(
            label: s.projectAgentAutoReview,
            selected: form.autoReview,
            onChanged: (on) => setState(() => form.autoReview = on),
          ),
        ],
      ),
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
      AppGroup(
        children: [
          _Stepper(
            label: s.projectAgentMaxWorkers,
            value: form.maxLanes,
            max: 8,
            onChanged: (value) => setState(() => form.maxLanes = value),
          ),
          _Stepper(
            label: s.projectAgentMaxAutoTurns,
            value: form.maxAutoTurns,
            max: 100,
            onChanged: (value) => setState(() => form.maxAutoTurns = value),
          ),
        ],
      ),
      const SizedBox(height: 16),
      FilledButton(
        onPressed: _busy || form.workspaces.isEmpty
            ? null
            : () async {
                if (await _run('designate', scope: form.scope()) && mounted) {
                  setState(() => _form = null);
                }
              },
        child: Text(s.projectAgentDesignate),
      ),
      TextButton(
        onPressed: () => setState(() => _form = null),
        child: Text(s.cancel),
      ),
    ];
  }

  List<Widget> _lead(BuildContext context, ProjectAgent lead) {
    final s = context.strings;
    final decided = [
      if (lead.scope.approvals.contains('file-change'))
        s.projectAgentApproveFiles,
      if (lead.scope.approvals.contains('command'))
        s.projectAgentApproveCommands,
      if (lead.scope.answers) s.projectAgentAnswers,
    ];
    final paused = switch (lead.reason) {
      'restart-confirmation-required' => s.projectAgentPausedRestart,
      'authorization-changed' => s.projectAgentPausedAuthorization,
      'auto-turn-limit' => s.projectAgentPausedLimit,
      'report-undelivered' => s.projectAgentPausedUndelivered,
      _ => s.projectAgentPausedUser,
    };
    // Resuming answers for all the Project Agent then does, as setting it up.
    final mayResume =
        _mayLead && (lead.scope.approvals.isEmpty || _device!.approve);
    final mayPause = _full && _device!.send;
    final mayRelease = _full && _device!.manage;
    return [
      Text(
        [
          s.projectAgentWorkers(lead.workers.length),
          if (lead.pendingReports > 0)
            s.projectAgentPendingReports(lead.pendingReports),
        ].join(' · '),
      ),
      if (decided.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Text(
            s.projectAgentDecided(
              decided.join(
                Localizations.localeOf(context).languageCode == 'en'
                    ? ', '
                    : '、',
              ),
            ),
          ),
        ),
      if (lead.paused)
        Padding(padding: const EdgeInsets.only(top: 8), child: Text(paused)),
      const SizedBox(height: 16),
      if (lead.workers.isEmpty)
        Text(s.projectAgentNone)
      else
        AppGroup(
          children: [
            for (final worker in lead.workers)
              SettingsRow(
                label: worker.name,
                value: _workerStatus(s, worker.status),
                subtitle: [
                  ?worker.title,
                  if (worker.lastReportAt case final at?)
                    displayTime(context, at.toIso8601String()),
                ].join(' · '),
                chevron: true,
                // In place of this conversation and its page: one
                // conversation is on screen at a time and owns the stream.
                onTap: () => context.pushReplacement(
                  '/conversation/${Uri.encodeComponent(worker.sessionId)}',
                ),
              ),
          ],
        ),
      const SizedBox(height: 16),
      if (lead.paused ? mayResume : mayPause)
        OutlinedButton(
          onPressed: _busy
              ? null
              : () => _run(lead.paused ? 'resume' : 'pause'),
          child: Text(lead.paused ? s.projectAgentResume : s.projectAgentPause),
        ),
      if (mayRelease)
        TextButton(
          onPressed: _busy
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
          child: Text(s.projectAgentRelease),
        ),
    ];
  }

  String _workerStatus(AppLocalizations s, String status) => switch (status) {
    'running' || 'starting' => s.running,
    'idle' => s.idle,
    'awaiting-approval' => s.awaitingApproval,
    'waiting-input' => s.awaitingAnswer,
    _ => s.unknown,
  };
}

/// The setup form: what a new Project Agent may use and decide.
class _Form {
  _Form(this.workspaces);
  final Set<String> workspaces;
  bool autoReview = false, files = false, commands = false, answers = false;
  int maxLanes = 4, maxAutoTurns = 25;

  Map<String, Object?> scope() => {
    'workspaceIds': workspaces.toList(),
    'policies': [
      'workspace-write-on-request',
      if (autoReview) 'workspace-write-auto-review',
    ],
    'maxLanes': maxLanes,
    'maxAutoTurns': maxAutoTurns,
    'approvals': [if (files) 'file-change', if (commands) 'command'],
    'answers': answers,
  };
}

/// A whole number from 1 to [max], one step at a time.
class _Stepper extends StatelessWidget {
  const _Stepper({
    required this.label,
    required this.value,
    required this.max,
    required this.onChanged,
  });
  final String label;
  final int value, max;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) => SettingsRow(
    label: label,
    trailing: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        IconButton(
          tooltip: '−',
          onPressed: value > 1 ? () => onChanged(value - 1) : null,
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
