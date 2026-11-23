import 'dart:async';
import 'dart:convert';
import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import '../core/strings.dart';
import '../ui/agent_identity.dart';
import '../ui/app_theme.dart';
import '../ui/group.dart';
import '../ui/status_tag.dart';
import '../ui/chrome.dart';
import '../ui/common.dart';
import '../ui/form_fields.dart';
import '../ui/pickers.dart';
import '../ui/popover_menu.dart';
import '../ui/settings_row.dart';
import '../ui/sheets.dart';
import '../ui/tokens.dart';
import 'advanced_strings.dart';
import 'policy_labels.dart';
import 'conversation_controller.dart';
import 'conversation_controls.dart';

/// Opens with the settings read last for this session, when there are any,
/// and reads them again behind the open sheet. Only a first visit waits.
Future<void> showSessionSettings(
  BuildContext context,
  ConversationController c, {
  bool preserveEditorFocus = false,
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
  await showAppSheet<void>(
    context,
    title: context.strings.settings,
    preserveEditorFocus: preserveEditorFocus,
    builder: (_) => _SettingsSheet(
      controller: c,
      initial: settings,
      // Claude Code reports its current models only when asked, as on the desktop.
      refresh: cached != null || c.session.agent == 'claude-code',
    ),
  );
  if (c.valid) await c.refreshSettings();
}

/// Every control is evaluated again immediately before dispatch. Read models
/// carry their own revision; live updates never silently rebase edited forms.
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
  if (permission != true) return false;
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

/// What the conversation's "More" menu does not cover: operations to
/// verify, execution ownership and its verification, a Codex handoff
/// resume, and the host's capabilities with an inspection.
class AdvancedScreen extends StatefulWidget {
  const AdvancedScreen({super.key, required this.controller, this.controls});
  final ConversationController controller;

  /// The conversation page's controls; the page creates its own without.
  final ConversationControls? controls;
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
      final managed = controls.managed;
      final canManage =
          c.host.access?.device?.manage == true &&
          c.host.access?.experimentalEnabled == true;
      final capabilities = c.capabilities;
      final unavailable = [
        for (final entry
            in capabilities?.features.entries ??
                <MapEntry<String, FeatureAvailability>>[])
          if (!entry.value.available) entry,
      ];
      Widget ownershipButtons() {
        if (!managed) {
          return LiquidGlassButton(
            key: const ValueKey('managed-adopt'),
            id: 'managed-adopt',
            icon: Icons.pan_tool_outlined,
            sfSymbol: 'hand.raised',
            label: s.adopt,
            onPressed: controls.manageReady
                ? () => controls.manage(context)
                : null,
          );
        }
        final release = LiquidGlassButton(
          key: const ValueKey('managed-release'),
          id: 'managed-release',
          icon: Icons.undo,
          sfSymbol: 'arrow.uturn.backward',
          label: s.release,
          onPressed: controls.manageReady
              ? () => controls.manage(context)
              : null,
        );
        final reconcile = LiquidGlassButton(
          key: const ValueKey('managed-reconcile'),
          id: 'managed-reconcile',
          icon: Icons.sync,
          sfSymbol: 'arrow.triangle.2.circlepath',
          label: s.reconcileManaged,
          onPressed: c.acting ? null : () => controls.reconcileManaged(context),
        );
        // Stacked: "Verify execution state" does not fit half the width in
        // any language, and a cut-off action label is ambiguous.
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [release, const SizedBox(height: 8), reconcile],
        );
      }

      return Scaffold(
        appBar: appNavigationBar(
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
            : RefreshIndicator.adaptive(
                onRefresh: controls.load,
                child: ListView(
                  physics: const AlwaysScrollableScrollPhysics(),
                  padding: const EdgeInsets.fromLTRB(
                    AppSpace.gutter,
                    8,
                    AppSpace.gutter,
                    40,
                  ),
                  children: [
                    if (controls.loading || c.acting)
                      const LinearProgressIndicator(minHeight: 2),
                    if (controls.error != null)
                      ErrorNotice(controls.error!, retry: controls.load),
                    if (c.error != null) ErrorNotice(c.error!),
                    if (c.pending.isNotEmpty) ...[
                      AppGroup(
                        header: s.pendingRequests,
                        footer: s.pendingHint,
                        separatorIndent: SettingsRow.textInset,
                        children: [
                          SettingsRow(
                            key: const ValueKey('pending-reconcile'),
                            icon: Icons.help_outline,
                            label: s.reconcile,
                            chevron: false,
                            onTap: c.acting
                                ? null
                                : () => perform(context, c.reconcile),
                          ),
                        ],
                      ),
                      const SizedBox(height: AppSpace.section),
                    ],
                    AppGroup(
                      header: s.ownership,
                      footer: managed || !canManage ? null : s.adoptHint,
                      separatorIndent: SettingsRow.textInset,
                      children: [
                        SettingsRow(
                          key: const ValueKey('ownership-state'),
                          icon: managed
                              ? Icons.phone_iphone
                              : Icons.laptop_mac_outlined,
                          label: managed ? s.managed : s.externalControl,
                        ),
                        if (canManage)
                          Padding(
                            padding: const EdgeInsets.fromLTRB(14, 8, 14, 14),
                            child: ownershipButtons(),
                          ),
                        if (c.session.agent == 'codex' &&
                            controls.has('resume'))
                          SettingsRow(
                            key: const ValueKey('handoff-resume'),
                            icon: Icons.restart_alt,
                            label: s.resume,
                            chevron: false,
                            onTap: controls.allowed('resume')
                                ? () async {
                                    final revision = c.live?.revision;
                                    if (await confirmAction(
                                          context,
                                          s.resume,
                                          s.handoffConfirm,
                                        ) &&
                                        context.mounted) {
                                      await controls.run(
                                        context,
                                        'resume',
                                        revision: revision,
                                        parameters: {'handoffConfirmed': true},
                                      );
                                    }
                                  }
                                : null,
                          ),
                      ],
                    ),
                    if (controls.managedReconciled != null) ...[
                      const SizedBox(height: 12),
                      controls.managedReconciled!
                          ? InlineNotice(
                              key: const ValueKey('managed-confirmed'),
                              tone: NoticeTone.success,
                              text: s.managedConfirmed,
                            )
                          : OutcomeBanner(
                              key: const ValueKey('managed-unconfirmed'),
                              message: s.managedUnconfirmed,
                            ),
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
                        if (unavailable.isNotEmpty)
                          _UnavailableActions(entries: unavailable),
                      ],
                    ),
                    if (controls.has('inspect')) ...[
                      const SizedBox(height: AppSpace.section),
                      OverflowBar(
                        alignment: MainAxisAlignment.spaceBetween,
                        overflowAlignment: OverflowBarAlignment.end,
                        overflowSpacing: 8,
                        children: [
                          Padding(
                            padding: const EdgeInsetsDirectional.only(
                              start: 14,
                              top: 14,
                            ),
                            child: Semantics(
                              header: true,
                              child: FieldLabel(s.inspect),
                            ),
                          ),
                          LiquidGlassButton(
                            key: const ValueKey('inspect'),
                            id: 'inspect',
                            icon: Icons.refresh,
                            sfSymbol: 'arrow.clockwise',
                            label: s.inspect,
                            onPressed: controls.allowed('inspect')
                                ? () => controls.run(context, 'inspect')
                                : null,
                          ),
                        ],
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

/// The host's actions that cannot be used right now, folded into one row
/// with their count; expanded, each shows its reason.
class _UnavailableActions extends StatefulWidget {
  const _UnavailableActions({required this.entries});
  final List<MapEntry<String, FeatureAvailability>> entries;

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
                    child: MergeSemantics(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            s.featureName(entry.key),
                            style: AppText.rowTitle.copyWith(
                              color: colors.textPrimary,
                            ),
                          ),
                          SelectableText(
                            entry.value.reason ?? s.unsupported,
                            style: AppText.rowSubtitle.copyWith(
                              color: colors.textSecondary,
                            ),
                          ),
                        ],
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
/// The permission a conversation runs with, as the composer's capsule shows
/// and changes it: the field written, its value and the choices offered, the
/// same as in the settings sheet. Null when there is nothing to choose from.
({String field, String value, List<NamedOption> options})? sessionPermission(
  BuildContext context,
  AdvancedSettingsDraft draft,
  String agent,
) {
  final s = context.strings, options = draft.settings.options;
  List<NamedOption> policies() =>
      localizedPolicies(options.policies, Localizations.localeOf(context));
  final permission = agent == 'deepseek-harness'
      ? (field: 'policy', value: draft.policy, options: policies())
      : draft.devin
      ? (
          field: 'permissionMode',
          value: draft.permission,
          options: [
            for (final v in options.permissionModes)
              if (AdvancedSettingsDraft.devinPermissions.contains(v.id))
                NamedOption.fromJson({
                  'id': v.id,
                  'name': s.devinPermissionName(v.id),
                }),
          ],
        )
      : draft.antigravity
      ? (
          field: 'permissionMode',
          value: draft.permission,
          options: [
            for (final v in options.permissionModes)
              if (AdvancedSettingsDraft.antigravityPermissions.contains(v.id))
                NamedOption.fromJson({
                  'id': v.id,
                  'name': s.antigravityPermissionName(v.id),
                }),
          ],
        )
      : draft.claude
      ? (
          field: 'permissionMode',
          value: draft.permission,
          options: options.permissionModes
              .where((v) => {'default', 'plan', 'acceptEdits'}.contains(v.id))
              .toList(),
        )
      : (field: 'policy', value: draft.policy, options: policies());
  return permission.options.isEmpty ? null : permission;
}

/// The settings draft for [c]'s conversation from [settings].
AdvancedSettingsDraft sessionSettingsDraft(
  ConversationController c,
  SessionSettings settings,
) => AdvancedSettingsDraft(
  settings,
  claude: c.session.agent == 'claude-code',
  devin: c.session.agent == 'devin',
  antigravity: c.session.agent == 'antigravity',
);

/// Opens the permission menu from [anchor] and writes the choice at once, as
/// the desktop's permission capsule does; the revision read with the
/// settings must still be the conversation's.
Future<void> chooseSessionPermission(
  BuildContext context,
  BuildContext anchor,
  ConversationController c,
) async {
  final s = context.strings;
  final cached = c.host.cachedSessionSettings(c.session.id);
  final settings = cached?.sessionId == c.session.id
      ? cached
      : await perform(
          context,
          () => c.client.sessionSettings(c.session.id, agent: c.session.agent),
        );
  if (!context.mounted ||
      !anchor.mounted ||
      !c.valid ||
      settings == null ||
      settings.sessionId != c.session.id) {
    return;
  }
  c.host.rememberSessionSettings(settings);
  final draft = sessionSettingsDraft(c, settings);
  final permission = sessionPermission(context, draft, c.session.agent);
  if (permission == null) return;
  final writable =
      draft.writable(permission.field) &&
      advancedActionAvailable(c, 'settings', readRevision: settings.revision);
  final choice = await showPopoverMenu<String>(
    context,
    anchorContext: anchor,
    semanticLabel: s.permission,
    preserveEditorFocus: true,
    sections: [
      [
        for (final option in permission.options)
          PopoverMenuItem(
            id: 'permission-${option.id}',
            value: option.id,
            label: option.name,
            selected: option.id == permission.value,
            enabled: writable,
          ),
      ],
    ],
  );
  if (choice == null ||
      choice == permission.value ||
      !context.mounted ||
      !c.valid ||
      !advancedActionAvailable(
        c,
        'settings',
        readRevision: settings.revision,
      )) {
    return;
  }
  draft.edited.add(permission.field);
  if (permission.field == 'policy') {
    draft.policy = choice;
  } else {
    draft.permission = choice;
  }
  final params = draft.parameters();
  if (params.isEmpty) return;
  await perform(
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
  );
  if (c.valid) await c.refreshSettings();
}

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
    effort = selected?.effort ?? current.effort ?? '';
    mode = selected?.mode ?? current.mode ?? '';
    policy = selected?.policyId ?? current.policyId ?? '';
    tier = selected?.serviceTierId ?? current.serviceTierId ?? '';
    permission = selected?.permissionMode ?? current.permissionMode ?? '';
  }
  final SessionSettings settings;
  final bool claude;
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
    if (modelOption?.serviceTierIds.contains(tier) != true) {
      tier = '';
      edited.add('serviceTier');
    }
  }

  JsonMap parameters() => {
    if (edited.contains('model') && writable('model') && model.isNotEmpty)
      'model': model,
    if (edited.contains('effort') &&
        writable('effort') &&
        (claude || effort.isNotEmpty))
      'effort': effort.isEmpty ? null : effort,
    if (!claude &&
        !devin &&
        !antigravity &&
        edited.contains('mode') &&
        writable('mode') &&
        mode.isNotEmpty)
      'mode': mode,
    if (!claude &&
        !devin &&
        !antigravity &&
        edited.contains('policy') &&
        writable('policy') &&
        policy.isNotEmpty)
      'policyId': policy,
    if (!claude &&
        !devin &&
        !antigravity &&
        edited.contains('serviceTier') &&
        writable('serviceTier') &&
        tier.isNotEmpty)
      'serviceTierId': tier,
    if (edited.contains('permissionMode') &&
        writable('permissionMode') &&
        (claude && {'default', 'plan', 'acceptEdits'}.contains(permission) ||
            devin && devinPermissions.contains(permission) ||
            antigravity && antigravityPermissions.contains(permission)))
      'permissionMode': permission,
  };
}

class _SettingsSheet extends StatefulWidget {
  const _SettingsSheet({
    required this.controller,
    required this.initial,
    this.refresh = false,
  });
  final ConversationController controller;
  final SessionSettings initial;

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

  /// A change is being written; fields wait for it, as each change is
  /// written when it is made, as on the desktop.
  bool saving = false;
  Object? error;

  @override
  void initState() {
    super.initState();
    if (widget.refresh) _refresh();
  }

  /// Replaces the settings shown first with a fresh read, unless the person
  /// has already changed a field. Fields stay locked until it settles, so a
  /// save never uses a list the computer is still replacing.
  Future<void> _refresh() async {
    loading = true;
    try {
      final next = await _readFresh();
      if (!mounted || !c.valid || next.sessionId != c.session.id) return;
      c.host.rememberSessionSettings(next);
      if (draft.edited.isEmpty) {
        setState(
          () => draft = AdvancedSettingsDraft(next, claude: draft.claude),
        );
      }
    } catch (_) {
      // The settings already shown stay; "Reload form" reads them again.
    } finally {
      if (mounted) setState(() => loading = false);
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

  Future<void> _reload() async {
    setState(() {
      loading = true;
      error = null;
    });
    try {
      final settings = await c.client.sessionSettings(
        c.session.id,
        agent: c.session.agent,
      );
      if (mounted && c.valid) {
        setState(
          () => draft = AdvancedSettingsDraft(settings, claude: draft.claude),
        );
      }
    } catch (e) {
      if (mounted && c.valid) setState(() => error = e);
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  Future<void> _save({bool restore = false}) async {
    final settings = draft.settings;
    if (saving ||
        !advancedActionAvailable(
          c,
          'settings',
          readRevision: settings.revision,
        )) {
      return;
    }
    final params = restore
        ? <String, Object?>{'restoreDefaults': true}
        : draft.parameters();
    if (params.isEmpty || restore && !draft.writable('restoreDefaults')) return;
    setState(() => saving = true);
    try {
      await perform(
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
      );
      // Whether the change was written, failed or has no known outcome, the
      // form shows what the computer now reports.
      if (mounted && c.valid) await _reload();
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  bool get _editable =>
      !loading &&
      !saving &&
      advancedActionAvailable(
        c,
        'settings',
        readRevision: draft.settings.revision,
      );

  Map<String, String> _choices(
    List<NamedOption> options,
    String value, {
    bool allowDefault = false,
    String Function(String id)? name,
  }) {
    final s = context.strings;
    final choices = {
      for (final option in options)
        option.id: name?.call(option.id) ?? option.name,
    };
    if (allowDefault) choices[''] = s.inherit;
    if (!choices.containsKey(value)) {
      choices[value] = value.isEmpty ? s.unknown : name?.call(value) ?? value;
    }
    return choices;
  }

  /// The host names Codex and DeepSeek Harness policies in English; the app
  /// shows them in its own language by id.
  List<NamedOption> _policies(List<NamedOption> options) =>
      localizedPolicies(options, Localizations.localeOf(context));

  /// A field the person picks from a menu, when the computer lets it change.
  Widget _select(
    String field,
    String label,
    String value,
    List<NamedOption> options,
    ValueChanged<String> change, {
    bool allowDefault = false,
  }) => AppPickerRow<String>(
    key: ValueKey('$field:${draft.settings.revision}:$value'),
    label: label,
    value: value,
    choices: _choices(options, value, allowDefault: allowDefault),
    onChanged: _editable && draft.writable(field)
        ? (value) {
            setState(() {
              draft.edited.add(field);
              change(value);
            });
            _save();
          }
        : null,
  );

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
      _save();
    }

    final choices = _choices(
      efforts,
      draft.effort,
      allowDefault: draft.claude,
      name: s.effortLabel,
    );
    final enabled = _editable && draft.writable('effort');
    if (choices.length > 4 || choices.length < 2) {
      return _select(
        'effort',
        s.effort,
        draft.effort,
        efforts,
        (v) => draft.effort = v,
        allowDefault: draft.claude,
      );
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            s.effort,
            // Dimmed like the other rows when it cannot change.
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
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: c,
    builder: (context, _) {
      final s = context.strings,
          colors = AppColors.of(context),
          settings = draft.settings,
          options = settings.options;
      final stale = settings.revision != c.live?.revision;
      final canSave =
          !loading &&
          !saving &&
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

      return AppSheetPage(
        title: s.sessionSettings,
        actions: [
          if (stale)
            LiquidGlassAction(
              id: 'settings-reload',
              label: s.reloadDraft,
              onPressed: loading || !c.valid ? null : _reload,
            )
          else if (draft.writable('restoreDefaults'))
            LiquidGlassAction(
              id: 'settings-restore',
              label: s.restoreDefaults,
              onPressed: canSave ? () => _save(restore: true) : null,
            ),
          // Each change is written when it is made; this only closes.
          LiquidGlassAction(
            id: 'settings-done',
            label: s.done,
            onPressed: () => Navigator.of(context).maybePop(),
          ),
        ],
        children: [
          Text(
            '$title · ${agentName(c.session.agent)}',
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: AppText.rowSubtitle.copyWith(color: colors.textSecondary),
          ),
          const SizedBox(height: 14),
          if (!c.valid)
            Text(s.hostChanged)
          else ...[
            // Feedback for a change being applied, not for loading.
            if (c.acting)
              const Padding(
                padding: EdgeInsets.only(bottom: 10),
                child: LinearProgressIndicator(),
              ),
            if (error != null) ErrorNotice(error!),
            if (!settings.available) notice(s.unsupported),
            // Settings shown from the last visit are replaced by the read in flight.
            if (stale && !loading)
              notice(s.staleDraft, tone: StatusTone.verify),
            // A DeepSeek Harness permission preset changes during a turn; its
            // model and effort wait for the turn to end.
            if (c.live?.status != 'idle')
              notice(
                c.session.agent == 'deepseek-harness' &&
                        draft.writable('policy')
                    ? s.settingsWhileRunningModel
                    : s.settingsWhileRunning,
                tone: StatusTone.running,
              ),
            if (settings.applicationStatus == 'pending')
              notice(s.settingsPending, tone: StatusTone.running),
            if (settings.applicationStatus == 'unknown')
              notice(s.settingsUnknown, tone: StatusTone.verify),
            AppGroup(
              children: [
                _select(
                  'model',
                  s.model,
                  draft.model,
                  options.models,
                  draft.setModel,
                  allowDefault: true,
                ),
                // A model that offers no reasoning effort has nothing to choose.
                if (draft.modelOption?.efforts.isNotEmpty ?? true) _effort(),
              ],
            ),
            // DeepSeek Harness offers a model, its effort and its permission
            // presets (sandbox mode with approval policy) here.
            if (c.session.agent == 'deepseek-harness' &&
                options.policies.isNotEmpty) ...[
              const SizedBox(height: 14),
              AppGroup(
                children: [
                  _select(
                    'policy',
                    s.permission,
                    draft.policy,
                    _policies(options.policies),
                    (v) => draft.policy = v,
                  ),
                ],
              ),
            ],
            if (c.session.agent != 'deepseek-harness') ...[
              const SizedBox(height: 14),
              AppGroup(
                children: [
                  if (draft.devin)
                    _select(
                      'permissionMode',
                      s.permission,
                      draft.permission,
                      [
                        for (final v in options.permissionModes)
                          if (AdvancedSettingsDraft.devinPermissions.contains(
                            v.id,
                          ))
                            NamedOption.fromJson({
                              'id': v.id,
                              'name': s.devinPermissionName(v.id),
                            }),
                      ],
                      (v) => draft.permission = v,
                    )
                  else if (draft.antigravity)
                    _select(
                      'permissionMode',
                      s.permission,
                      draft.permission,
                      [
                        for (final v in options.permissionModes)
                          if (AdvancedSettingsDraft.antigravityPermissions
                              .contains(v.id))
                            NamedOption.fromJson({
                              'id': v.id,
                              'name': s.antigravityPermissionName(v.id),
                            }),
                      ],
                      (v) => draft.permission = v,
                    )
                  else if (draft.claude)
                    _select(
                      'permissionMode',
                      s.permission,
                      draft.permission,
                      options.permissionModes
                          .where(
                            (v) => {
                              'default',
                              'plan',
                              'acceptEdits',
                            }.contains(v.id),
                          )
                          .toList(),
                      (v) => draft.permission = v,
                    )
                  else ...[
                    _select(
                      'policy',
                      s.permission,
                      draft.policy,
                      _policies(options.policies),
                      (v) => draft.policy = v,
                    ),
                    _select(
                      'mode',
                      s.mode,
                      draft.mode,
                      options.collaborationModes
                          .where((v) => {'default', 'plan'}.contains(v.id))
                          .toList(),
                      (v) => draft.mode = v,
                    ),
                    _select(
                      'serviceTier',
                      s.serviceTier,
                      draft.tier,
                      options.serviceTiers
                          .where(
                            (v) =>
                                draft.modelOption?.serviceTierIds.isNotEmpty !=
                                    true ||
                                draft.modelOption!.serviceTierIds.contains(
                                  v.id,
                                ),
                          )
                          .toList(),
                      (v) => draft.tier = v,
                      allowDefault: true,
                    ),
                  ],
                ],
              ),
            ],
            const SizedBox(height: 8),
          ],
        ],
      );
    },
  );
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
          if (c.acting)
            const Padding(
              padding: EdgeInsets.only(bottom: 12),
              child: LinearProgressIndicator(minHeight: 2),
            ),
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
                helper: s.tokenBudgetHint,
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
            LiquidGlassProgressView(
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
