import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/conversations/chat_composer.dart';
import 'package:agentkib_remote/conversations/composer_attachments.dart';
import 'package:agentkib_remote/conversations/conversation_screen.dart';
import 'package:agentkib_remote/conversations/conversation_state_store.dart';
import 'package:agentkib_remote/core/strings.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:agentkib_remote/ui/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';
import 'support/images.dart';
import 'support/real_io.dart';

/// Builds a valid, decodable solid-color RGB PNG of [width] × [height] using
/// pure Dart `zlib` compression so image decode tests run fast without assets.
Uint8List _realSolidPng(int width, int height) {
  int crc32(List<int> data) {
    var crc = 0xFFFFFFFF;
    for (final b in data) {
      crc ^= b;
      for (var i = 0; i < 8; i++) {
        crc = (crc & 1) != 0 ? (crc >>> 1) ^ 0xEDB88320 : (crc >>> 1);
      }
    }
    return crc ^ 0xFFFFFFFF;
  }

  List<int> be32(int v) => [
    (v >> 24) & 0xff,
    (v >> 16) & 0xff,
    (v >> 8) & 0xff,
    v & 0xff,
  ];

  List<int> chunk(String type, List<int> data) {
    final typeBytes = ascii.encode(type);
    final body = [...typeBytes, ...data];
    return [...be32(data.length), ...body, ...be32(crc32(body))];
  }

  final ihdr = [...be32(width), ...be32(height), 8, 2, 0, 0, 0];
  final rowLen = 1 + width * 3;
  final raw = Uint8List(rowLen * height);
  for (var y = 0; y < height; y++) {
    final offset = y * rowLen;
    raw[offset] = 0; // filter none
    for (var x = 0; x < width; x++) {
      raw[offset + 1 + x * 3] = 40;
      raw[offset + 2 + x * 3] = 140;
      raw[offset + 3 + x * 3] = 220;
    }
  }
  final idat = zlib.encode(raw);
  return Uint8List.fromList([
    0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
    ...chunk('IHDR', ihdr),
    ...chunk('IDAT', idat),
    ...chunk('IEND', const []),
  ]);
}

class _UploadTestClient extends FakeHostClient {
  _UploadTestClient(super.connection);

  Future<UploadedAttachment> Function(
    String name,
    String mime,
    CancellationToken? cancellation,
    void Function(int sent, int total)? onProgress,
  )?
  onUpload;

  @override
  Future<SessionCapabilities> sessionCapabilities(
    String sessionId, {
    String? agent,
  }) async => SessionCapabilities.fromJson({
    'sessionId': sessionId,
    'agent': agent ?? 'codex',
    'features': {
      'attachments': {
        'available': true,
        'allowsImageAttachment': true,
        'allowsFileAttachment': true,
      },
      'send': {'available': true},
    },
  });

  @override
  Future<LiveState> live(String sessionId) async =>
      LiveState.fromJson({...idleLive().json, 'sessionId': sessionId});

  @override
  Future<UploadedAttachment> uploadAttachment(
    String sessionId, {
    required String name,
    required String mime,
    List<int>? bytes,
    Stream<List<int>>? stream,
    int? length,
    CancellationToken? cancellation,
    void Function(int sent, int total)? onProgress,
  }) async {
    if (stream != null) await stream.drain<void>();
    if (onUpload != null) {
      return onUpload!(name, mime, cancellation, onProgress);
    }
    return UploadedAttachment.fromJson({
      'id': 'att-$name',
      'name': name,
      'mime': mime,
      'size': length ?? bytes?.length ?? 0,
      'version': '1',
    });
  }
}

void main() {
  group('NEON-13 / NEON-15 3b attachment classification & 32 KiB / .env guards', () {
    test(
      '.env files (including middle .env. segments matching desktop #438) are icon-only and never read content',
      () async {
        final dir = Directory.systemTemp.createTempSync('neon13-env');
        addTearDown(() => dir.deleteSync(recursive: true));

        for (final name in [
          '.env',
          '.env.local',
          '.env.production',
          'service.env',
          'CONFIG.ENV',
          'secrets.env.yaml',
          'app.env.json',
          'config.env.txt',
        ]) {
          expect(isEnvAttachmentFile(name), isTrue, reason: name);
          final cls = classifyAttachmentFile(name, 'text/plain');
          expect(cls.previewMode, AttachmentPreviewMode.icon, reason: name);
          expect(cls.badge, 'ENV', reason: name);

          final bytes = Uint8List.fromList(
            utf8.encode('SAMPLE_LINE=placeholder\n'),
          );
          expect(
            buildAttachmentContentPreviewFromBytes(
              bytes,
              name: name,
              mime: 'text/plain',
            ),
            isNull,
            reason: name,
          );

          final file = File('${dir.path}/$name')..writeAsBytesSync(bytes);
          expect(
            await loadAttachmentContentPreviewFromPath(
              file.path,
              name: name,
              mime: 'text/plain',
            ),
            isNull,
            reason: name,
          );
        }
      },
    );

    test('text and CSV previews read at most 32 KiB prefix', () async {
      final dir = Directory.systemTemp.createTempSync('neon13-cap');
      addTearDown(() => dir.deleteSync(recursive: true));

      final prefix = 'line-1-visible\nline-2-visible\n';
      final filler = 'x' * (kComposerAttachmentPreviewMaxBytes + 8192);
      final tail = '\ntail-beyond-32k-never-read\n';
      final file = File('${dir.path}/notes.md')
        ..writeAsStringSync('$prefix$filler$tail');

      final preview = await loadAttachmentContentPreviewFromPath(
        file.path,
        name: 'notes.md',
        mime: 'text/markdown',
      );
      expect(preview, isA<AttachmentTextPreview>());
      final lines = (preview! as AttachmentTextPreview).lines;
      expect(lines.first, 'line-1-visible');
      expect(lines.join('\n'), isNot(contains('tail-beyond-32k')));

      // CSV parses quoted cells into miniature table preview.
      final csvBytes = Uint8List.fromList(
        utf8.encode('Region,Q1,Q2\n"North, East",120,145\nSouth,98,112\n'),
      );
      final csvPreview = buildAttachmentContentPreviewFromBytes(
        csvBytes,
        name: 'metrics.csv',
        mime: 'text/csv',
      );
      expect(csvPreview, isA<AttachmentTablePreview>());
      final rows = (csvPreview! as AttachmentTablePreview).rows;
      expect(rows.first, ['Region', 'Q1', 'Q2']);
      expect(rows[1][0], 'North, East');
    });

    test('filename split keeps extension for middle truncation', () {
      expect(
        splitAttachmentFilename('quarterly-revenue-report-2026.csv'),
        (stem: 'quarterly-revenue-report-2026', ext: '.csv'),
      );
      expect(
        splitAttachmentFilename('README'),
        (stem: 'README', ext: ''),
      );
      expect(
        splitAttachmentFilename('.env'),
        (stem: '.env', ext: ''),
      );
      expect(
        splitAttachmentFilename('.env.local'),
        (stem: '.env.local', ext: ''),
      );
      expect(
        splitAttachmentFilename('secrets.env.yaml'),
        (stem: 'secrets.env', ext: '.yaml'),
      );
    });
  });

  group('NEON-13 / NEON-15 3b composer attachment cards UI', () {
    testWidgets(
      'renders mixed cards (image, CSV table, text, PDF, .env icon-only) in a single horizontal row without growing composer height',
      (tester) async {
        final text = TextEditingController();
        addTearDown(text.dispose);

        final imageBytes = Uint8List.fromList(png(64, 64));
        final csvPreview = buildAttachmentContentPreviewFromBytes(
          Uint8List.fromList(
            utf8.encode('Item,Qty,Price\nApple,3,4.5\nPear,2,3.0\n'),
          ),
          name: 'quarterly-summary.csv',
          mime: 'text/csv',
        );
        final codePreview = buildAttachmentContentPreviewFromBytes(
          Uint8List.fromList(
            utf8.encode(
              'export function sum(a: number, b: number) {\n  return a + b;\n}\n',
            ),
          ),
          name: 'calculator.ts',
          mime: 'text/typescript',
        );
        final envPreview = buildAttachmentContentPreviewFromBytes(
          Uint8List.fromList(utf8.encode('PLACEHOLDER_VALUE=123\n')),
          name: 'secrets.env.yaml',
          mime: 'application/x-yaml',
        );
        expect(envPreview, isNull);

        Widget buildComposer(List<ComposerAttachment> items) => MaterialApp(
          locale: const Locale('zh'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: buildAppTheme(Brightness.light),
          home: Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: ChatComposer(
                  text: text,
                  hint: '发消息',
                  enabled: true,
                  attachments: items,
                  onChanged: (_) {},
                  onSend: (_) {},
                ),
              ),
            ),
          ),
        );

        final oneCard = [
          ComposerAttachment(
            keyId: 'img-1',
            label: 'mockup.png',
            mime: 'image/png',
            icon: Icons.image_outlined,
            previewBytes: imageBytes,
            onRemove: () {},
          ),
        ];
        await tester.pumpWidget(buildComposer(oneCard));
        await tester.pumpAndSettle();
        final heightOne = tester.getSize(
          find.byKey(const ValueKey('composer-surface')),
        ).height;

        final manyCards = [
          ...oneCard,
          ComposerAttachment(
            keyId: 'csv-1',
            label: 'quarterly-summary.csv',
            mime: 'text/csv',
            icon: Icons.insert_drive_file_outlined,
            contentPreview: csvPreview,
            onRemove: () {},
          ),
          ComposerAttachment(
            keyId: 'code-1',
            label: 'calculator.ts',
            mime: 'text/typescript',
            icon: Icons.insert_drive_file_outlined,
            contentPreview: codePreview,
            onRemove: () {},
          ),
          ComposerAttachment(
            keyId: 'pdf-1',
            label: 'architecture-specification-v2.pdf',
            mime: 'application/pdf',
            icon: Icons.insert_drive_file_outlined,
            onRemove: () {},
          ),
          ComposerAttachment(
            keyId: 'env-1',
            label: 'secrets.env.yaml',
            mime: 'application/x-yaml',
            icon: Icons.insert_drive_file_outlined,
            contentPreview: envPreview,
            onRemove: () {},
          ),
          ComposerAttachment(
            keyId: 'zip-1',
            label: 'bundle-artifacts.zip',
            mime: 'application/zip',
            icon: Icons.insert_drive_file_outlined,
            onRemove: () {},
          ),
        ];

        await tester.pumpWidget(buildComposer(manyCards));
        await tester.pumpAndSettle();

        final heightMany = tester.getSize(
          find.byKey(const ValueKey('composer-surface')),
        ).height;
        expect(heightMany, closeTo(heightOne, 0.5));
        expect(
          find.byKey(const ValueKey('attachment-preview-image')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('attachment-preview-table')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('attachment-preview-text')),
          findsOneWidget,
        );
        expect(find.text('PDF'), findsOneWidget);
        expect(find.text('.pdf'), findsOneWidget);
        expect(find.textContaining('PLACEHOLDER_VALUE'), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'uploading overlay appears after 300ms delay on card, failed card offers inline retry, and sending dims non-removable X',
      (tester) async {
        final text = TextEditingController();
        addTearDown(text.dispose);
        var retried = 0;
        var removed = 0;

        await tester.pumpWidget(
          MaterialApp(
            locale: const Locale('zh'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: buildAppTheme(Brightness.light),
            home: Scaffold(
              body: ChatComposer(
                text: text,
                hint: '发消息',
                enabled: true,
                attachments: [
                  ComposerAttachment(
                    keyId: 'up-1',
                    label: 'report.pdf',
                    mime: 'application/pdf',
                    icon: Icons.insert_drive_file_outlined,
                    uploading: true,
                    progress: 0.4,
                    onRemove: () => removed++,
                  ),
                  ComposerAttachment(
                    keyId: 'fail-1',
                    label: 'broken.csv',
                    mime: 'text/csv',
                    icon: Icons.insert_drive_file_outlined,
                    failed: true,
                    onRetry: () => retried++,
                    onRemove: () => removed++,
                  ),
                  const ComposerAttachment(
                    keyId: 'sending-1',
                    label: 'locked.txt',
                    mime: 'text/plain',
                    icon: Icons.insert_drive_file_outlined,
                    onRemove: null,
                    removeKey: ValueKey('locked-remove'),
                  ),
                ],
                onChanged: (_) {},
              ),
            ),
          ),
        );

        expect(
          find.byKey(const ValueKey('attachment-uploading-overlay')),
          findsNothing,
        );
        await tester.pump(const Duration(milliseconds: 350));
        expect(
          find.byKey(const ValueKey('attachment-uploading-overlay')),
          findsOneWidget,
        );
        expect(find.byType(LinearProgressIndicator), findsNothing);

        expect(
          find.byKey(const ValueKey('attachment-upload-failed')),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const ValueKey('attachment-retry')));
        expect(retried, 1);

        await tester.tap(find.byKey(const ValueKey('locked-remove')));
        expect(removed, 0);
      },
    );

    testWidgets(
      'failed card blocks sending until retried or removed, and one-shot stream failures offer removal only',
      (tester) async {
        late _UploadTestClient client;
        final host = HostRepository(
          MemorySecrets(),
          clientFactory: (connection, _, _) =>
              client = _UploadTestClient(connection),
        );
        await host.connect('https://synthetic.example.test');

        var attempt = 0;
        final firstFlight = Completer<UploadedAttachment>();
        client.onUpload = (name, mime, cancellation, onProgress) {
          attempt++;
          if (name == 'stream-only.txt') {
            return Future<UploadedAttachment>.error(
              const ApiException('upload_failed'),
            );
          }
          if (attempt == 1) {
            onProgress?.call(50, 100);
            return firstFlight.future;
          }
          return Future.value(
            UploadedAttachment.fromJson({
              'id': 'att-retried',
              'name': name,
              'mime': mime,
              'size': 24,
              'version': '1',
            }),
          );
        };

        await tester.pumpWidget(
          ProviderScope(
            overrides: [hostProvider.overrideWith((_) => host)],
            child: MaterialApp(
              locale: const Locale('zh'),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              theme: buildAppTheme(Brightness.light),
              home: ConversationScreen(session: testSession()),
            ),
          ),
        );
        await tester.pumpAndSettle();
        client.ready();
        await tester.pumpAndSettle();

        final controller = ProviderScope.containerOf(
          tester.element(find.byType(ConversationScreen)),
        ).read(conversationStateProvider).acquire(testSession());
        final payload = Uint8List.fromList(utf8.encode('colA,colB\n1,2\n'));
        final preview = buildAttachmentContentPreviewFromBytes(
          payload,
          name: 'data.csv',
          mime: 'text/csv',
        );

        await tester.enterText(find.byType(TextField), '请帮我分析这份表格');
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<LiquidGlassButton>(
                find.byKey(const ValueKey('composer-send')),
              )
              .onPressed,
          isNotNull,
        );

        final uploadFuture = controller.startUpload(
          'data.csv',
          'text/csv',
          openStream: () => Stream<List<int>>.value(payload),
          size: payload.length,
          contentPreview: preview,
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));

        expect(find.byType(LinearProgressIndicator), findsNothing);
        expect(
          find.byKey(const ValueKey('attachment-uploading-overlay')),
          findsOneWidget,
        );
        expect(controller.canSubmitDraft('send'), isFalse);

        // Fail first attempt -> failed card blocks send even with draft text!
        firstFlight.completeError(const ApiException('upload_failed'));
        expect(await uploadFuture, isFalse);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('attachment-upload-failed')),
          findsOneWidget,
        );
        expect(controller.hasFailedDraftUploads, isTrue);
        expect(controller.canSubmitDraft('send'), isFalse);
        expect(
          tester
              .widget<LiquidGlassButton>(
                find.byKey(const ValueKey('composer-send')),
              )
              .onPressed,
          isNull,
        );

        // Retry succeeds -> card turns into CSV table preview and re-enables send.
        await tester.tap(find.byKey(const ValueKey('attachment-retry')));
        await tester.pumpAndSettle();
        expect(controller.draftUploads, isEmpty);
        expect(controller.attachments, hasLength(1));
        expect(
          find.byKey(const ValueKey('attachment-preview-table')),
          findsOneWidget,
        );
        expect(controller.canSubmitDraft('send'), isTrue);
        expect(
          tester
              .widget<LiquidGlassButton>(
                find.byKey(const ValueKey('composer-send')),
              )
              .onPressed,
          isNotNull,
        );

        // One-shot stream upload fails -> shows failed card WITHOUT Retry button,
        // blocks send until user removes it.
        final streamFailed = await controller.startUpload(
          'stream-only.txt',
          'text/plain',
          stream: Stream<List<int>>.value(utf8.encode('hello')),
          size: 5,
        );
        expect(streamFailed, isFalse);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('attachment-upload-failed')),
          findsOneWidget,
        );
        expect(find.byKey(const ValueKey('attachment-retry')), findsNothing);
        expect(controller.canSubmitDraft('send'), isFalse);
        expect(
          tester
              .widget<LiquidGlassButton>(
                find.byKey(const ValueKey('composer-send')),
              )
              .onPressed,
          isNull,
        );

        // Remove the failed one-shot card -> send is unlocked again.
        controller.removeDraftUpload(controller.draftUploads.single.id);
        await tester.pumpAndSettle();
        expect(controller.hasFailedDraftUploads, isFalse);
        expect(controller.canSubmitDraft('send'), isTrue);
        expect(
          tester
              .widget<LiquidGlassButton>(
                find.byKey(const ValueKey('composer-send')),
              )
              .onPressed,
          isNotNull,
        );

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      'large image attachment decodes at card thumbnail resolution instead of original dimensions and avoids holding raw file bytes',
      (tester) async {
        final dir = Directory.systemTemp.createTempSync('neon15-large-img');
        addTearDown(() => dir.deleteSync(recursive: true));

        // Real valid 1600×1200 PNG on disk.
        final bigPng = _realSolidPng(1600, 1200);
        final imageFile = File('${dir.path}/large-photo.png')
          ..writeAsBytesSync(bigPng);

        tester.view.devicePixelRatio = 2.0;
        addTearDown(tester.view.resetDevicePixelRatio);
        final expectedMaxExtent = attachmentThumbnailDecodeExtent(2.0);
        expect(expectedMaxExtent, 168); // 84pt * 2x

        // 1) File-backed attachment card uses ResizeImage(FileImage) at card decode
        // extent, and decoding via ImageProvider yields 168×126 (not 1600×1200).
        final text = TextEditingController();
        addTearDown(text.dispose);
        await tester.pumpWidget(
          MaterialApp(
            locale: const Locale('zh'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: buildAppTheme(Brightness.light),
            home: Scaffold(
              body: ChatComposer(
                text: text,
                hint: '发消息',
                enabled: true,
                attachments: [
                  ComposerAttachment(
                    keyId: 'big-file',
                    label: 'large-photo.png',
                    mime: 'image/png',
                    icon: Icons.image_outlined,
                    previewFilePath: imageFile.path,
                    onRemove: () {},
                  ),
                ],
                onChanged: (_) {},
              ),
            ),
          ),
        );
        await tester.pump();

        final imageWidget = tester.widget<Image>(
          find.byKey(const ValueKey('attachment-preview-image')),
        );
        expect(imageWidget.image, isA<ResizeImage>());
        final resized = imageWidget.image as ResizeImage;
        expect(resized.imageProvider, isA<FileImage>());
        expect(resized.width, expectedMaxExtent);
        expect(resized.height, expectedMaxExtent);
        expect(resized.policy, ResizeImagePolicy.fit);

        // Actually resolve and inspect decoded ui.Image dimensions!
        (int, int)? decodedSize;
        final stream = resized.resolve(ImageConfiguration.empty);
        late ImageStreamListener listener;
        listener = ImageStreamListener((info, _) {
          decodedSize = (info.image.width, info.image.height);
          info.dispose();
          stream.removeListener(listener);
        });
        stream.addListener(listener);
        await settleRealIo(tester, () => decodedSize != null);
        expect(decodedSize, (168, 126));

        // 2) Memory-backed large image also decodes at card thumbnail extent
        // (168×126 at 2x DPR, never 1600×1200).
        await tester.pumpWidget(
          MaterialApp(
            locale: const Locale('zh'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: buildAppTheme(Brightness.light),
            home: Scaffold(
              body: ChatComposer(
                text: text,
                hint: '发消息',
                enabled: true,
                attachments: [
                  ComposerAttachment(
                    keyId: 'big-mem',
                    label: 'large-memory.png',
                    mime: 'image/png',
                    icon: Icons.image_outlined,
                    previewBytes: bigPng,
                    onRemove: () {},
                  ),
                ],
                onChanged: (_) {},
              ),
            ),
          ),
        );
        await tester.pump();
        final memImage = tester.widget<Image>(
          find.byKey(const ValueKey('attachment-preview-image')),
        );
        expect(memImage.image, isA<ResizeImage>());
        final memResized = memImage.image as ResizeImage;
        expect(memResized.width, expectedMaxExtent);
        expect(memResized.height, expectedMaxExtent);
        (int, int)? memDecodedSize;
        final memStream = memResized.resolve(ImageConfiguration.empty);
        late ImageStreamListener memListener;
        memListener = ImageStreamListener((info, _) {
          memDecodedSize = (info.image.width, info.image.height);
          info.dispose();
          memStream.removeListener(memListener);
        });
        memStream.addListener(memListener);
        await settleRealIo(tester, () => memDecodedSize != null);
        expect(memDecodedSize, (168, 126));

        // 3) Controller upload with previewFilePath does NOT retain raw bytes.
        late _UploadTestClient client;
        final host = HostRepository(
          MemorySecrets(),
          clientFactory: (connection, _, _) =>
              client = _UploadTestClient(connection),
        );
        await host.connect('https://synthetic.example.test');
        await tester.pumpWidget(
          ProviderScope(
            overrides: [hostProvider.overrideWith((_) => host)],
            child: MaterialApp(
              locale: const Locale('zh'),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              theme: buildAppTheme(Brightness.light),
              home: ConversationScreen(session: testSession()),
            ),
          ),
        );
        await tester.pumpAndSettle();
        client.ready();
        await tester.pumpAndSettle();

        final controller = ProviderScope.containerOf(
          tester.element(find.byType(ConversationScreen)),
        ).read(conversationStateProvider).acquire(testSession());
        final ok = await controller.startUpload(
          'large-photo.png',
          'image/png',
          openStream: () => Stream<List<int>>.value(bigPng),
          size: bigPng.length,
          previewFilePath: imageFile.path,
        );
        expect(ok, isTrue);
        expect(controller.attachmentImagePaths.values, [imageFile.path]);
        expect(controller.attachmentImagePreviews, isEmpty);

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  });
}
