import 'package:agentkib_remote/push/push_platform.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'widget taps can open the inbox without a paired host identity',
    () async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const methods = MethodChannel('ai.agentkib.remote/push');
      final platform = MethodChannelPushPlatform();
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      addTearDown(() {
        debugDefaultTargetPlatformOverride = null;
        messenger.setMockMethodCallHandler(methods, null);
      });
      messenger.setMockMethodCallHandler(methods, (call) async {
        expect(call.method, 'takeOpen');
        return {'type': 'open', 'inbox': true};
      });
      final inbox = await platform.takeOpen();
      expect(inbox, isNotNull);
      expect(inbox?.device, isNull);
      expect(inbox?.sessionId, isNull);

      messenger.setMockMethodCallHandler(
        methods,
        (_) async => {'type': 'open'},
      );
      expect(await platform.takeOpen(), isNull);
    },
  );
}
