import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

final _systemChanges = StreamProvider.autoDispose<bool>((ref) {
  const channel = EventChannel('ai.agentkib.remote/reduce-transparency');
  return channel.receiveBroadcastStream().cast<bool>().distinct();
});

/// The iOS preference is separate from the in-app option. Use an opaque
/// first frame while awaiting iOS so a user who opted out never sees glass.
final systemReduceTransparencyProvider = Provider.autoDispose<bool>(
  (ref) => Platform.isIOS && (ref.watch(_systemChanges).valueOrNull ?? true),
);
