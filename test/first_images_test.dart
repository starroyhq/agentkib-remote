import 'dart:convert';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/conversations/conversation_screen.dart';
import 'package:agentkib_remote/core/strings.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker/image_picker.dart';

import 'support/fakes.dart';

final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==',
);

// On iOS and macOS a file's name comes from its path, as image_picker's do.
XFile _image(String name) => XFile.fromData(
  _png,
  path: '/synthetic/$name',
  mimeType: 'image/png',
  length: _png.length,
);

/// A new conversation that takes files; [failing] names an image whose
/// upload fails.
class _UploadClient extends FakeHostClient {
  _UploadClient(super.connection) {
    page = ConversationEventPage.fromJson({'events': [], 'next_cursor': null});
  }

  String? failing;
  final uploads = <String>[];

  /// What each send carried: its text, then its attachments.
  final sent = <String>[];

  @override
  Future<SessionCapabilities> sessionCapabilities(
    String sessionId, {
    String agent = 'codex',
  }) async => SessionCapabilities.fromJson({
    'sessionId': sessionId,
    'features': {
      'send': {'available': true},
      'attachments': {'available': true},
    },
  });

  @override
  Future<UploadedAttachment> uploadAttachment(
    String sessionId, {
    required String name,
    required String mime,
    List<int>? bytes,
    Stream<List<int>>? stream,
    int? length,
    void Function(int sent, int total)? onProgress,
    CancellationToken? cancellation,
  }) async {
    if (stream != null) await stream.drain<void>();
    if (name == failing) throw const ApiException('attachment-invalid');
    uploads.add(name);
    return UploadedAttachment.fromJson({
      'id': 'attachment-$name',
      'name': name,
      'mime': mime,
      'size': length ?? 0,
      'version': '1',
    });
  }

  @override
  Future<ControlResult> send(
    ControlContext context, {
    String text = '',
    List<String> attachmentIds = const [],
    List<String> resourceIds = const [],
    List<HistoryReference> historyReferences = const [],
  }) {
    sent.add([text, ...attachmentIds].join(' | '));
    return super.send(
      context,
      text: text,
      attachmentIds: attachmentIds,
      resourceIds: resourceIds,
      historyReferences: historyReferences,
    );
  }
}

void main() {
  late _UploadClient client;

  Future<void> open(
    WidgetTester tester, {
    required String message,
    required List<XFile> images,
    String? failing,
  }) async {
    tester.view.physicalSize = const Size(393, 852);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final host = HostRepository(
      MemorySecrets(),
      clientFactory: (connection, _, _) =>
          client = _UploadClient(connection)..failing = failing,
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
          home: ConversationScreen(
            session: testSession(),
            firstMessage: message,
            firstImages: images,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    client.ready();
    await tester.pumpAndSettle();
  }

  testWidgets(
    "a new conversation's images upload, then go with its first message",
    (tester) async {
      await open(
        tester,
        message: 'Compare these',
        images: [_image('a.png'), _image('b.png')],
      );
      expect(client.uploads, ['a.png', 'b.png']);
      expect(client.sent, [
        'Compare these | attachment-a.png | attachment-b.png',
      ]);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('images go on their own when there is no message', (
    tester,
  ) async {
    await open(tester, message: '', images: [_image('only.png')]);
    expect(client.sent, [' | attachment-only.png']);
  });

  testWidgets(
    'nothing is sent when an image does not upload; failed card shows and blocks send',
    (tester) async {
      await open(
        tester,
        message: 'Compare these',
        images: [_image('a.png'), _image('b.png')],
        failing: 'b.png',
      );
      expect(client.uploads, ['a.png']);
      expect(client.sent, isEmpty);
      expect(find.text('Compare these'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('attachment-upload-failed')),
        findsOneWidget,
      );
      final sendButton = tester.widget<LiquidGlassButton>(
        find.byKey(const ValueKey('composer-send')),
      );
      expect(sendButton.onPressed, isNull);
      expect(tester.takeException(), isNull);
    },
  );
}
