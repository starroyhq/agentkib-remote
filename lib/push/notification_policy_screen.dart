import 'dart:async';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../account/computer_names.dart';
import '../core/providers.dart';
import '../core/strings.dart';
import '../hosts/host_repository.dart';
import '../ui/chrome.dart';
import '../ui/common.dart';
import '../ui/group.dart';
import '../ui/settings_row.dart';
import '../ui/tokens.dart';
import '../ui/toast.dart';
import 'push_provider.dart';
import 'push_settings.dart';

class NotificationPolicyScreen extends ConsumerWidget {
  const NotificationPolicyScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final host = ref.watch(hostProvider), s = context.strings;
    final preferences = ref.watch(preferencesProvider);
    final push = ref.watch(pushProvider);
    final current = host.current;
    final access = host.access;
    final client =
        access?.approved == true && access?.supportsNotificationPolicy == true
        ? host.client
        : null;
    final supportsWorkerResults =
        client != null && access?.supportsWorkerResultNotifications == true;
    final ios = defaultTargetPlatform == TargetPlatform.iOS;
    final denied = push.device?.permission == 'denied';
    // Avoid stacking a duplicate master "Notifications" toggle above the
    // per-computer toggle when alerts are already enabled and this computer
    // supports per-computer policy controls.
    final showDeviceAlertsToggle =
        ios && (client == null || denied || !preferences.pushAlerts);
    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            AppPageHeader(
              title: s.pushAlerts,
              detail: current == null ? null : context.computerName(current),
              actions: (_) => const [],
            ),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(
                  AppSpace.gutter,
                  8,
                  AppSpace.gutter,
                  40,
                ),
                children: [
                  if (showDeviceAlertsToggle) ...[
                    const AppGroup(children: [PushAlertsRow()]),
                    const SizedBox(height: AppSpace.section),
                  ],
                  _PolicyControls(
                    key: ValueKey((
                      host.generation,
                      client,
                      access?.device?.id,
                      access?.pushPolicyVersion,
                    )),
                    client: client,
                    loadingAccess: host.busy && access == null,
                    supportsWorkerResults: supportsWorkerResults,
                  ),
                  if (host.saved.isNotEmpty) ...[
                    const SizedBox(height: AppSpace.section),
                    AppGroup(
                      header: s.computers,
                      separatorIndent: SettingsRow.textInset,
                      children: [
                        for (final computer in host.saved)
                          SettingsRow(
                            key: ValueKey((
                              'notification-computer',
                              computer.address,
                            )),
                            label: context.computerName(computer),
                            icon: Icons.computer_outlined,
                            disabled: !computer.authorized,
                            trailing: computer.address == current?.address
                                ? Semantics(
                                    label: s.notificationPolicySelected,
                                    child: const Icon(Icons.check),
                                  )
                                : null,
                            onTap:
                                !computer.authorized ||
                                    computer.address == current?.address
                                ? null
                                : () => perform(
                                    context,
                                    () => host.connect(
                                      computer.address,
                                      name: computer.name,
                                    ),
                                  ),
                          ),
                      ],
                    ),
                  ],
                  if (ios) ...[
                    const SizedBox(height: AppSpace.section),
                    const AppGroup(children: [PushLiveActivityRow()]),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _PolicyControls extends StatefulWidget {
  const _PolicyControls({
    super.key,
    required this.client,
    required this.loadingAccess,
    required this.supportsWorkerResults,
  });
  final AgentKibClient? client;
  final bool loadingAccess;
  final bool supportsWorkerResults;

  @override
  State<_PolicyControls> createState() => _PolicyControlsState();
}

class _PolicyControlsState extends State<_PolicyControls>
    with WidgetsBindingObserver {
  NotificationPolicy? _policy;
  Object? _failure;
  bool _busy = false;

  bool get _editable =>
      !_busy &&
      _policy != null &&
      widget.client?.canUpdateNotificationPolicy == true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_load());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(_load());
  }

  Future<void> _load([NotificationPolicyPatch? patch]) async {
    final client = widget.client;
    if (client == null || _busy || (patch != null && !_editable)) return;
    setState(() {
      _busy = true;
      _failure = null;
    });
    NotificationPolicy? policy = _policy;
    Object? failure;
    try {
      policy = patch == null
          ? await client.notificationPolicy()
          : await client.updateNotificationPolicy(patch);
    } catch (error) {
      failure = error;
      if (patch != null &&
          error is ApiException &&
          error.controlOutcome == 'unknown') {
        // The host may have saved this update. Check its settings without replaying the write.
        try {
          policy = await client.notificationPolicy();
          failure = null;
        } catch (_) {
          policy = null;
        }
      } else if (patch == null) {
        policy = null;
      }
    }
    if (!mounted) return;
    setState(() {
      _policy = policy;
      _failure = failure;
      _busy = false;
    });
  }

  Future<void> _pickTime({required bool start}) async {
    final hours = _policy?.quietHours;
    if (!_editable || hours == null) return;
    final parts = (start ? hours.start : hours.end).split(':');
    final s = context.strings;
    final selected = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(
        hour: int.parse(parts.first),
        minute: int.parse(parts.last),
      ),
      helpText: start
          ? s.notificationPolicyQuietStart
          : s.notificationPolicyQuietEnd,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(alwaysUse24HourFormat: true),
        child: child!,
      ),
    );
    if (!mounted ||
        selected == null ||
        !_editable ||
        _policy?.quietHours != hours) {
      return;
    }
    final time =
        '${selected.hour.toString().padLeft(2, '0')}:${selected.minute.toString().padLeft(2, '0')}';
    final from = start ? time : hours.start;
    final to = start ? hours.end : time;
    if (from == to) {
      showAppToast(context, s.notificationPolicyDifferentTimes, success: false);
      return;
    }
    if (from == hours.start && to == hours.end) return;
    await _load(
      NotificationPolicyPatch(
        quietHours: NotificationQuietHours(start: from, end: to),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = context.strings, policy = _policy;
    final editable = _editable, quietHours = policy?.quietHours;
    final splitTimes =
        MediaQuery.sizeOf(context).width < 360 ||
        MediaQuery.textScalerOf(context).scale(14) > 21;
    final start = _TimeButton(
      value: quietHours?.start,
      label: s.notificationPolicyQuietStart,
      pick: editable && quietHours != null
          ? () => _pickTime(start: true)
          : null,
    );
    final end = _TimeButton(
      value: quietHours?.end,
      label: s.notificationPolicyQuietEnd,
      pick: editable && quietHours != null
          ? () => _pickTime(start: false)
          : null,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_busy || widget.loadingAccess)
          const DelayedSpinner(padding: EdgeInsets.only(bottom: 10)),
        if (_failure case final failure?)
          ErrorNotice(failure, retry: _busy ? null : () => _load()),
        AppGroup(
          header: s.notificationPolicyCategories,
          separatorIndent: SettingsRow.textInset,
          children: [
            SettingsRow.toggle(
              key: const ValueKey('host-notifications-enabled'),
              label: s.notificationPolicyEnabled,
              icon: Icons.notifications_active_outlined,
              selected: policy?.enabled ?? false,
              onChanged: editable
                  ? (value) => _load(NotificationPolicyPatch(enabled: value))
                  : null,
            ),
            for (final (category, label, icon) in [
              (
                NotificationCategory.approval,
                s.notificationPolicyApproval,
                Icons.verified_user_outlined,
              ),
              (
                NotificationCategory.question,
                s.questionKind,
                Icons.help_outline,
              ),
              (
                NotificationCategory.completed,
                s.notificationPolicyCompleted,
                Icons.check_circle_outline,
              ),
              (
                NotificationCategory.failed,
                s.notificationPolicyFailed,
                Icons.cancel_outlined,
              ),
            ])
              SettingsRow.toggle(
                key: ValueKey('host-notification-${category.name}'),
                label: label,
                icon: icon,
                selected: policy?.categories[category] ?? false,
                onChanged: editable
                    ? (value) => _load(
                        NotificationPolicyPatch(categories: {category: value}),
                      )
                    : null,
              ),
            if (widget.supportsWorkerResults)
              SettingsRow.toggle(
                key: const ValueKey('host-notification-worker-results'),
                label: s.notificationPolicyWorkerResults,
                icon: Icons.hub_outlined,
                selected: policy?.workerResults ?? false,
                onChanged: editable
                    ? (value) =>
                          _load(NotificationPolicyPatch(workerResults: value))
                    : null,
              ),
          ],
        ),
        const SizedBox(height: AppSpace.section),
        AppGroup(
          header: s.notificationPolicyTiming,
          separatorIndent: SettingsRow.textInset,
          children: [
            SettingsRow.toggle(
              key: const ValueKey('host-notifications-away'),
              label: s.notificationPolicyOnlyAway,
              icon: Icons.desktop_access_disabled_outlined,
              selected: policy?.onlyAway ?? false,
              onChanged: editable
                  ? (value) => _load(NotificationPolicyPatch(onlyAway: value))
                  : null,
            ),
            SettingsRow.toggle(
              key: const ValueKey('host-notifications-quiet'),
              label: s.notificationPolicyQuietHours,
              icon: Icons.nightlight_outlined,
              selected: quietHours != null,
              onChanged: !editable
                  ? null
                  : (value) => _load(
                      value
                          ? NotificationPolicyPatch(
                              quietHours: NotificationQuietHours(
                                start: '22:00',
                                end: '08:00',
                              ),
                            )
                          : NotificationPolicyPatch(clearQuietHours: true),
                    ),
            ),
            // Off, there is no time range to show.
            if (quietHours != null && splitTimes) ...[
              SettingsRow(
                label: s.notificationPolicyQuietStart,
                icon: Icons.schedule_outlined,
                trailing: start,
              ),
              SettingsRow(
                label: s.notificationPolicyQuietEnd,
                icon: Icons.schedule_outlined,
                trailing: end,
              ),
            ] else if (quietHours != null)
              SettingsRow(
                label: s.notificationPolicyQuietRange,
                icon: Icons.schedule_outlined,
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [start, const Text('–'), end],
                ),
              ),
          ],
        ),
      ],
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }
}

class _TimeButton extends StatelessWidget {
  const _TimeButton({
    required this.value,
    required this.label,
    required this.pick,
  });
  final String? value;
  final String label;
  final VoidCallback? pick;

  @override
  Widget build(BuildContext context) => Semantics(
    label: '$label ${value ?? ''}',
    button: true,
    enabled: pick != null,
    onTap: pick,
    excludeSemantics: true,
    child: TextButton(onPressed: pick, child: Text(value ?? '—')),
  );
}
