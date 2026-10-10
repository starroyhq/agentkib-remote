import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_mobile/files/files_screen.dart';
import 'package:agentkib_mobile/history/history_search_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'files_test_support.dart';

Widget shell(
  Widget home, {
  Locale locale = const Locale('en'),
  double scale = 1,
}) => MaterialApp(
  locale: locale,
  supportedLocales: const [
    Locale('en'),
    Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hans'),
    Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'),
    Locale('ja'),
  ],
  localizationsDelegates: GlobalMaterialLocalizations.delegates,
  builder: (context, child) => MediaQuery(
    data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
    child: child!,
  ),
  home: home,
);
void main() {
  for (final locale in [
    const Locale('en'),
    const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hans'),
    const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'),
    const Locale('ja'),
  ]) {
    testWidgets('files and history render in $locale on a compact display', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final client = ContentClient();
      final host = contentHost(client);
      await tester.pumpWidget(
        shell(
          FilesScreen(
            host: host,
            workspaceId: 'workspace-a',
            sessionId: 'session-a',
          ),
          locale: locale,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('report.txt'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(
        shell(HistorySearchScreen(host: host), locale: locale),
      );
      await tester.pumpAndSettle();
      expect(find.byType(SearchBar), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      host.dispose();
    });
  }
  testWidgets(
    'history selection returns only a verified reference and clears on revocation',
    (tester) async {
      final client = ContentClient();
      final host = contentHost(client);
      HistoryReference? selected;
      await tester.pumpWidget(
        shell(
          Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () async {
                  selected = await Navigator.push<HistoryReference>(
                    context,
                    MaterialPageRoute(
                      builder: (_) => HistorySearchScreen(
                        host: host,
                        selectReference: true,
                      ),
                    ),
                  );
                },
                child: const Text('open search'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open search'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(SearchBar), 'Hello');
      // Query validation enables the action on the next rendered frame.
      await tester.pump();
      await tester.tap(find.byIcon(Icons.arrow_forward));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Synthetic conversation'));
      await tester.pumpAndSettle();
      expect(find.text(contentRecord().content), findsOneWidget);
      await tester.tap(find.text('Select all'));
      await tester.pump();
      await tester.tap(find.byIcon(Icons.format_quote));
      await tester.pumpAndSettle();
      expect(selected!.start, 0);
      expect(selected!.end, contentRecord().content.length);
      await tester.tap(find.text('open search'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(SearchBar), 'Hello');
      await tester.pump();
      await tester.tap(find.byIcon(Icons.arrow_forward));
      await tester.pumpAndSettle();
      expect(find.text('Synthetic conversation'), findsOneWidget);
      client.identity = contentAccess(approved: false);
      host.synchronizeAccess();
      await tester.pumpAndSettle();
      expect(find.text('Synthetic conversation'), findsNothing);
      expect(find.byType(SearchBar), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      host.dispose();
    },
  );
  testWidgets('file browser tolerates enlarged text on a narrow display', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final client = ContentClient();
    final host = contentHost(client);
    await tester.pumpWidget(
      shell(
        FilesScreen(
          host: host,
          workspaceId: 'workspace-a',
          sessionId: 'session-a',
        ),
        scale: 1.8,
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    host.dispose();
  });
}
