import 'dart:async';
import 'dart:convert';
import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import '../core/strings.dart';
import '../ui/activity_indicator.dart';
import '../ui/agent_identity.dart';
import '../ui/app_theme.dart';
import '../ui/group.dart';
import '../ui/status_tag.dart';
import '../ui/chrome.dart';
import '../ui/common.dart';
import '../ui/page_refresh.dart';
import '../ui/form_fields.dart';
import '../ui/inspector_header.dart';
import '../ui/pickers.dart';
import '../ui/settings_row.dart';
import '../ui/sheets.dart';
import '../ui/tokens.dart';
import 'advanced_strings.dart';
import 'policy_labels.dart';
import 'conversation_controller.dart';
import 'conversation_status.dart';
import 'conversation_controls.dart';

/// The two shortcuts in the expanded composer. The menu opens the full sheet.
enum SessionSettingsPanel { approval, model }

/// Opens with the settings read last for this session, when there are any,
/// and reads them again behind the open sheet. Only a first visit waits.
Future<void> showSessionSettings(
  BuildContext context,
  ConversationController c, {
  bool preserveEditorFocus = false,
  SessionSettingsPanel? panel,
}) async {
  final cached = c.host.cachedSessionSettings(c.session.id);
  final settings = cached?.sessionId == c.session.id
      ? cached
      : await perform(
          context,
          () => c.client.sessionSettings(c.session.id, agent: c.session.agent),
        );
  if (!context.mounted ||
      !c.valid ||
      settings == null ||
      settings.sessionId != c.session.id) {
    return;
  }
  c.host.rememberSessionSettings(settings);
  final s = context.strings;
  await showAppSheet<void>(
    context,
    title: switch (panel) {
      SessionSettingsPanel.approval => s.approvalSheetTitle,
      SessionSettingsPanel.model => s.advancedEffortTitle,
      null => s.settings,
    },
    preserveEditorFocus: preserveEditorFocus,
    builder: (context) {
      final sheet = _SettingsSheet(
        controller: c,
        initial: settings,
        panel: panel,
        // Claude Code reports its current models only when asked, as on the desktop.
        refresh: cached != null || c.session.agent == 'claude-code',
      );
      return panel == null
          ? sheet
          : ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.sizeOf(context).height * .5,
              ),
              child: sheet,
            );
    },
  );
  if (c.valid && (c.session.agent != 'claude-code' || !c.stagesModelChoice)) {
    await c.refreshSettings();
  }
}

/// Every control is evaluated again immediately before dispatch. Forms may
/// follow a new settings read, which carries its own revision.
bool advancedActionAvailable(
  ConversationController controller,
  String action, {
  int? readRevision,
}) {
  if (!controller.canControl ||
      controller.host.access?.experimentalEnabled != true ||
      controller.capabilities?.sessionId != controller.session.id ||
      controller.capabilities?.allows(action) != true ||
      (readRevision != null && readRevision != controller.live?.revision)) {
    return false;
  }
  final device = controller.host.access?.device;
  final permission = {'rename', 'archive', 'unarchive'}.contains(action)
      ? device?.organize
      : {'resume', 'fork'}.contains(action)
      ? device?.manage == true && (action != 'fork' || device?.organize == true)
      : action == 'settings'
      ? device?.settings
      : action == 'inspect'
      ? (controller.session.agent == 'claude-code'
            ? device?.manage
            : device?.send)
      : device?.advancedControl;
  if (permission != true &&
      !(action == 'queue-delete' &&
          controller.session.agent == 'codex' &&
          device?.send == true &&
          controller.client.connection.isLan)) {
    return false;
  }
  final needsQueueSend =
      action == 'queue-steer' ||
      const {'queue-add', 'queue-update', 'queue-resume'}.contains(action) &&
          const {
            'devin-print',
            'acp-managed',
            'antigravity-acp-managed',
          }.contains(controller.capabilities?.executionMode);
  if (needsQueueSend && device?.send != true) return false;
  if (action.startsWith('goal-') && device?.accessMode != 'full') return false;
  if (controller.live?.activity == 'compacting' &&
      ({
            'steer',
            'settings',
            'resume',
            'queue-start',
            'queue-resume',
          }.contains(action) ||
          action.startsWith('goal-'))) {
    return false;
  }
  // DeepSeek Harness says per setting what a running turn allows: its
  // permission preset changes at once, its model waits for the turn to end.
  if (action == 'settings' &&
      controller.live?.status != 'idle' &&
      controller.session.agent != 'deepseek-harness') {
    return false;
  }
  if (action == 'steer' && controller.live?.turnId == null) return false;
  if (controller.session.agent == 'codex' &&
      {'queue-pause', 'queue-resume'}.contains(action)) {
    return false;
  }
  return true;
}

/// Opens the goal sheet with the goal read now.
Future<void> showGoalSheet(
  BuildContext context,
  ConversationController c,
) async {
  final goal = await perform(
    context,
    () => c.client.sessionGoals(c.session.id, agent: c.session.agent),
  );
  if (!context.mounted || !c.valid || goal == null) return;
  await showAppSheet<void>(
    context,
    title: context.strings.goals,
    builder: (_) => _GoalSheet(controller: c, initial: goal),
  );
}

/// The conversation's execution mode, capabilities and receipt verification.
class AdvancedScreen extends StatefulWidget {
  const AdvancedScreen({
    super.key,
    required this.controller,
    this.controls,
    this.usage,
  });
  final ConversationController controller;

  /// The conversation page's controls; the page creates its own without.
  final ConversationControls? controls;
  final ContextUsageWatch? usage;
  @override
  State<AdvancedScreen> createState() => _AdvancedScreenState();
}

class _AdvancedScreenState extends State<AdvancedScreen> {
  ConversationController get c => widget.controller;
  late final ConversationControls controls =
      widget.controls ?? ConversationControls(c);

  @override
  void initState() {
    super.initState();
    unawaited(controls.load());
  }

  @override
  void dispose() {
    if (widget.controls == null) controls.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controls,
    builder: (context, _) {
      final s = context.strings, colors = AppColors.of(context);
      final capabilities = c.capabilities;
      final usage = widget.usage;
      usage?.observe(c);
      final usageStatus = usage?.status(c);
      final unavailable = {
        for (final entry
            in capabilities?.features.entries ??
                <MapEntry<String, FeatureAvailability>>[])
          if (!entry.value.available &&
              !const {'adopt', 'release', 'resume'}.contains(entry.key) &&
              (!controls.terminalClaude ||
                  !const {
                    'adopt-terminal',
                    'handover-terminal',
                    'open-model-picker',
                  }.contains(entry.key)))
            s.featureName(entry.key),
      };

      return Scaffold(
        appBar:
            InspectorHeaderScope.maybeBuild(context) ??
            appNavigationBar(
              context,
              title: s.details,
              subtitle: c.valid
                  ? [
                      if (c.title.trim().isNotEmpty) c.title.trim(),
                      agentName(c.session.agent),
                    ].join(' · ')
                  : null,
            ),
        body: !c.valid
            ? const HostChangedState()
            : !controls.supported || !c.client.supportsControl
            ? EmptyState(icon: Icons.visibility_outlined, message: s.readOnly)
            : PageRefresh(
                onRefresh: controls.load,
                initialLoading: controls.loading && capabilities == null,
                loadingPadding: const EdgeInsets.only(bottom: 10),
                builder: (context, loading) => ListView(
                  physics: const AlwaysScrollableScrollPhysics(),
                  padding: const EdgeInsets.fromLTRB(
                    AppSpace.gutter,
                    8,
                    AppSpace.gutter,
                    40,
                  ),
                  children: [
                    loading,
                    if (controls.error != null)
                      ErrorNotice(controls.error!, retry: controls.load),
                    if (c.error != null) ErrorNotice(c.error!),
                    if (c.pending.isNotEmpty) ...[
                      OutcomeBanner(
                        key: const ValueKey('pending-reconcile'),
                        message: c.reconciling
                            ? s.statusChecking
                            : s.outcomeUnconfirmed,
                      ),
                      const SizedBox(height: AppSpace.section),
                    ],
                    const SizedBox(height: AppSpace.section),
                    AppGroup(
                      header: s.advancedDiagnostics,
                      separatorIndent: SettingsRow.textInset,
                      children: [
                        SettingsRow(
                          icon: Icons.memory,
                          label: s.executionModeLabel,
                          subtitle: s.advancedStatus(
                            capabilities?.status ?? 'unknown',
                          ),
                          value: capabilities == null
                              ? '—'
                              : s.executionModeName(capabilities.executionMode),
                        ),
                        if (usage != null &&
                            (usage.percent != null ||
                                usageStatus == 'compacting'))
                          SettingsRow(
                            key: const ValueKey('details-context'),
                            icon: Icons.data_usage,
                            label: s.contextUsage,
                            value: usageStatus == 'compacting'
                                ? s.compacting
                                : '${usage.percent!.round()}%',
                            disabled: !ContextUsageWatch.authorized(c),
                            onTap: ContextUsageWatch.authorized(c)
                                ? () => showContextUsage(context, c, usage)
                                : null,
                          ),
                        if (controls.terminalHandoverReady)
                          SettingsRow(
                            key: const ValueKey('terminal-handover'),
                            icon: Icons.swap_horiz,
                            label: s.terminalHandover,
                            chevron: false,
                            onTap: () => controls.handoverTerminal(context),
                          ),
                        if (unavailable.isNotEmpty)
                          _UnavailableActions(entries: unavailable),
                      ],
                    ),
                    if (controls.has('inspect')) ...[
                      const SizedBox(height: AppSpace.section),
                      Align(
                        alignment: AlignmentDirectional.centerEnd,
                        child: LiquidGlassButton(
                          key: const ValueKey('inspect'),
                          id: 'inspect',
                          icon: Icons.refresh,
                          sfSymbol: 'arrow.clockwise',
                          label: s.inspect,
                          onPressed: controls.allowed('inspect')
                              ? () => controls.run(context, 'inspect')
                              : null,
                        ),
                      ),
                      if (controls.inspection != null)
                        Container(
                          margin: const EdgeInsets.only(top: 8),
                          padding: const EdgeInsets.all(16),
                          decoration: BoxDecoration(
                            color: colors.surface,
                            borderRadius: BorderRadius.circular(AppRadius.lg),
                          ),
                          child: SelectableText(
                            const JsonEncoder.withIndent(
                              '  ',
                            ).convert(controls.inspection),
                            key: const ValueKey('inspection'),
                            style: appMono.copyWith(
                              fontSize: 13,
                              height: 1.45,
                              color: colors.textPrimary,
                            ),
                          ),
                        ),
                    ],
                  ],
                ),
              ),
      );
    },
  );
}

/// The host's unavailable actions, collapsed under their count.
class _UnavailableActions extends StatefulWidget {
  const _UnavailableActions({required this.entries});
  final Set<String> entries;

  @override
  State<_UnavailableActions> createState() => _UnavailableActionsState();
}

class _UnavailableActionsState extends State<_UnavailableActions> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final s = context.strings, colors = AppColors.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          expanded: _open,
          child: SettingsRow(
            key: const ValueKey('unavailable-actions'),
            icon: Icons.block,
            label: s.unavailableActions,
            value: '${widget.entries.length}',
            chevron: false,
            trailing: Icon(
              _open ? Icons.expand_less : Icons.expand_more,
              size: AppIconSize.small,
              color: colors.textTertiary,
            ),
            onTap: () => setState(() => _open = !_open),
          ),
        ),
        if (_open)
          Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(
              SettingsRow.textInset,
              0,
              14,
              12,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final entry in widget.entries)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    child: Semantics(
                      enabled: false,
                      child: Text(
                        entry,
                        style: AppText.rowTitle.copyWith(
                          color: colors.textSecondary,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
      ],
    );
  }
}

/// A draft sends only writable fields the user actually changed. Claude's
/// empty effort means inherit (null); Codex has no equivalent wire operation.
class AdvancedSettingsDraft {
  AdvancedSettingsDraft(
    this.settings, {
    required this.claude,
    this.devin = false,
    this.antigravity = false,
  }) {
    final selected = settings.selected;
    final current = settings.current;
    model = selected?.modelId ?? current.modelId ?? '';
    model =
        settings.options.models
            .where((v) => v.id == model || v.resolvedModel == model)
            .firstOrNull
            ?.id ??
        model;
    effort = claude && selected?.json.containsKey('effort') == true
        ? selected?.effort ?? ''
        : selected?.effort ?? current.effort ?? '';
    mode = selected?.mode ?? current.mode ?? '';
    policy = selected?.policyId ?? current.policyId ?? '';
    tier = selected?.serviceTierId ?? current.serviceTierId ?? '';
    permission = selected?.permissionMode ?? current.permissionMode ?? '';
  }
  final SessionSettings settings;
  final bool claude;
  static const claudePermissions = ['default', 'plan', 'acceptEdits', 'auto'];
  // Devin's settings are a model and one of its own permission modes.
  final bool devin;
  static const devinPermissions = [
    'accept-edits',
    'auto',
    'smart',
    'dangerous',
  ];
  // Antigravity's settings are a model, a thought level and one of its modes.
  final bool antigravity;
  static const antigravityPermissions = [
    'default',
    'accept-edits',
    'auto',
    'plan',
  ];
  late String model, effort, mode, policy, tier, permission;
  final edited = <String>{};
  bool writable(String key) => settings.writable[key]?.available == true;
  ModelOption? get modelOption =>
      settings.options.models.where((v) => v.id == model).firstOrNull;
  void setModel(String value) {
    model = value;
    edited.add('model');
    if (modelOption?.efforts.contains(effort) != true) {
      effort = modelOption?.defaultEffort ?? '';
      edited.add('effort');
    }
    if (tier.isNotEmpty && modelOption?.serviceTierIds.contains(tier) != true) {
      tier = '';
      edited.add('serviceTier');
    }
  }

  bool _claudePermissionSelectable(String id) {
    if (!claudePermissions.contains(id)) return false;
    final reported = settings.options.permissionModes
        .where((v) => v.id == id)
        .firstOrNull;
    if (id == 'auto') return reported != null && reported.available;
    return reported == null || reported.available;
  }

  /// Uses the latest host values and keeps edits for fields still in the draft.
  AdvancedSettingsDraft follow(
    SessionSettings next, {
    Set<String> submitted = const {},
  }) {
    final updated = AdvancedSettingsDraft(
      next,
      claude: claude,
      devin: devin,
      antigravity: antigravity,
    );
    updated.edited.addAll(edited.difference(submitted));
    if (updated.edited.contains('model')) updated.model = model;
    if (updated.edited.contains('effort')) updated.effort = effort;
    if (updated.edited.contains('mode')) updated.mode = mode;
    if (updated.edited.contains('policy')) updated.policy = policy;
    if (updated.edited.contains('serviceTier')) updated.tier = tier;
    if (updated.edited.contains('permissionMode')) {
      updated.permission = permission;
    }
    return updated;
  }

  bool _offered(List<NamedOption> options, String id) =>
      id.isNotEmpty &&
      options.any((option) => option.id == id && option.available);

  JsonMap parameters({bool clearUnsetSpeed = false}) => {
    if (edited.contains('model') &&
        writable('model') &&
        _offered(settings.options.models, model))
      'model': model,
    if (edited.contains('effort') &&
        writable('effort') &&
        (claude && effort.isEmpty ||
            modelOption?.available == true &&
                modelOption!.efforts.contains(effort)))
      'effort': effort.isEmpty ? null : effort,
    if (!claude &&
        !devin &&
        !antigravity &&
        edited.contains('mode') &&
        writable('mode') &&
        _offered(settings.options.collaborationModes, mode))
      'mode': mode,
    if (!claude &&
        !devin &&
        !antigravity &&
        edited.contains('policy') &&
        writable('policy') &&
        _offered(settings.options.policies, policy))
      'policyId': policy,
    if (!claude &&
        !devin &&
        !antigravity &&
        edited.contains('serviceTier') &&
        writable('serviceTier') &&
        (clearUnsetSpeed && tier.isEmpty ||
            _offered(settings.options.serviceTiers, tier) &&
                (modelOption?.serviceTierIds.isNotEmpty != true ||
                    modelOption!.serviceTierIds.contains(tier))))
      'serviceTierId': tier.isEmpty ? null : tier,
    if (edited.contains('permissionMode') &&
        writable('permissionMode') &&
        (claude && _claudePermissionSelectable(permission) ||
            (devin && devinPermissions.contains(permission) ||
                    antigravity &&
                        antigravityPermissions.contains(permission)) &&
                _offered(settings.options.permissionModes, permission)))
      'permissionMode': permission,
  };
}

class _SettingsSheet extends StatefulWidget {
  const _SettingsSheet({
    required this.controller,
    required this.initial,
    this.refresh = false,
    this.panel,
  });
  final ConversationController controller;
  final SessionSettings initial;
  final SessionSettingsPanel? panel;

  /// Reads the settings again once the sheet shows [initial].
  final bool refresh;
  @override
  State<_SettingsSheet> createState() => _SettingsSheetState();
}

class _SettingsSheetState extends State<_SettingsSheet> {
  ConversationController get c => widget.controller;
  late AdvancedSettingsDraft draft = AdvancedSettingsDraft(
    widget.initial,
    claude: c.session.agent == 'claude-code',
    devin: c.session.agent == 'devin',
    antigravity: c.session.agent == 'antigravity',
  );
  bool loading = false;
  bool _showBusy = false;
  Timer? _busyTimer;
  SessionSettings? _followedSettings;
  Object? error;

  @override
  void initState() {
    super.initState();
    c.addListener(_followSettings);
    _followSettings();
    if (widget.refresh) _refresh();
  }

  @override
  void dispose() {
    _busyTimer?.cancel();
    c.removeListener(_followSettings);
    super.dispose();
  }

  void _followSettings() {
    if (!mounted) return;
    final next = c.session.agent == 'claude-code'
        ? c.composerModelSettings
        : c.settings;
    if (c.valid &&
        next != null &&
        next.sessionId == c.session.id &&
        next.revision >= (c.live?.revision ?? 0) &&
        !identical(next, _followedSettings)) {
      _followedSettings = next;
      if (!identical(next, draft.settings)) {
        setState(() => draft = draft.follow(next));
      }
    }
    if (c.valid &&
        !loading &&
        draft.settings.revision < (c.live?.revision ?? 0)) {
      c.calibrateSettingsForForm();
    }
    _syncBusy();
  }

  void _syncBusy() {
    final active = loading || c.acting;
    if (!active) {
      _busyTimer?.cancel();
      _busyTimer = null;
      if (_showBusy && mounted) setState(() => _showBusy = false);
      return;
    }
    if (_showBusy || _busyTimer != null) return;
    _busyTimer = Timer(const Duration(milliseconds: 300), () {
      _busyTimer = null;
      if (mounted && (loading || c.acting)) setState(() => _showBusy = true);
    });
  }

  /// Refreshes cached settings on opening. Claude can prepare its model list.
  Future<void> _refresh() async {
    loading = true;
    _syncBusy();
    final previous = c.settings;
    try {
      final next = await _readFresh();
      if (!mounted ||
          !c.valid ||
          next.sessionId != c.session.id ||
          next.revision != c.live?.revision ||
          !identical(c.settings, previous)) {
        return;
      }
      c.host.rememberSessionSettings(next);
      setState(() => draft = draft.follow(next));
    } catch (_) {
      // Keep the last read while the controller follows the session.
    } finally {
      if (mounted) {
        setState(() => loading = false);
        _followSettings();
      }
    }
  }

  Future<SessionSettings> _readFresh() async {
    final revision = c.live?.revision;
    if (draft.claude &&
        revision != null &&
        c.live?.executionMode == 'claude-managed' &&
        c.capabilities?.allows('settings') == true) {
      try {
        return await c.client.prepareSessionSettings(
          c.session.id,
          expectedRevision: revision,
        );
      } catch (_) {
        // Busy, changed or not allowed here: the saved options still show.
      }
    }
    return c.client.sessionSettings(c.session.id, agent: c.session.agent);
  }

  Future<void> _save({
    bool restore = false,
    bool closeOnSuccess = false,
  }) async {
    final settings = draft.settings;
    if (!advancedActionAvailable(
      c,
      'settings',
      readRevision: settings.revision,
    )) {
      return;
    }
    final params = restore
        ? <String, Object?>{'restoreDefaults': true}
        : _parameters();
    if (params.isEmpty || restore && !draft.writable('restoreDefaults')) return;
    final submitted = restore
        ? draft.edited.toSet()
        : {
            for (final key in params.keys)
              switch (key) {
                'policyId' => 'policy',
                'serviceTierId' => 'serviceTier',
                _ => key,
              },
          };
    var unknown = false;
    if (mounted) setState(() => error = null);
    final result = await perform(
      context,
      () => c.run((ctx) {
        if (ctx.expectedRevision != settings.revision) {
          throw const ApiException(
            'stale_revision',
            controlOutcome: 'not-dispatched',
          );
        }
        return c.client.sessionAction(
          'settings',
          ctx,
          agent: c.session.agent,
          parameters: params,
        );
      }),
      onError: (e, _) {
        unknown = e is ApiException && e.outcomeUnknown;
        if (mounted) setState(() => error = e);
      },
    );
    if (!mounted || !c.valid || result == null && !unknown) return;
    setState(() {
      draft = draft.follow(draft.settings, submitted: submitted);
      loading = result != null;
    });
    if (result != null) {
      _syncBusy();
      try {
        await c.refreshSettings();
      } finally {
        if (mounted) {
          setState(() => loading = false);
          _followSettings();
        }
      }
    }
    if (closeOnSuccess &&
        result?.accepted == true &&
        mounted &&
        ModalRoute.of(context)?.isCurrent == true) {
      Navigator.of(context).pop();
    }
  }

  bool get _editable =>
      !loading &&
      advancedActionAvailable(
        c,
        'settings',
        readRevision: draft.settings.revision,
      );

  bool _editableField(String field) =>
      _editable ||
      !loading &&
          !c.acting &&
          c.session.agent == 'claude-code' &&
          (field == 'model' || field == 'effort') &&
          c.stagesModelChoice &&
          draft.settings.revision >= (c.live?.revision ?? 0);

  Map<String, String> _choices(
    List<NamedOption> options,
    String value, {
    bool allowDefault = false,
    String? defaultLabel,
    String Function(String id)? name,
  }) {
    final s = context.strings;
    final choices = {
      for (final option in options)
        option.id: name?.call(option.id) ?? option.name,
    };
    if (allowDefault) choices[''] = defaultLabel ?? s.inherit;
    if (!choices.containsKey(value)) {
      choices[value] = value.isEmpty ? s.unknown : name?.call(value) ?? value;
    }
    return choices;
  }

  bool get _usesPermissionMode =>
      draft.claude || draft.devin || draft.antigravity;

  String get _approvalField =>
      _usesPermissionMode ? 'permissionMode' : 'policy';

  List<NamedOption> _approvalOptions() {
    final options = draft.settings.options;
    final s = context.strings;
    final locale = Localizations.localeOf(context);
    if (_usesPermissionMode) {
      return [
        for (final option in options.permissionModes)
          if (switch (c.session.agent) {
            'claude-code' => AdvancedSettingsDraft.claudePermissions.contains(
              option.id,
            ),
            'devin' => AdvancedSettingsDraft.devinPermissions.contains(
              option.id,
            ),
            _ => AdvancedSettingsDraft.antigravityPermissions.contains(
              option.id,
            ),
          })
            NamedOption.fromJson({
              ...option.json,
              'name': switch (c.session.agent) {
                'claude-code' =>
                  claudePermissionLabel(option.id, locale) ?? option.name,
                'devin' => s.devinPermissionName(option.id),
                _ => s.antigravityPermissionName(option.id),
              },
            }),
      ];
    }
    final policies = localizedPolicies(options.policies, locale);
    if (c.session.agent != 'codex') return policies;
    // The host projects the three Codex presets. Use their native menu order
    // while leaving future registered presets in the order reported by the host.
    const ordered = [
      'workspace-write-on-request',
      'workspace-write-auto-review',
      'full-access-on-request',
    ];
    return [
      for (final id in ordered)
        for (final option in policies)
          if (option.id == id) option,
      ...policies.where((option) => !ordered.contains(option.id)),
    ];
  }

  bool _riskyApproval(String id) =>
      const {
        'full-access-on-request',
        'danger-full-access',
        'dangerous',
      }.contains(id) ||
      draft.claude && isClaudeRiskyPermissionMode(id) ||
      draft.antigravity && id == 'auto';

  Widget _approvalPicker() {
    final options = _approvalOptions();
    final current = _usesPermissionMode ? draft.permission : draft.policy;
    return _select(
      _approvalField,
      context.strings.permission,
      current,
      options,
      (value) {
        if (_usesPermissionMode) {
          draft.permission = value;
        } else {
          draft.policy = value;
        }
      },
      riskyChoices: {
        for (final id in [...options.map((option) => option.id), current])
          if (_riskyApproval(id)) id,
      },
    );
  }

  bool _approvalOptionEnabled(NamedOption option) =>
      option.available &&
      (!draft.devin ||
          !{'smart', 'dangerous'}.contains(option.id) ||
          c.host.access?.device?.accessMode == 'full');

  Widget _approvalPanel(List<Widget> notices) {
    final s = context.strings;
    final settings = draft.settings;
    final selected = settings.selected;
    final current = _usesPermissionMode
        ? selected?.permissionMode ?? settings.current.permissionMode
        : selected?.policyId ?? settings.current.policyId;
    final available =
        settings.available && _editable && draft.writable(_approvalField);
    final options = _approvalOptions();

    return AppSheetPage(
      key: const ValueKey('composer-approval-sheet'),
      title: s.approvalSheetTitle,
      footer: const SizedBox.shrink(),
      children: [
        ...notices,
        if (settings.available && options.isEmpty) Text(s.unsupported),
        if (options.isNotEmpty)
          AppGroup(
            children: [
              for (final option in options)
                _ApprovalChoice(
                  key: ValueKey('composer-approval:${option.id}'),
                  option: option,
                  selected: option.id == current,
                  risky: _riskyApproval(option.id),
                  onTap: available && _approvalOptionEnabled(option)
                      ? () async {
                          if (!_editable ||
                              !draft.writable(_approvalField) ||
                              !_approvalOptionEnabled(option)) {
                            return;
                          }
                          if (option.id == current) {
                            Navigator.of(context).pop();
                            return;
                          }
                          setState(() {
                            draft.edited.add(_approvalField);
                            if (_usesPermissionMode) {
                              draft.permission = option.id;
                            } else {
                              draft.policy = option.id;
                            }
                          });
                          await _save(closeOnSuccess: true);
                        }
                      : null,
                ),
            ],
          ),
      ],
    );
  }

  bool get _canClearSpeed =>
      widget.panel == SessionSettingsPanel.model &&
      c.session.agent == 'codex' &&
      c.live?.executionMode == 'codex-managed';

  JsonMap _parameters() => draft.parameters(clearUnsetSpeed: _canClearSpeed);

  List<NamedOption> _speedOptions() {
    if (c.session.agent != 'codex') return const [];
    final model = draft.modelOption;
    final s = context.strings;
    final options = [
      for (final option in draft.settings.options.serviceTiers)
        if (model?.serviceTierIds.contains(option.id) == true)
          NamedOption.fromJson({
            ...option.json,
            'name': s.speedLabel(option.id, fallback: option.name),
          }),
    ];
    // Managed Codex uses a null service tier for standard speed. Some models
    // only advertise their faster tiers, so allow switching back via null.
    if (_canClearSpeed &&
        options.isNotEmpty &&
        !options.any((option) => {'default', 'standard'}.contains(option.id))) {
      return [
        NamedOption.fromJson({'id': '', 'name': s.speedStandard}),
        ...options,
      ];
    }
    return options;
  }

  /// A field the person picks from a menu, when the computer lets it change.
  Widget _select(
    String field,
    String label,
    String value,
    List<NamedOption> options,
    ValueChanged<String> change, {
    bool allowDefault = false,
    String Function(String id)? name,
    Set<String> disabledChoices = const {},
    Set<String> riskyChoices = const {},
  }) => AppPickerRow<String>(
    key: ValueKey('$field:${draft.settings.revision}:$value'),
    label: label,
    wrapValue: draft.claude && field == 'effort',
    value: value,
    choices: _choices(
      options,
      value,
      allowDefault: allowDefault,
      defaultLabel: field == 'effort' ? context.strings.effortDefault : null,
      name: name,
    ),
    disabledChoices: {
      ...disabledChoices,
      for (final option in options)
        if (!option.available) option.id,
    },
    riskyChoices: riskyChoices,
    onChanged: _editableField(field) && draft.writable(field)
        ? (value) {
            setState(() {
              draft.edited.add(field);
              change(value);
            });
            _stageModelFields(field);
          }
        : null,
  );

  void _stageModelFields(String field) {
    if (c.session.agent != 'claude-code' ||
        !{'model', 'effort'}.contains(field) ||
        !c.stagesModelChoice) {
      return;
    }
    final fields = draft.parameters();
    final selection = <String, Object?>{
      for (final key in ['model', 'effort'])
        if (fields.containsKey(key)) key: fields[key],
    };
    if (selection.isEmpty) return;
    draft.edited.removeAll(selection.keys);
    c.stageModelChoice(selection);
  }

  /// The reasoning effort: a segmented control for a few levels, otherwise
  /// a menu like the other fields.
  Widget _effort() {
    final s = context.strings;
    final efforts = [
      for (final v in draft.modelOption?.efforts ?? <String>[])
        NamedOption.fromJson({'id': v}),
    ];
    void change(String value) {
      setState(() {
        draft.edited.add('effort');
        draft.effort = value;
      });
      _stageModelFields('effort');
    }

    final choices = _choices(
      efforts,
      draft.effort,
      allowDefault: draft.claude,
      defaultLabel: s.effortDefault,
      name: s.effortLabel,
    );
    final enabled = _editableField('effort') && draft.writable('effort');
    Widget menu() => _select(
      'effort',
      s.effort,
      draft.effort,
      efforts,
      (v) => draft.effort = v,
      allowDefault: draft.claude,
      name: s.effortLabel,
    );
    if (choices.length > 4 || choices.length < 2) return menu();
    return LayoutBuilder(
      builder: (context, constraints) {
        // Native segments divide the available width equally. Reserve margins
        // and label insets before measuring with the user's text scale.
        final width = (constraints.maxWidth - 32) / choices.length - 24;
        final labels = TextPainter(
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
          maxLines: 1,
        );
        final fits = choices.values.every((label) {
          labels.text = TextSpan(
            text: label,
            style: const TextStyle(fontSize: 16),
          );
          labels.layout();
          return labels.width <= width;
        });
        labels.dispose();
        if (!fits) return menu();
        return Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                s.effort,
                style: AppText.rowTitle.copyWith(
                  color: AppColors.of(
                    context,
                  ).textPrimary.withValues(alpha: enabled ? 1 : .48),
                ),
              ),
              const SizedBox(height: 10),
              LiquidGlassSegmentedControl<String>(
                key: ValueKey('effort:${draft.settings.revision}'),
                segments: [
                  for (final entry in choices.entries)
                    LiquidGlassSegment(value: entry.key, label: entry.value),
                ],
                selected: draft.effort,
                onChanged: enabled ? change : null,
              ),
            ],
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: c,
    builder: (context, _) {
      final s = context.strings,
          colors = AppColors.of(context),
          settings = draft.settings,
          options = settings.options;
      final stale = settings.revision < (c.live?.revision ?? 0);
      final canSave =
          !loading &&
          settings.available &&
          advancedActionAvailable(
            c,
            'settings',
            readRevision: settings.revision,
          );
      final title = c.title.isEmpty ? s.sessions : c.title;
      Widget notice(String text, {StatusTone tone = StatusTone.neutral}) {
        final status = colors.status(tone);
        return Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: status.soft,
              borderRadius: BorderRadius.circular(AppRadius.md),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              child: Row(
                children: [
                  StatusMark(tone, size: 7, spinning: false),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      text,
                      style: AppText.rowSubtitle.copyWith(color: status.text),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      }

      if (!c.valid) {
        return AppSheetPage(
          title: s.sessionSettings,
          actions: [
            LiquidGlassAction(
              id: 'settings-done',
              label: s.done,
              onPressed: () => Navigator.of(context).pop(),
            ),
          ],
          children: [Text(s.hostChanged)],
        );
      }
      final notices = [
        if (_showBusy)
          const Padding(
            padding: EdgeInsets.only(bottom: 10),
            child: Center(child: AppActivityIndicator(size: 28)),
          ),
        if (error ?? c.modelSettingsError case final modelError?)
          ErrorNotice(modelError),
        if (!settings.available) notice(s.unsupported),
        // Settings shown from the last visit are replaced by the read in flight.
        if (stale && !loading) notice(s.staleDraft, tone: StatusTone.verify),
        if (settings.applicationStatus == 'unknown')
          notice(s.settingsUnknown, tone: StatusTone.verify),
      ];
      if (widget.panel == SessionSettingsPanel.approval) {
        return _approvalPanel(notices);
      }

      final quick = widget.panel == SessionSettingsPanel.model;
      final speedOptions = _speedOptions();
      final speedSelection =
          draft.tier.isNotEmpty ||
              speedOptions.any((option) => option.id.isEmpty)
          ? draft.tier
          : speedOptions
                    .where(
                      (option) => {'standard', 'default'}.contains(option.id),
                    )
                    .firstOrNull
                    ?.id ??
                '';
      final hasEdits = _parameters().isNotEmpty;
      final canClose =
          ((quick ||
              draft.claude && c.live?.executionMode == 'claude-managed') &&
          !hasEdits);

      return AppSheetPage(
        key: quick ? const ValueKey('composer-model-sheet') : null,
        title: quick ? s.advancedEffortTitle : s.sessionSettings,
        actions: [
          if (!quick && draft.writable('restoreDefaults'))
            LiquidGlassAction(
              id: 'settings-restore',
              label: s.restoreDefaults,
              onPressed: canSave ? () => _save(restore: true) : null,
            ),
          if (canClose)
            LiquidGlassAction(
              id: 'settings-done',
              label: s.done,
              onPressed: () => Navigator.of(context).pop(),
            )
          else
            LiquidGlassAction(
              id: 'settings-save',
              label: s.save,
              onPressed: canSave && hasEdits ? _save : null,
            ),
        ],
        children: [
          if (!quick) ...[
            Text(
              '$title · ${agentName(c.session.agent)}',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: AppText.rowSubtitle.copyWith(color: colors.textSecondary),
            ),
            const SizedBox(height: 14),
          ],
          ...notices,
          AppGroup(
            children: [
              _select(
                'model',
                s.model,
                draft.model,
                options.models,
                draft.setModel,
                allowDefault: !quick,
              ),
              // A model that offers no reasoning effort has nothing to choose.
              if ((!quick || !draft.devin) &&
                  (draft.modelOption?.efforts.isNotEmpty ?? !quick))
                _effort(),
              if (quick && speedOptions.isNotEmpty)
                _select(
                  'serviceTier',
                  s.composerSpeed,
                  speedSelection,
                  speedOptions,
                  (v) => draft.tier = v,
                  name: (id) => s.speedLabel(
                    id,
                    fallback: speedOptions
                        .where((v) => v.id == id)
                        .firstOrNull
                        ?.name,
                  ),
                ),
            ],
          ),
          if (!quick &&
              (c.session.agent != 'deepseek-harness' ||
                  options.policies.isNotEmpty)) ...[
            const SizedBox(height: 14),
            AppGroup(
              children: [
                _approvalPicker(),
                if (c.session.agent == 'codex') ...[
                  _select(
                    'mode',
                    s.mode,
                    draft.mode,
                    options.collaborationModes
                        .where((v) => {'default', 'plan'}.contains(v.id))
                        .toList(),
                    (v) => draft.mode = v,
                  ),
                  if (speedOptions.isNotEmpty)
                    _select(
                      'serviceTier',
                      s.serviceTier,
                      draft.tier,
                      speedOptions,
                      (v) => draft.tier = v,
                      allowDefault: true,
                    ),
                ],
              ],
            ),
          ],
          const SizedBox(height: 8),
        ],
      );
    },
  );
}

class _ApprovalChoice extends StatelessWidget {
  const _ApprovalChoice({
    super.key,
    required this.option,
    required this.selected,
    required this.risky,
    this.onTap,
  });

  final NamedOption option;
  final bool selected;
  final bool risky;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final color = onTap == null && !selected
        ? colors.textTertiary
        : risky
        ? colors.waiting.text
        : colors.textPrimary;
    final icon = switch (option.id) {
      'workspace-write-on-request' => Icons.front_hand_outlined,
      'workspace-write-auto-review' => Icons.verified_user_outlined,
      _ when risky => Icons.gpp_maybe_outlined,
      _ => Icons.shield_outlined,
    };
    return Semantics(
      selected: selected,
      enabled: onTap != null,
      button: true,
      child: Material(
        color: selected && risky ? colors.waiting.soft : colors.surface2,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
            child: Row(
              children: [
                Icon(icon, size: 20, color: color),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    option.name,
                    style: AppText.rowTitle.copyWith(color: color),
                  ),
                ),
                if (selected) ...[
                  const SizedBox(width: 12),
                  ExcludeSemantics(
                    child: Icon(Icons.check, size: 20, color: color),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _GoalSheet extends StatefulWidget {
  const _GoalSheet({required this.controller, required this.initial});
  final ConversationController controller;
  final SessionGoalState initial;
  @override
  State<_GoalSheet> createState() => _GoalSheetState();
}

class _GoalSheetState extends State<_GoalSheet> {
  ConversationController get c => widget.controller;
  late SessionGoalState goal = widget.initial;
  late final objective = TextEditingController(text: goal.goal?.objective);
  late final budget = TextEditingController(
    text: goal.goal?.tokenBudget?.toString(),
  );
  bool loading = false;
  Object? error;
  @override
  void initState() {
    super.initState();
    c.addListener(_follow);
  }

  @override
  void dispose() {
    c.removeListener(_follow);
    objective.dispose();
    budget.dispose();
    super.dispose();
  }

  /// Whether the person changed the form since it was read.
  bool get _edited =>
      objective.text.trim() != (goal.goal?.objective ?? '').trim() ||
      budget.text.trim() != (goal.goal?.tokenBudget?.toString() ?? '');

  /// As on the web and desktop, a form nobody edited follows the conversation
  /// (a goal change sets off several in DeepSeek Harness); an edited one keeps
  /// its draft and says the conversation changed.
  void _follow() {
    if (!mounted || loading || error != null || !c.valid || _edited) return;
    final revision = c.live?.revision;
    if (revision != null && revision != goal.revision) unawaited(_reload());
  }

  Future<void> _reload() async {
    final watched = c.live?.revision;
    setState(() {
      loading = true;
      error = null;
    });
    try {
      final result = await c.client.sessionGoals(
        c.session.id,
        agent: c.session.agent,
      );
      if (mounted && c.valid) {
        setState(() {
          goal = result;
          objective.text = goal.goal?.objective ?? '';
          budget.text = goal.goal?.tokenBudget?.toString() ?? '';
        });
      }
    } catch (e) {
      if (mounted && c.valid) setState(() => error = e);
    } finally {
      if (mounted) setState(() => loading = false);
    }
    // The conversation moved on during the read: follow it once more.
    if (mounted && c.live?.revision != watched) _follow();
  }

  bool enabled(String action) =>
      !loading &&
      goal.available &&
      goal.actions[action]?.available == true &&
      advancedActionAvailable(c, 'goal-$action', readRevision: goal.revision);
  Future<void> _run(String action) async {
    if (!enabled(action)) return;
    final revision = goal.revision;
    if (action == 'clear' &&
        !await confirmAction(
          context,
          context.strings.clear,
          context.strings.clearGoalHint,
          destructive: true,
          confirmLabel: context.strings.clear,
        )) {
      return;
    }
    if (!mounted || !enabled(action) || revision != goal.revision) return;
    if (mounted) setState(() => error = null);
    final result = await perform(
      context,
      () => c.run((ctx) {
        if (ctx.expectedRevision != revision) {
          throw const ApiException(
            'stale_revision',
            controlOutcome: 'not-dispatched',
          );
        }
        return c.client.sessionAction(
          'goal-$action',
          ctx,
          agent: c.session.agent,
          parameters: action == 'set'
              ? {
                  'objective': objective.text.trim(),
                  'intent': goal.goal == null ? 'start' : 'update',
                  // A goal bounded by rounds takes no token budget.
                  'tokenBudget':
                      goal.boundedByRounds || budget.text.trim().isEmpty
                      ? null
                      : int.parse(budget.text.trim()),
                }
              : {},
        );
      }),
      onError: (e, _) {
        if (mounted) setState(() => error = e);
      },
    );
    if (mounted && c.valid && result != null) await _reload();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: c,
    builder: (context, _) {
      final s = context.strings, colors = AppColors.of(context);
      final parsed = int.tryParse(budget.text.trim());
      final validBudget =
          goal.boundedByRounds ||
          budget.text.trim().isEmpty ||
          parsed != null && parsed > 0 && parsed <= 9007199254740991;
      final status = goal.goal?.status;
      final paused = {
        'paused',
        'blocked',
        'budgetLimited',
        'usageLimited',
        'budget-exhausted',
      }.contains(status);
      final stale = goal.revision != c.live?.revision;
      // DeepSeek Harness bounds a goal by rounds rather than tokens.
      final rounds = goal.goal?.rounds;
      final used = rounds?.used ?? goal.goal?.tokensUsed,
          limit = rounds?.limit ?? goal.goal?.tokenBudget;
      final detail = goal.goal?.detail;
      return AppSheetPage(
        actions: [
          LiquidGlassAction(
            id: 'goal-close',
            label: s.cancel,
            onPressed: () => Navigator.pop(context),
          ),
          LiquidGlassAction(
            id: 'goal-save',
            label: s.save,
            onPressed:
                enabled('set') &&
                    objective.text.trim().isNotEmpty &&
                    validBudget
                ? () => _run('set')
                : null,
          ),
        ],
        children: [
          AppSheetHeader(
            title: s.goals,
            subtitle: [
              if (c.title.trim().isNotEmpty) c.title.trim(),
              agentName(c.session.agent),
            ].join(' · '),
            trailing: status == null ? null : goalStatusTag(s, status),
          ),
          const SizedBox(height: 16),
          if (loading || c.acting)
            const DelayedSpinner(padding: EdgeInsets.only(bottom: 12)),
          if (!c.valid)
            InlineNotice(icon: Icons.link_off, text: s.hostChanged)
          else ...[
            if (error != null) ErrorNotice(error!),
            if (!goal.available)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: InlineNotice(text: s.unsupported),
              ),
            if (stale)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: InlineNotice(
                  key: const ValueKey('goal-stale'),
                  tone: NoticeTone.warning,
                  text: s.staleDraft,
                  actionLabel: s.reloadDraft,
                  actionKey: const ValueKey('goal-reload'),
                  onAction: loading || !c.valid ? null : _reload,
                ),
              ),
            AppTextField(
              fieldKey: const ValueKey('goal-objective'),
              controller: objective,
              label: s.objective,
              enabled: enabled('set'),
              autocorrect: true,
              clearable: false,
              minLines: 3,
              maxLines: 8,
              textInputAction: TextInputAction.newline,
              onChanged: (_) => setState(() {}),
            ),
            if (!goal.boundedByRounds)
              AppTextField(
                fieldKey: const ValueKey('goal-budget'),
                controller: budget,
                label: s.tokenBudget,
                enabled: enabled('set'),
                mono: true,
                keyboardType: TextInputType.number,
                errorText: validBudget ? null : s.positiveInteger,
                onChanged: (_) => setState(() {}),
              ),
            if (detail != null && detail.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: InlineNotice(
                  key: const ValueKey('goal-detail'),
                  text: detail,
                ),
              ),
            if (used != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 16),
                child: _GoalUsage(
                  used: used,
                  budget: limit,
                  status: status,
                  rounds: rounds != null,
                ),
              ),
            if (goal.goal != null)
              OverflowBar(
                alignment: MainAxisAlignment.spaceBetween,
                overflowAlignment: OverflowBarAlignment.start,
                overflowSpacing: 8,
                children: [
                  if (paused)
                    LiquidGlassButton(
                      key: const ValueKey('goal-resume'),
                      id: 'goal-resume',
                      icon: Icons.play_arrow,
                      sfSymbol: 'play.fill',
                      label: s.resume,
                      onPressed: enabled('resume')
                          ? () => _run('resume')
                          : null,
                    )
                  else if (status == 'active')
                    LiquidGlassButton(
                      key: const ValueKey('goal-pause'),
                      id: 'goal-pause',
                      icon: Icons.pause,
                      sfSymbol: 'pause.fill',
                      label: s.pause,
                      onPressed: enabled('pause') ? () => _run('pause') : null,
                    ),
                  TextButton.icon(
                    key: const ValueKey('goal-clear'),
                    style: TextButton.styleFrom(
                      foregroundColor: colors.failed.main,
                      minimumSize: const Size(48, 48),
                    ),
                    onPressed: enabled('clear') ? () => _run('clear') : null,
                    icon: const Icon(
                      Icons.delete_outline,
                      size: AppIconSize.small,
                    ),
                    label: Text(s.clear),
                  ),
                ],
              ),
            const SizedBox(height: 4),
          ],
        ],
      );
    },
  );
}

/// The status of a goal: in progress, paused, or held by its budget or
/// usage.
AppStatus _goalStatus(String status) => switch (status) {
  'active' => AppStatus.running,
  'completed' => AppStatus.completed,
  'failed' => AppStatus.failed,
  'blocked' ||
  'budgetLimited' ||
  'usageLimited' ||
  'budget-exhausted' => AppStatus.waiting,
  _ => AppStatus.idle,
};

/// The status of a goal as a tag.
StatusTag goalStatusTag(AppLocalizations s, String status) => StatusTag(
  _goalStatus(status),
  spinning: false,
  label: s.advancedStatus(status),
);

/// Tokens a goal used, against its budget when it has one.
class _GoalUsage extends StatelessWidget {
  const _GoalUsage({
    required this.used,
    this.budget,
    this.status,
    this.rounds = false,
  });
  final int used;
  final int? budget;

  /// Colours the bar like the goal's status tag.
  final String? status;

  /// [used] and [budget] count rounds rather than tokens.
  final bool rounds;

  /// 18400 as "18.4K".
  static String compact(int value) {
    String trim(double v) => v >= 100
        ? v.toStringAsFixed(0)
        : v.toStringAsFixed(1).replaceAll(RegExp(r'\.0$'), '');
    if (value < 1000) return '$value';
    if (value < 1000000) return '${trim(value / 1000)}K';
    return '${trim(value / 1000000)}M';
  }

  @override
  Widget build(BuildContext context) {
    final s = context.strings, colors = AppColors.of(context);
    final limit = budget != null && budget! > 0 ? budget : null;
    final progress = limit == null ? null : (used / limit).clamp(0.0, 1.0);
    final percent = progress == null ? null : '${(progress * 100).round()}%';
    final label = rounds && limit != null
        ? s.goalRounds('$used', '$limit')
        : limit == null
        ? '${s.tokensUsed} ${compact(used)}'
        : s.goalTokens(compact(used), compact(limit));
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(AppRadius.lg),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  label,
                  style: AppText.rowTitle.copyWith(
                    fontWeight: FontWeight.w400,
                    color: colors.textSecondary,
                  ),
                ),
              ),
              if (percent != null)
                Text(
                  percent,
                  style: AppText.rowTitle.copyWith(color: colors.textPrimary),
                ),
            ],
          ),
          if (progress != null) ...[
            const SizedBox(height: 10),
            AppProgressView(
              progress: progress,
              color: status == null
                  ? null
                  : colors.status(_goalStatus(status!).tone).main,
              semanticLabel: rounds ? label : s.tokensUsed,
              semanticValue: percent,
            ),
          ],
        ],
      ),
    );
  }
}
