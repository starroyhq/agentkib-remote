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
import '../ui/pickers.dart';
import '../ui/sheets.dart';
import '../ui/tokens.dart';
import 'advanced_strings.dart';
import 'conversation_controller.dart';
import 'conversation_controls.dart';

Future<void> showSessionSettings(
  BuildContext context,
  ConversationController c,
) async {
  final settings = await perform(
    context,
    () => c.client.sessionSettings(c.session.id, agent: c.session.agent),
  );
  if (!context.mounted ||
      !c.valid ||
      settings == null ||
      settings.sessionId != c.session.id) {
    return;
  }
  await showAppSheet<void>(
    context,
    title: context.strings.settings,
    builder: (_) => _SettingsSheet(controller: c, initial: settings),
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
  if (action == 'settings' && controller.live?.status != 'idle') return false;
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

  Widget _section(String title, List<Widget> children) => Card(
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(title, style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 12),
          ...children,
        ],
      ),
    ),
  );

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controls,
    builder: (context, _) {
      final s = context.strings;
      final managed = controls.managed;
      return Scaffold(
        appBar: appNavigationBar(
          context,
          title: s.controls,
          actions: [
            LiquidGlassAction(
              id: 'refresh',
              onPressed: controls.loading || !c.valid ? null : controls.load,
              label: s.refresh,
              icon: Icons.refresh,
              sfSymbol: 'arrow.clockwise',
            ),
          ],
        ),
        body: !c.valid
            ? EmptyState(icon: Icons.link_off, message: s.hostChanged)
            : !controls.supported || !c.client.supportsControl
            ? EmptyState(icon: Icons.visibility_outlined, message: s.readOnly)
            : ListView(
                padding: const EdgeInsets.all(AppSpace.gutter),
                children: [
                  if (controls.loading || c.acting)
                    const LinearProgressIndicator(),
                  if (controls.error != null)
                    ErrorNotice(controls.error!, retry: controls.load),
                  if (c.error != null) ErrorNotice(c.error!),
                  if (c.pending.isNotEmpty)
                    _section(s.pendingRequests, [
                      Text(s.pendingHint),
                      Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: TextButton(
                          onPressed: c.acting
                              ? null
                              : () => perform(context, c.reconcile),
                          child: Text(s.reconcile),
                        ),
                      ),
                    ]),
                  _section(s.ownership, [
                    Text(managed ? s.managed : s.externalControl),
                    if (c.host.access?.device?.manage == true &&
                        c.host.access?.experimentalEnabled == true)
                      Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: TextButton(
                          onPressed: controls.manageReady
                              ? () => controls.manage(context)
                              : null,
                          child: Text(managed ? s.release : s.adopt),
                        ),
                      ),
                    if (managed &&
                        c.host.access?.device?.manage == true &&
                        c.host.access?.experimentalEnabled == true)
                      Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: TextButton(
                          key: const ValueKey('managed-reconcile'),
                          onPressed: c.acting
                              ? null
                              : () => controls.reconcileManaged(context),
                          child: Text(s.reconcileManaged),
                        ),
                      ),
                    if (controls.managedReconciled != null)
                      Text(
                        controls.managedReconciled!
                            ? s.managedConfirmed
                            : s.managedUnconfirmed,
                      ),
                    if (c.session.agent == 'codex' && controls.has('resume'))
                      OutlinedButton(
                        onPressed: controls.allowed('resume')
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
                        child: Text(s.resume),
                      ),
                  ]),
                  ExpansionTile(
                    title: Text(s.advancedDiagnostics),
                    children: [
                      ListTile(
                        title: Text(c.capabilities?.executionMode ?? '—'),
                        subtitle: Text(
                          s.advancedStatus(c.capabilities?.status ?? 'unknown'),
                        ),
                      ),
                      for (final entry
                          in c.capabilities?.features.entries ??
                              <MapEntry<String, FeatureAvailability>>[])
                        if (!entry.value.available)
                          ListTile(
                            dense: true,
                            title: Text(entry.key),
                            subtitle: SelectableText(
                              entry.value.reason ?? s.unsupported,
                            ),
                          ),
                      if (controls.has('inspect'))
                        OutlinedButton(
                          onPressed: controls.allowed('inspect')
                              ? () => controls.run(context, 'inspect')
                              : null,
                          child: Text(s.inspect),
                        ),
                      if (controls.inspection != null)
                        Padding(
                          padding: const EdgeInsets.all(16),
                          child: SelectableText(
                            const JsonEncoder.withIndent(
                              '  ',
                            ).convert(controls.inspection),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 32),
                ],
              ),
      );
    },
  );
}

/// A draft sends only writable fields the user actually changed. Claude's
/// empty effort means inherit (null); Codex has no equivalent wire operation.
class AdvancedSettingsDraft {
  AdvancedSettingsDraft(this.settings, {required this.claude}) {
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
        edited.contains('mode') &&
        writable('mode') &&
        mode.isNotEmpty)
      'mode': mode,
    if (!claude &&
        edited.contains('policy') &&
        writable('policy') &&
        policy.isNotEmpty)
      'policyId': policy,
    if (!claude &&
        edited.contains('serviceTier') &&
        writable('serviceTier') &&
        tier.isNotEmpty)
      'serviceTierId': tier,
    if (claude &&
        edited.contains('permissionMode') &&
        writable('permissionMode') &&
        {'default', 'plan', 'acceptEdits'}.contains(permission))
      'permissionMode': permission,
  };
}

class _SettingsSheet extends StatefulWidget {
  const _SettingsSheet({required this.controller, required this.initial});
  final ConversationController controller;
  final SessionSettings initial;
  @override
  State<_SettingsSheet> createState() => _SettingsSheetState();
}

class _SettingsSheetState extends State<_SettingsSheet> {
  ConversationController get c => widget.controller;
  late AdvancedSettingsDraft draft = AdvancedSettingsDraft(
    widget.initial,
    claude: c.session.agent == 'claude-code',
  );
  bool loading = false;
  Object? error;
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
    if (!advancedActionAvailable(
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
    );
    if (mounted && c.valid && result != null) await _reload();
  }

  bool get _editable =>
      !loading &&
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
        ? (value) => setState(() {
            draft.edited.add(field);
            change(value);
          })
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
    void change(String value) => setState(() {
      draft.edited.add('effort');
      draft.effort = value;
    });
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
          settings.available &&
          advancedActionAvailable(
            c,
            'settings',
            readRevision: settings.revision,
          );
      final title = c.session.title.isEmpty ? s.sessions : c.session.title;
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
          LiquidGlassAction(
            id: 'settings-save',
            label: s.save,
            onPressed: canSave && draft.parameters().isNotEmpty ? _save : null,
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
            if (loading || c.acting)
              const Padding(
                padding: EdgeInsets.only(bottom: 10),
                child: LinearProgressIndicator(),
              ),
            if (error != null) ErrorNotice(error!),
            if (!settings.available) notice(s.unsupported),
            if (stale) notice(s.staleDraft, tone: StatusTone.verify),
            if (c.live?.status != 'idle')
              notice(s.settingsWhileRunning, tone: StatusTone.running),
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
                _effort(),
              ],
            ),
            const SizedBox(height: 14),
            AppGroup(
              children: [
                if (draft.claude)
                  _select(
                    'permissionMode',
                    s.permission,
                    draft.permission,
                    options.permissionModes
                        .where(
                          (v) =>
                              {'default', 'plan', 'acceptEdits'}.contains(v.id),
                        )
                        .toList(),
                    (v) => draft.permission = v,
                  )
                else ...[
                  _select(
                    'policy',
                    s.permission,
                    draft.policy,
                    options.policies,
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
                              draft.modelOption!.serviceTierIds.contains(v.id),
                        )
                        .toList(),
                    (v) => draft.tier = v,
                    allowDefault: true,
                  ),
                ],
              ],
            ),
            const SizedBox(height: 12),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  Icons.info_outline,
                  size: AppIconSize.tiny,
                  color: colors.textTertiary,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    s.sessionSettingsHint,
                    style: AppText.meta.copyWith(color: colors.textTertiary),
                  ),
                ),
              ],
            ),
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
  void dispose() {
    objective.dispose();
    budget.dispose();
    super.dispose();
  }

  Future<void> _reload() async {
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
                  'tokenBudget': budget.text.trim().isEmpty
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
      final s = context.strings, parsed = int.tryParse(budget.text.trim());
      final validBudget =
          budget.text.trim().isEmpty ||
          parsed != null && parsed > 0 && parsed <= 9007199254740991;
      final paused = {
        'paused',
        'blocked',
        'budgetLimited',
        'usageLimited',
        'budget-exhausted',
      }.contains(goal.goal?.status);
      return AppSheetPage(
        title: s.goals,
        actions: [
          LiquidGlassAction(
            id: 'goal-close',
            label: s.close,
            onPressed: () => Navigator.pop(context),
          ),
          LiquidGlassAction(
            id: 'goal-reload',
            label: s.reloadDraft,
            onPressed: loading || !c.valid ? null : _reload,
          ),
          if (goal.goal != null)
            LiquidGlassAction(
              id: 'goal-clear',
              label: s.clear,
              onPressed: enabled('clear') ? () => _run('clear') : null,
            ),
          if (paused)
            LiquidGlassAction(
              id: 'goal-resume',
              label: s.resume,
              onPressed: enabled('resume') ? () => _run('resume') : null,
            )
          else if (goal.goal?.status == 'active')
            LiquidGlassAction(
              id: 'goal-pause',
              label: s.pause,
              onPressed: enabled('pause') ? () => _run('pause') : null,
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
          if (loading || c.acting) const LinearProgressIndicator(),
          if (!c.valid)
            Text(s.hostChanged)
          else ...[
            if (error != null) ErrorNotice(error!),
            if (!goal.available) Text(s.unsupported),
            if (goal.revision != c.live?.revision) Text(s.staleDraft),
            if (goal.goal != null) ...[
              Text(s.advancedStatus(goal.goal!.status)),
              if (goal.goal!.tokensUsed != null)
                Text('${s.tokensUsed}: ${goal.goal!.tokensUsed}'),
            ],
            const SizedBox(height: 12),
            TextField(
              controller: objective,
              enabled: enabled('set'),
              minLines: 3,
              maxLines: 8,
              decoration: InputDecoration(labelText: s.objective),
              onChanged: (_) => setState(() {}),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: budget,
              enabled: enabled('set'),
              keyboardType: TextInputType.number,
              decoration: InputDecoration(
                labelText: s.tokenBudget,
                errorText: validBudget ? null : s.positiveInteger,
              ),
              onChanged: (_) => setState(() {}),
            ),
          ],
        ],
      );
    },
  );
}
