import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../account/account_repository.dart';
import '../core/providers.dart';
import '../core/strings.dart';
import '../ui/settings_row.dart';
import 'push_provider.dart';

/// Alerts from computers. Turning them on asks iOS; when iOS has them off,
/// turning them on opens this app's page in Settings instead.
class PushAlertsRow extends ConsumerWidget {
  const PushAlertsRow({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = context.strings;
    final preferences = ref.watch(preferencesProvider);
    final push = ref.watch(pushProvider);
    final denied = push.device?.permission == 'denied';
    final error = push.error;
    final unavailable =
        error is AccountException &&
        (error.code == 'push_unavailable' || error.status == 404);
    return SettingsRow.toggle(
      key: const ValueKey('account-push-alerts'),
      icon: Icons.notifications_outlined,
      label: s.pushAlerts,
      subtitle: unavailable
          ? s.pushUnavailable
          : denied && preferences.pushAlerts
          ? s.pushAlertsDenied
          : s.pushAlertsHint,
      selected: preferences.pushAlerts && !denied,
      onChanged: (value) async {
        await preferences.update(pushAlerts: value);
        if (!value) return;
        if (denied) {
          unawaited(launchUrl(Uri.parse('app-settings:')));
        } else {
          await ref.read(pushProvider).enableAlerts();
        }
      },
    );
  }
}

/// Live Activities from computers, which iOS 17.2 and later can start by push.
class PushLiveActivityRow extends ConsumerWidget {
  const PushLiveActivityRow({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = context.strings;
    final preferences = ref.watch(preferencesProvider);
    final device = ref.watch(pushProvider).device;
    final unsupported = device != null && !device.liveActivitiesSupported;
    final off = device != null && !unsupported && !device.liveActivitiesEnabled;
    return SettingsRow.toggle(
      key: const ValueKey('account-push-live-activity'),
      icon: Icons.timelapse,
      label: s.pushLiveActivity,
      subtitle: unsupported
          ? s.pushLiveActivityUnsupported
          : off
          ? s.pushLiveActivityOff
          : s.pushLiveActivityHint,
      selected: preferences.pushLiveActivity && !unsupported && !off,
      onChanged: unsupported
          ? null
          : (value) async {
              await preferences.update(pushLiveActivity: value);
              if (value && off) {
                unawaited(launchUrl(Uri.parse('app-settings:')));
              }
            },
    );
  }
}
