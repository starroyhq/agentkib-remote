import 'package:integration_test/integration_test_driver.dart';

// tool/store_shots/run.mjs takes the screenshots with simctl; nothing comes
// back through the driver.
Future<void> main() => integrationDriver();
