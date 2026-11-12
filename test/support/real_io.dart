import 'package:flutter_test/flutter_test.dart';

/// Lets work that reads real files finish. Widget tests run in a fake zone,
/// where a file read completes only while real time passes.
Future<void> settleRealIo(WidgetTester tester, bool Function() done) async {
  for (var turn = 0; turn < 100 && !done(); turn++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
    await tester.pump();
  }
  await tester.pumpAndSettle();
  expect(done(), isTrue, reason: 'file work did not finish');
}
