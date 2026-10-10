import 'dart:async';
import 'dart:convert';
import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import '../core/strings.dart';
import '../ui/common.dart';
import 'advanced_strings.dart';
import 'conversation_controller.dart';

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
  await showDialog<void>(
    context: context,
    builder: (_) => _SettingsDialog(controller: c, initial: settings),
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

class AdvancedScreen extends StatefulWidget {
  const AdvancedScreen({super.key, required this.controller});
  final ConversationController controller;
  @override
  State<AdvancedScreen> createState() => _AdvancedScreenState();
}

class _AdvancedScreenState extends State<AdvancedScreen> {
  ConversationController get c => widget.controller;
  SessionQueue? queue;
  int? queueRevision;
  Object? error, inspection;
  bool? managedReconciled;
  bool loading = false;
  int epoch = 0;
  bool get supported => ['codex', 'claude-code'].contains(c.session.agent);
  bool has(String feature) =>
      c.capabilities?.features.containsKey(feature) == true;
  bool allowed(String action, {int? revision}) =>
      advancedActionAvailable(c, action, readRevision: revision);
  bool get queueReadable =>
      c.session.agent == 'codex' ||
      [
        'queue-list',
        'queue-add',
        'queue-resume',
        'queue-pause',
      ].any((key) => c.capabilities?.allows(key) == true);

  @override
  void initState() {
    super.initState();
    c.addListener(_changed);
    unawaited(_load());
  }

  @override
  void dispose() {
    ++epoch;
    c.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (!mounted) return;
    if (!c.valid) {
      ++epoch;
      queue = null;
      queueRevision = null;
      inspection = null;
      managedReconciled = null;
    }
    setState(() {});
  }

  Future<void> _load() async {
    if (!c.valid || !supported || !c.client.supportsControl) return;
    final current = ++epoch;
    setState(() {
      loading = true;
      error = null;
    });
    try {
      await c.refreshCapabilities();
      if (!mounted || current != epoch || !c.valid) return;
      if (queueReadable) {
        final revision = c.live?.revision;
        final result = await c.client.sessionQueue(
          c.session.id,
          agent: c.session.agent,
        );
        if (!mounted || current != epoch || !c.valid) return;
        queue = result;
        queueRevision = c.live?.revision == revision ? revision : null;
      }
    } catch (e) {
      if (mounted && current == epoch && c.valid) error = e;
    } finally {
      if (mounted && current == epoch) setState(() => loading = false);
    }
  }

  Future<ControlResult?> _run(
    String action, {
    JsonMap parameters = const {},
    int? revision,
  }) async {
    if (!allowed(action, revision: revision)) return null;
    final result = await perform(
      context,
      () => c.run((ctx) {
        if (revision != null && ctx.expectedRevision != revision) {
          throw const ApiException(
            'stale_revision',
            controlOutcome: 'not-dispatched',
          );
        }
        return c.client.sessionAction(
          action,
          ctx,
          agent: c.session.agent,
          parameters: parameters,
        );
      }),
    );
    if (!mounted || !c.valid || result == null) return null;
    if (result.accepted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(context.strings('accepted'))));
    }
    if (action == 'inspect') setState(() => inspection = result.context);
    if ({'rename', 'archive', 'unarchive', 'fork'}.contains(action)) {
      await perform(context, c.host.refresh);
      if (!mounted || !c.valid) return result;
      if (action == 'archive') {
        context.go('/sessions');
        return result;
      }
      if (action == 'fork' &&
          result.sessionId != null &&
          result.sessionId != c.session.id) {
        final session = c.host.catalog?.sessions
            .where((item) => item.id == result.sessionId)
            .firstOrNull;
        context.go(
          '/conversation/${Uri.encodeComponent(result.sessionId!)}',
          extra: session,
        );
        return result;
      }
    }
    await _load();
    return result;
  }

  Future<void> _textAction(
    String action,
    String label, {
    String initial = '',
    QueueItem? item,
  }) async {
    final readRevision = item == null ? c.live?.revision : queueRevision;
    final readTurn = c.live?.turnId;
    final values = await inputDialog(context, label, [
      InputField(
        'value',
        label,
        initial: initial,
        required: true,
        maxLength: action == 'rename' ? 200 : null,
        lines: action == 'rename' ? 1 : 4,
      ),
    ]);
    if (!mounted || values == null || !c.valid || readRevision == null) return;
    if (!allowed(action, revision: readRevision) ||
        action == 'steer' && c.live?.turnId != readTurn) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(AdvancedStrings.of(context)('staleDraft'))),
      );
      return;
    }
    await _run(
      action,
      revision: readRevision,
      parameters: {
        action == 'rename' ? 'name' : 'text': values['value']!.trim(),
        if (item != null) 'queuedSubmissionId': item.id,
        if (action == 'steer') 'turnId': readTurn,
      },
    );
  }

  Future<void> _openSettings() async {
    await showSessionSettings(context, c);
    if (mounted) await _load();
  }

  Future<void> _openGoal() async {
    final goal = await perform(
      context,
      () => c.client.sessionGoals(c.session.id, agent: c.session.agent),
    );
    if (!mounted || !c.valid || goal == null) return;
    await showDialog<void>(
      context: context,
      builder: (_) => _GoalDialog(controller: c, initial: goal),
    );
    if (mounted) await _load();
  }

  bool get managed =>
      c.live?.executionMode == 'codex-managed' ||
      c.live?.executionMode == 'claude-managed' && c.live?.status != 'released';
  bool get manageReady =>
      c.canControl &&
      c.host.access?.experimentalEnabled == true &&
      c.host.access?.device?.manage == true &&
      (!has(managed ? 'release' : 'adopt') ||
          c.capabilities?.allows(managed ? 'release' : 'adopt') == true) &&
      c.live?.activity != 'compacting';
  Future<void> _manage() async {
    if (!manageReady) return;
    final release = managed, revision = c.live!.revision;
    final options = await perform(
      context,
      () => c.client.managedOptions(agent: c.session.agent),
    );
    if (!mounted || !c.valid || options == null) return;
    if (!options.available) {
      setState(() => error = const ApiException('operation_unavailable'));
      return;
    }
    ManagedInspection? state;
    if (!release && c.session.agent == 'claude-code') {
      state = await perform(
        context,
        () => c.client.managedInspect(c.session.id, agent: c.session.agent),
      );
      if (!mounted || !c.valid || state == null) return;
      if (state.sessionId != c.session.id ||
          state.handoffFingerprint?.isNotEmpty != true) {
        setState(() => error = const ApiException('operation_unavailable'));
        return;
      }
    }
    final s = AdvancedStrings.of(context);
    final confirmed = await confirmAction(
      context,
      s(release ? 'release' : 'adopt'),
      s(release ? 'releaseHint' : 'handoffConfirm'),
    );
    if (!mounted ||
        !confirmed ||
        !manageReady ||
        c.live?.revision != revision ||
        managed != release) {
      return;
    }
    final result = await perform(
      context,
      () => c.run(
        (ctx) => c.client.managedAction(
          release ? 'release' : 'adopt',
          agent: c.session.agent,
          sessionId: c.session.id,
          expectedRevision: revision,
          handoffConfirmed: !release,
          handoffFingerprint: state?.handoffFingerprint,
        ),
      ),
    );
    if (mounted && c.valid && result != null) {
      await c.initialize();
      if (mounted) await _load();
    }
  }

  Future<void> _reconcileManaged() async {
    if (!c.valid ||
        c.acting ||
        !managed ||
        c.host.access?.device?.manage != true ||
        c.host.access?.experimentalEnabled != true ||
        !c.client.supportsControl) {
      return;
    }
    final result = await perform(context, c.reconcileManaged);
    if (!mounted || !c.valid || result == null) return;
    setState(() => managedReconciled = result.json['reconciled'] == true);
    await _load();
  }

  Widget _button(
    String action,
    String label, {
    VoidCallback? actionCallback,
    int? revision,
    bool itemEnabled = true,
  }) => OutlinedButton(
    onPressed: itemEnabled && allowed(action, revision: revision)
        ? actionCallback ?? () => _run(action, revision: revision)
        : null,
    child: Text(label),
  );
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
  Widget build(BuildContext context) {
    final s = AdvancedStrings.of(context), q = queue;
    final session =
        c.host.catalog?.sessions
            .where((item) => item.id == c.session.id)
            .firstOrNull ??
        c.session;
    bool pendingItem(QueueItem item) =>
        item.status == 'pending' &&
        (c.session.agent == 'codex' || item.json['status'] == 'pending');
    final pending = q?.items.where(pendingItem).toList() ?? <QueueItem>[];
    final queueFresh =
        queueRevision != null && queueRevision == c.live?.revision;
    return Scaffold(
      appBar: LiquidGlassNavigationBar(
        title: s('controls'),
        leading: [
          LiquidGlassAction(
            id: 'back',
            label: MaterialLocalizations.of(context).backButtonTooltip,
            icon: Icons.arrow_back_ios_new,
            sfSymbol: 'chevron.left',
            onPressed: () => Navigator.maybePop(context),
          ),
        ],
        actions: [
          LiquidGlassAction(
            id: 'refresh',
            onPressed: loading || !c.valid ? null : _load,
            label: s('refresh'),
            icon: Icons.refresh,
            sfSymbol: 'arrow.clockwise',
          ),
        ],
      ),
      body: !c.valid
          ? EmptyState(icon: Icons.link_off, message: s('hostChanged'))
          : !supported || !c.client.supportsControl
          ? EmptyState(icon: Icons.visibility_outlined, message: s('readOnly'))
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                if (loading || c.acting) const LinearProgressIndicator(),
                if (error != null) ErrorNotice(error!, retry: _load),
                if (c.error != null) ErrorNotice(c.error!),
                if (c.pending.isNotEmpty)
                  _section(s('pendingRequests'), [
                    Text(s('pendingHint')),
                    TextButton(
                      onPressed: c.acting
                          ? null
                          : () => perform(context, c.reconcile),
                      child: Text(s('reconcile')),
                    ),
                  ]),
                _section(s('details'), [
                  Text(session.title),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      if (has('rename'))
                        _button(
                          'rename',
                          s('rename'),
                          actionCallback: () => _textAction(
                            'rename',
                            s('rename'),
                            initial: session.title,
                          ),
                        ),
                      if (has(session.archived ? 'unarchive' : 'archive'))
                        _button(
                          session.archived ? 'unarchive' : 'archive',
                          s(session.archived ? 'unarchive' : 'archive'),
                          actionCallback: () async {
                            final action = session.archived
                                ? 'unarchive'
                                : 'archive';
                            if (action == 'archive' &&
                                !await confirmAction(
                                  context,
                                  s('archive'),
                                  s('archiveHint'),
                                )) {
                              return;
                            }
                            if (mounted) await _run(action);
                          },
                        ),
                      if (has('fork')) _button('fork', s('fork')),
                      if (has('steer'))
                        _button(
                          'steer',
                          s('steer'),
                          actionCallback: () =>
                              _textAction('steer', s('steer')),
                        ),
                    ],
                  ),
                ]),
                _section(s('settings'), [
                  if (c.effectiveSettings?.current.modelId != null)
                    Text(c.effectiveSettings!.current.modelId!),
                  if (c.session.agent == 'codex' ||
                      has('settings-state') ||
                      has('settings'))
                    TextButton(
                      onPressed: loading || !c.valid ? null : _openSettings,
                      child: Text(s('settings')),
                    )
                  else
                    Text(s('unsupported')),
                ]),
                if (c.session.agent == 'codex' ||
                    [
                      'goal',
                      'goal-set',
                      'goal-pause',
                      'goal-resume',
                      'goal-clear',
                    ].any(has))
                  _section(s('goals'), [
                    if (c.live?.goal != null) ...[
                      Text(c.live!.goal!.objective),
                      Text(s(c.live!.goal!.status)),
                    ],
                    TextButton(
                      onPressed: loading || !c.valid ? null : _openGoal,
                      child: Text(s('goals')),
                    ),
                  ]),
                if (queueReadable)
                  _section(s('queue'), [
                    if (q?.requiresResume == true)
                      Text(s('queueRecovery'))
                    else if (q?.paused == true)
                      Text(s('queuePaused')),
                    if (q != null && q.items.isEmpty) Text(s('empty')),
                    if (q != null && !queueFresh) Text(s('staleDraft')),
                    if (q != null)
                      for (final item in q.items)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 8),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Text(item.text, softWrap: true),
                              Text(
                                s(item.status),
                                style: Theme.of(context).textTheme.bodySmall,
                              ),
                              if (item.hasAttachments)
                                Text(s('queueAttachments')),
                              Wrap(
                                spacing: 8,
                                children: [
                                  _button(
                                    'queue-update',
                                    s('edit'),
                                    revision: queueRevision,
                                    itemEnabled:
                                        queueFresh &&
                                        pendingItem(item) &&
                                        !item.hasAttachments &&
                                        item.attachmentIds.isEmpty,
                                    actionCallback: () => _textAction(
                                      'queue-update',
                                      s('edit'),
                                      initial: item.text,
                                      item: item,
                                    ),
                                  ),
                                  _button(
                                    'queue-delete',
                                    s('remove'),
                                    revision: queueRevision,
                                    itemEnabled:
                                        queueFresh && pendingItem(item),
                                    actionCallback: () async {
                                      final revision = queueRevision;
                                      if (await confirmAction(
                                            context,
                                            s('remove'),
                                            s('deleteQueueHint'),
                                          ) &&
                                          mounted) {
                                        await _run(
                                          'queue-delete',
                                          revision: revision,
                                          parameters: {
                                            'queuedSubmissionId': item.id,
                                          },
                                        );
                                      }
                                    },
                                  ),
                                  if (pending.indexWhere(
                                        (v) => v.id == item.id,
                                      ) >
                                      0)
                                    _button(
                                      'queue-reorder',
                                      s('moveUp'),
                                      revision: queueRevision,
                                      itemEnabled: queueFresh,
                                      actionCallback: () {
                                        final ids = pending
                                                .map((v) => v.id)
                                                .toList(),
                                            index = pending.indexWhere(
                                              (v) => v.id == item.id,
                                            );
                                        final previous = ids[index - 1];
                                        ids[index - 1] = ids[index];
                                        ids[index] = previous;
                                        _run(
                                          'queue-reorder',
                                          revision: queueRevision,
                                          parameters: {
                                            'queuedSubmissionIds': ids,
                                          },
                                        );
                                      },
                                    ),
                                ],
                              ),
                            ],
                          ),
                        ),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        _button(
                          'queue-add',
                          s('addQueue'),
                          actionCallback: () =>
                              _textAction('queue-add', s('addQueue')),
                        ),
                        if (c.session.agent == 'codex' &&
                            q?.items.isNotEmpty == true)
                          _button(
                            'queue-start',
                            s('start'),
                            itemEnabled: queueFresh && c.live?.status == 'idle',
                            revision: queueRevision,
                          ),
                        if (c.session.agent == 'claude-code' &&
                            q != null &&
                            (q.paused ||
                                q.requiresResume ||
                                q.items.isNotEmpty))
                          _button(
                            q.paused || q.requiresResume
                                ? 'queue-resume'
                                : 'queue-pause',
                            s(
                              q.paused || q.requiresResume ? 'resume' : 'pause',
                            ),
                            itemEnabled: queueFresh,
                            revision: queueRevision,
                          ),
                      ],
                    ),
                  ]),
                _section(s('ownership'), [
                  Text(s(managed ? 'managed' : 'external')),
                  if (c.host.access?.device?.manage == true &&
                      c.host.access?.experimentalEnabled == true)
                    TextButton(
                      onPressed: manageReady ? _manage : null,
                      child: Text(s(managed ? 'release' : 'adopt')),
                    ),
                  if (managed &&
                      c.host.access?.device?.manage == true &&
                      c.host.access?.experimentalEnabled == true)
                    TextButton(
                      key: const ValueKey('managed-reconcile'),
                      onPressed: c.acting ? null : _reconcileManaged,
                      child: Text(s('reconcileManaged')),
                    ),
                  if (managedReconciled != null)
                    Text(
                      s(
                        managedReconciled!
                            ? 'managedConfirmed'
                            : 'managedUnconfirmed',
                      ),
                    ),
                  if (c.session.agent == 'codex' && has('resume'))
                    _button(
                      'resume',
                      s('resume'),
                      actionCallback: () async {
                        final revision = c.live?.revision;
                        if (await confirmAction(
                              context,
                              s('resume'),
                              s('handoffConfirm'),
                            ) &&
                            mounted) {
                          await _run(
                            'resume',
                            revision: revision,
                            parameters: {'handoffConfirmed': true},
                          );
                        }
                      },
                    ),
                ]),
                ExpansionTile(
                  title: Text(s('diagnostics')),
                  children: [
                    ListTile(
                      title: Text(c.capabilities?.executionMode ?? '—'),
                      subtitle: Text(s(c.capabilities?.status ?? 'unknown')),
                    ),
                    for (final entry
                        in c.capabilities?.features.entries ??
                            <MapEntry<String, FeatureAvailability>>[])
                      if (!entry.value.available)
                        ListTile(
                          dense: true,
                          title: Text(entry.key),
                          subtitle: SelectableText(
                            entry.value.reason ?? s('unsupported'),
                          ),
                        ),
                    if (has('inspect')) _button('inspect', s('inspect')),
                    if (inspection != null)
                      Padding(
                        padding: const EdgeInsets.all(16),
                        child: SelectableText(
                          const JsonEncoder.withIndent(
                            '  ',
                          ).convert(inspection),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 32),
              ],
            ),
    );
  }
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

class _SettingsDialog extends StatefulWidget {
  const _SettingsDialog({required this.controller, required this.initial});
  final ConversationController controller;
  final SessionSettings initial;
  @override
  State<_SettingsDialog> createState() => _SettingsDialogState();
}

class _SettingsDialogState extends State<_SettingsDialog> {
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

  Widget _select(
    String field,
    String label,
    String value,
    List<NamedOption> options,
    ValueChanged<String> change, {
    bool allowDefault = false,
  }) {
    final s = AdvancedStrings.of(context),
        choices = {for (final option in options) option.id: option.name};
    if (allowDefault) choices[''] = s('inherit');
    if (!choices.containsKey(value)) {
      choices[value] = value.isEmpty ? s('unknown') : value;
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: DropdownButtonFormField<String>(
        key: ValueKey('$field:${draft.settings.revision}:$value'),
        initialValue: value,
        isExpanded: true,
        decoration: InputDecoration(labelText: label),
        items: [
          for (final entry in choices.entries)
            DropdownMenuItem(
              value: entry.key,
              child: Text(entry.value, overflow: TextOverflow.ellipsis),
            ),
        ],
        onChanged:
            !loading &&
                draft.writable(field) &&
                advancedActionAvailable(
                  c,
                  'settings',
                  readRevision: draft.settings.revision,
                )
            ? (value) {
                if (value != null) {
                  setState(() {
                    draft.edited.add(field);
                    change(value);
                  });
                }
              }
            : null,
      ),
    );
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: c,
    builder: (context, _) {
      final s = AdvancedStrings.of(context),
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
      return AlertDialog(
        title: Text(s('settings')),
        content: SizedBox(
          width: 440,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (!c.valid)
                  Text(s('hostChanged'))
                else ...[
                  if (loading || c.acting) const LinearProgressIndicator(),
                  if (error != null) ErrorNotice(error!),
                  if (!settings.available) Text(s('unsupported')),
                  if (stale) Text(s('staleDraft')),
                  if (c.live?.status != 'idle') Text(s('settingsWhileRunning')),
                  if (settings.applicationStatus == 'pending')
                    Text(s('settingsPending')),
                  if (settings.applicationStatus == 'unknown')
                    Text(s('settingsUnknown')),
                  const SizedBox(height: 12),
                  _select(
                    'model',
                    s('model'),
                    draft.model,
                    options.models,
                    draft.setModel,
                    allowDefault: true,
                  ),
                  _select(
                    'effort',
                    s('effort'),
                    draft.effort,
                    [
                      for (final v in draft.modelOption?.efforts ?? <String>[])
                        NamedOption.fromJson({'id': v}),
                    ],
                    (v) => draft.effort = v,
                    allowDefault: draft.claude,
                  ),
                  if (draft.claude)
                    _select(
                      'permissionMode',
                      s('permission'),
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
                      'mode',
                      s('mode'),
                      draft.mode,
                      options.collaborationModes
                          .where((v) => {'default', 'plan'}.contains(v.id))
                          .toList(),
                      (v) => draft.mode = v,
                    ),
                    _select(
                      'serviceTier',
                      s('serviceTier'),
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
                    _select(
                      'policy',
                      s('policy'),
                      draft.policy,
                      options.policies,
                      (v) => draft.policy = v,
                    ),
                  ],
                ],
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(s('close')),
          ),
          TextButton(
            onPressed: loading || !c.valid ? null : _reload,
            child: Text(s('reloadDraft')),
          ),
          if (draft.writable('restoreDefaults'))
            TextButton(
              onPressed: canSave ? () => _save(restore: true) : null,
              child: Text(s('restoreDefaults')),
            ),
          FilledButton(
            onPressed: canSave && draft.parameters().isNotEmpty ? _save : null,
            child: Text(s('save')),
          ),
        ],
      );
    },
  );
}

class _GoalDialog extends StatefulWidget {
  const _GoalDialog({required this.controller, required this.initial});
  final ConversationController controller;
  final SessionGoalState initial;
  @override
  State<_GoalDialog> createState() => _GoalDialogState();
}

class _GoalDialogState extends State<_GoalDialog> {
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
          AdvancedStrings.of(context)('clear'),
          AdvancedStrings.of(context)('clearGoalHint'),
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
      final s = AdvancedStrings.of(context),
          parsed = int.tryParse(budget.text.trim());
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
      return AlertDialog(
        title: Text(s('goals')),
        content: SizedBox(
          width: 440,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (loading || c.acting) const LinearProgressIndicator(),
                if (!c.valid)
                  Text(s('hostChanged'))
                else ...[
                  if (error != null) ErrorNotice(error!),
                  if (!goal.available) Text(s('unsupported')),
                  if (goal.revision != c.live?.revision) Text(s('staleDraft')),
                  if (goal.goal != null) ...[
                    Text(s(goal.goal!.status)),
                    if (goal.goal!.tokensUsed != null)
                      Text('${s('tokensUsed')}: ${goal.goal!.tokensUsed}'),
                  ],
                  const SizedBox(height: 12),
                  TextField(
                    controller: objective,
                    enabled: enabled('set'),
                    minLines: 3,
                    maxLines: 8,
                    decoration: InputDecoration(labelText: s('objective')),
                    onChanged: (_) => setState(() {}),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: budget,
                    enabled: enabled('set'),
                    keyboardType: TextInputType.number,
                    decoration: InputDecoration(
                      labelText: s('tokenBudget'),
                      errorText: validBudget ? null : s('positiveInteger'),
                    ),
                    onChanged: (_) => setState(() {}),
                  ),
                ],
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(s('close')),
          ),
          TextButton(
            onPressed: loading || !c.valid ? null : _reload,
            child: Text(s('reloadDraft')),
          ),
          if (goal.goal != null)
            TextButton(
              onPressed: enabled('clear') ? () => _run('clear') : null,
              child: Text(s('clear')),
            ),
          if (paused)
            TextButton(
              onPressed: enabled('resume') ? () => _run('resume') : null,
              child: Text(s('resume')),
            )
          else if (goal.goal?.status == 'active')
            TextButton(
              onPressed: enabled('pause') ? () => _run('pause') : null,
              child: Text(s('pause')),
            ),
          FilledButton(
            onPressed:
                enabled('set') &&
                    objective.text.trim().isNotEmpty &&
                    validBudget
                ? () => _run('set')
                : null,
            child: Text(s('save')),
          ),
        ],
      );
    },
  );
}
