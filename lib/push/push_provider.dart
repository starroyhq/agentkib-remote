import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/providers.dart';
import '../hosts/host_repository.dart';
import 'push_controller.dart';
import 'push_platform.dart';

final pushProvider = ChangeNotifierProvider<PushController>((ref) {
  final account = ref.watch(accountProvider.notifier);
  final host = ref.watch(hostProvider.notifier);
  return PushController(
    platform: MethodChannelPushPlatform(),
    preferences: ref.watch(preferencesProvider.notifier),
    apiOrigin: ref.watch(configProvider).apiOrigin,
    accountId: () => account.profile?.id,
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
