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
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';
import 'support/images.dart';

class _UploadTestClient extends FakeHostClient {
  _UploadTestClient(super.connection);

  Future<UploadedAttachment> Function(
    String name,
    String mime,
    CancellationToken? cancellation,
    void Function(int sent, int total)? onProgress,
  )? onUpload;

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
  group('NEON-13 3b attachment classification & 32 KiB / .env guards', () {
    test('.env files are classified icon-only and never read content', () async {
      final dir = Directory.systemTemp.createTempSync('neon13-env');
      addTearDown(() => dir.deleteSync(recursive: true));

      for (final name in [
        '.env',
        '.env.local',
        '.env.production',
        'service.env',
        'CONFIG.ENV',
      ]) {
        expect(isEnvAttachmentFile(name), isTrue, reason: name);
        final cls = classifyAttachmentFile(name, 'text/plain');
        expect(cls.previewMode, AttachmentPreviewMode.icon, reason: name);
        expect(cls.badge, 'ENV', reason: name);

        final bytes = Uint8List.fromList(utf8.encode('SAMPLE_LINE=placeholder\n'));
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
    });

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
    });
  });

  group('NEON-13 3b composer attachment cards UI', () {
    testWidgets(
      'renders mixed cards (image, CSV table, text, PDF, .env icon-only) in a single horizontal row without growing composer height',
      (tester) async {
        final text = TextEditingController();
        addTearDown(text.dispose);

        final imageBytes = Uint8List.fromList(png(64, 64));
        final csvPreview = buildAttachmentContentPreviewFromBytes(
          Uint8List.fromList(utf8.encode('Item,Qty,Price\nApple,3,4.5\nPear,2,3.0\n')),
          name: 'quarterly-summary.csv',
          mime: 'text/csv',
        );
        final codePreview = buildAttachmentContentPreviewFromBytes(
          Uint8List.fromList(utf8.encode('export function sum(a: number, b: number) {\n  return a + b;\n}\n')),
          name: 'calculator.ts',
          mime: 'text/typescript',
        );
        // .env deliberately produces null preview even when content exists.
        final envPreview = buildAttachmentContentPreviewFromBytes(
          Uint8List.fromList(utf8.encode('PLACEHOLDER_VALUE=123\n')),
          name: '.env.local',
          mime: 'text/plain',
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
            label: '.env.local',
            mime: 'text/plain',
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
        expect(find.byKey(const ValueKey('attachment-preview-image')), findsOneWidget);
        expect(find.byKey(const ValueKey('attachment-preview-table')), findsOneWidget);
        expect(find.byKey(const ValueKey('attachment-preview-text')), findsOneWidget);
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

        // Before 300ms delay, spinner stays quiet.
        expect(
          find.byKey(const ValueKey('attachment-uploading-overlay')),
          findsNothing,
        );
        // After 300ms, circular progress overlay appears on card (no LinearProgressIndicator).
        await tester.pump(const Duration(milliseconds: 350));
        expect(
          find.byKey(const ValueKey('attachment-uploading-overlay')),
          findsOneWidget,
        );
        expect(find.byType(LinearProgressIndicator), findsNothing);

        // Failed card shows inline failure + retry button.
        expect(
          find.byKey(const ValueKey('attachment-upload-failed')),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const ValueKey('attachment-retry')));
        expect(retried, 1);

        // Sending card has disabled (dimmed) remove badge that ignores taps.
        await tester.tap(find.byKey(const ValueKey('locked-remove')));
        expect(removed, 0);
      },
    );

    testWidgets(
      'controller startUpload -> failed card -> retryDraftUpload transitions cleanly into ConversationScreen composer without separate progress bar',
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

        final uploadFuture = controller.startUpload(
          'data.csv',
          'text/csv',
          () => Stream<List<int>>.value(payload),
          payload.length,
          contentPreview: preview,
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));

        // Progress overlay is drawn on the card, NEVER a separate LinearProgressIndicator!
        expect(find.byType(LinearProgressIndicator), findsNothing);
        expect(
          find.byKey(const ValueKey('attachment-uploading-overlay')),
          findsOneWidget,
        );
        expect(controller.canSubmitDraft('send'), isFalse);

        // Fail first attempt -> failed card stays with inline Retry button.
        firstFlight.completeError(const ApiException('upload_failed'));
        expect(await uploadFuture, isFalse);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('attachment-upload-failed')),
          findsOneWidget,
        );

        // Tap Retry -> succeeds and turns into uploaded CSV table preview card!
        await tester.tap(find.byKey(const ValueKey('attachment-retry')));
        await tester.pumpAndSettle();
        expect(controller.draftUploads, isEmpty);
        expect(controller.attachments, hasLength(1));
        expect(
          find.byKey(const ValueKey('attachment-preview-table')),
          findsOneWidget,
        );
        expect(controller.canSubmitDraft('send'), isTrue);

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  });
}
