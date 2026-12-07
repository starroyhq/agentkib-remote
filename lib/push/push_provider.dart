import 'dart:async';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../account/account_repository.dart';
import '../core/providers.dart';
import '../hosts/host_repository.dart';
import 'push_controller.dart';
import 'push_platform.dart';

final pushProvider = ChangeNotifierProvider<PushController>((ref) {
  final account = ref.watch(accountProvider.notifier);
  final host = ref.watch(hostProvider.notifier);
  final platform = MethodChannelPushPlatform();
  return PushController(
    platform: platform,
    activityDiagnostics: platform.readActivityDiagnostics,
    relayStartTokenPresent: account.readLiveActivityStartTokenPresence,
    preferences: ref.watch(preferencesProvider.notifier),
    apiOrigin: ref.watch(configProvider).apiOrigin,
    accountId: () => account.profile?.id,
    accountSessionGeneration: () => account.sessionGeneration,
    approve: (action) async {
      await awaitPushAccountRestoration(account);
      final owner = account.profile?.id;
      if (owner == null || account.needsReauthentication) {
        throw const ApiException(
          'access_ended',
          controlOutcome: 'not-dispatched',
        );
      }
      final session = account.sessionGeneration;
      return host.approvePushAction(
        action,
        owner: owner,
        isCurrent: () =>
            account.profile?.id == owner &&
            account.sessionGeneration == session &&
            !account.needsReauthentication,
      );
    },
    register: (registration) => account.registerPush(
      environment: registration.environment,
      bundleId: registration.bundleId,
      reportKey: registration.reportKey,
      alertToken: registration.alertToken,
      activityStartToken: registration.activityStartToken,
    ),
    unregister: account.unregisterPush,
    computer: () {
      final client = host.client, access = host.access, current = host.current;
      if (client == null || access == null || current == null) return null;
      if (!access.approved) return null;
      return PushComputer(
        address: current.address,
        access: access,
        subscribe: client.subscribePush,
        unsubscribe: client.unsubscribePush,
      );
    },
  );
});

Future<void> awaitPushAccountRestoration(AccountRepository account) async {
  if (!account.restoring || account.profile != null) return;
  final ready = Completer<void>();
  void check() {
    if ((!account.restoring || account.profile != null) && !ready.isCompleted) {
      ready.complete();
    }
  }

  account.addListener(check);
  try {
    check();
    await ready.future.timeout(const Duration(seconds: 4));
  } finally {
    account.removeListener(check);
  }
}
