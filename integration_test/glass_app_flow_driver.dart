import 'dart:convert';
import 'dart:io';

import 'package:integration_test/integration_test_driver_extended.dart';

// Optional host-side evidence collector. Unlike writing into the App's cache,
// this retains screenshots when the integration runner uninstalls its test App.
// Enable captures with --dart-define=GLASS_APP_FLOW_SCREENSHOTS=true. Their
// converted surface is not a substitute for normal Android screencap inspection.
Future<void> main() async {
  final output = Directory(
    Platform.environment['GLASS_APP_FLOW_OUTPUT'] ?? 'build/glass-app-flow',
  );
  await output.create(recursive: true);
  await integrationDriver(
    onScreenshot: (name, bytes, [args]) async {
      if (!RegExp(r'^glass-app-flow-[a-z-]+$').hasMatch(name)) return false;
      const signature = [137, 80, 78, 71, 13, 10, 26, 10];
      if (bytes.length < signature.length) return false;
      for (var i = 0; i < signature.length; i++) {
        if (bytes[i] != signature[i]) return false;
      }
      await File('${output.path}/$name.png').writeAsBytes(bytes, flush: true);
      return true;
    },
    responseDataCallback: (data) async {
      // Screenshot bytes are already saved above; keep the report readable.
      final report = <String, dynamic>{...?data}..remove('screenshots');
      await File(
        '${output.path}/android-fallback-page-flow-report.json',
      ).writeAsString(
        '${const JsonEncoder.withIndent('  ').convert(report)}\n',
      );
    },
    writeResponseOnFailure: true,
  );
}
