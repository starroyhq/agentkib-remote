import 'dart:io';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/conversations/conversation_screen.dart';
import 'package:agentkib_remote/core/strings.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';
import 'support/images.dart';
import 'support/real_io.dart';

/// A conversation that takes files.
class _UploadClient extends FakeHostClient {
  _UploadClient(super.connection);

  final uploads = <String>[];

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
    uploads.add(name);
    return UploadedAttachment.fromJson({
      'id': 'attachment-$name',
      'name': name,
      'mime': mime,
      'size': length ?? 0,
      'version': '1',
    });
  }
}

void main() {
  const channel = MethodChannel('plugins.flutter.io/image_picker');
  late _UploadClient client;

  testWidgets('several photos go up at once, and the ones scaled down say so', (
    tester,
  ) async {
    final folder = Directory.systemTemp.createTempSync('photo-upload');
    addTearDown(() => folder.deleteSync(recursive: true));
    final large = File('${folder.path}/large.jpg')
      ..writeAsBytesSync(jpeg(2048, 1536));
    final small = File('${folder.path}/small.png')
      ..writeAsBytesSync(png(800, 600));
    final calls = <MethodCall>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      calls.add(call);
      return [large.path, small.path];
    });
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        null,
      ),
    );
    tester.view.physicalSize = const Size(393, 852);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final host = HostRepository(
      MemorySecrets(),
      clientFactory: (connection, _, _) => client = _UploadClient(connection),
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

    await tester.tap(find.byKey(const ValueKey('composer-attach')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('add-photo')));
    await settleRealIo(tester, () => client.uploads.length == 2);

    expect(client.uploads, ['large.jpg', 'small.png']);
    expect(calls.single.method, 'pickMultiImage');
    expect(calls.single.arguments, containsPair('limit', 10));
    expect(
      find.byKey(const ValueKey('attachment-preview-image')),
      findsNWidgets(2),
    );
    expect(find.byKey(const ValueKey('composer-attachment-strip')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
