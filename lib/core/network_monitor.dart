import 'package:flutter/services.dart';

/// Events are hints to probe the authenticated host, never proof of reachability.
/// No interface addresses, Wi-Fi names or other network identifiers cross here.
class PlatformNetworkMonitor {
  static const channel = EventChannel('ai.agentkib.remote/network');

  static Stream<void> get changes =>
      channel.receiveBroadcastStream().map<void>((_) {});
}
