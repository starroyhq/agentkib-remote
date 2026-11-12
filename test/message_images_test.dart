import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/conversations/conversation_screen.dart';
import 'package:agentkib_remote/core/strings.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

/// A 1×1 PNG.
const _png =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==';

/// A computer whose conversation has a message with two images; the second
/// does not load while [failSecond] holds.
class _ImageClient extends FakeHostClient {
  _ImageClient(super.connection) {
    page = ConversationEventPage.fromJson({
      'events': [
        {
          'id': 'with-images',
          'kind': 'user-message',
          'content':
              'What changed here? <image name=[Image #1] path="/private/tmp/ak/1"> <image name=[Image #2] path="/private/tmp/ak/2">',
          'attachment_count': 3,
          'images': [
            {'id': 'img-1', 'name': 'before.png', 'mimeType': 'image/png'},
            {'id': 'img-2', 'mimeType': 'image/png'},
          ],
        },
      ],
      'next_cursor': null,
    });
  }

  final reads = <String>[];
  bool failSecond = true;

  @override
  Future<ConversationImageData> sessionImage(
    String sessionId,
    String imageId,
  ) async {
    reads.add(imageId);
    if (imageId == 'img-2' && failSecond) {
      throw const ApiException('image_unavailable');
    }
    return ConversationImageData.fromJson({
      'mimeType': 'image/png',
      'base64': _png,
    });
  }
}

void main() {
  late _ImageClient client;

  Future<void> open(WidgetTester tester) async {
    tester.view.physicalSize = const Size(393, 852);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final host = HostRepository(
      MemorySecrets(),
      clientFactory: (connection, _, _) => client = _ImageClient(connection),
    );
    await host.connect('https://synthetic.example.test');
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
    });
    await tester.pumpWidget(
      ProviderScope(
        overrides: [hostProvider.overrideWith((_) => host)],
        child: MaterialApp(
          locale: const Locale('en'),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(disableAnimations: true),
            child: child!,
          ),
          home: ConversationScreen(session: testSession()),
        ),
      ),
    );
    await tester.pumpAndSettle();
    client.ready();
    await tester.pumpAndSettle();
  }

  testWidgets(
    "a message's images show above it, without Codex's tags in its text",
    (tester) async {
      await open(tester);
      expect(find.byKey(const ValueKey('message-image-img-1')), findsOneWidget);
      expect(find.byKey(const ValueKey('message-image-img-2')), findsOneWidget);
      expect(find.text('What changed here?'), findsOneWidget);
      expect(find.textContaining('<image'), findsNothing);
      // Of three attachments, two are the images shown.
      expect(find.text('📎 1'), findsOneWidget);
      expect(find.bySemanticsLabel('Open before.png'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('an image that did not load is read again on tap', (
    tester,
  ) async {
    await open(tester);
    expect(
      find.bySemanticsLabel('Image did not load. Tap to try again'),
      findsOneWidget,
    );
    final failed = client.reads.where((id) => id == 'img-2').length;
    client.failSecond = false;
    await tester.tap(find.byKey(const ValueKey('message-image-img-2')));
    await tester.pumpAndSettle();
    expect(client.reads.where((id) => id == 'img-2'), hasLength(failed + 1));
    expect(find.bySemanticsLabel('Open Image'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a loaded image opens on its own page', (tester) async {
    await open(tester);
    await tester.tap(find.byKey(const ValueKey('message-image-img-1')));
    await tester.pumpAndSettle();
    expect(find.text('before.png'), findsOneWidget);
    expect(find.byType(InteractiveViewer), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
