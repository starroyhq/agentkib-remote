import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/conversations/composer_attachments.dart';
import 'package:agentkib_remote/conversations/conversation_controller.dart';
import 'package:agentkib_remote/conversations/conversation_screen.dart';
import 'package:agentkib_remote/conversations/message_images.dart';
import 'package:agentkib_remote/conversations/sent_attachments.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:agentkib_remote/l10n/app_localizations.dart';
import 'package:agentkib_remote/ui/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

class _Client extends Mock implements AgentKibClient {}

class _Host extends Mock implements HostRepository {}

class _Controller extends Mock implements ConversationController {
  @override
  bool draftSendingFor(ConversationItem item) => false;

  @override
  bool draftFailedFor(ConversationItem item) => false;
}

/// Minimal valid 1x1 PNG payload for thumbnail and full-screen preview tests.
const _png1x1Base64 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+X2dIAAAAASUVORK5CYII=';

ConversationImageData _pngData() => ConversationImageData.fromJson(const {
  'mimeType': 'image/png',
  'base64': _png1x1Base64,
});

void main() {
  late _Client client;
  late _Host host;
  late _Controller controller;

  setUp(() {
    client = _Client();
    host = _Host();
    controller = _Controller();
    when(() => host.access).thenReturn(
      Access.fromJson({
        'status': 'approved',
        'device': {'id': 'phone', 'name': 'Phone', 'files': true},
      }),
    );
    when(() => controller.client).thenReturn(client);
    when(() => controller.host).thenReturn(host);
    when(() => controller.session).thenReturn(
      SessionSummary.fromJson({
        'id': 's-1',
        'workspace_id': 'w-1',
        'agent': 'claude-code',
        'title': 'Attachments',
      }),
    );
  });

  Widget wrap(Widget child, {Locale locale = const Locale('zh')}) => MaterialApp(
    locale: locale,
    theme: buildAppTheme(Brightness.light),
    darkTheme: buildAppTheme(Brightness.dark),
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: Scaffold(
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: child,
      ),
    ),
  );

  group('formatAttachmentSize', () {
    test('matches desktop size scale and omits zero/negative values', () {
      expect(formatAttachmentSize(0), isNull);
      expect(formatAttachmentSize(-5), isNull);
      expect(formatAttachmentSize(122), '122 B');
      expect(formatAttachmentSize(1024), '1 KB');
      expect(formatAttachmentSize(1536), '1.5 KB');
      expect(formatAttachmentSize(58317), '57 KB');
      expect(formatAttachmentSize(1572864), '1.5 MB');
      expect(formatAttachmentSize(2 * 1024 * 1024 * 1024), '2 GB');
    });
  });

  group('SentAttachmentStrip and MessageCard integration', () {
    testWidgets(
      'renders all 4 states: loaded image -> preview, delayed loading skeleton, readable file card, and unavailable muted card',
      (tester) async {
        final pendingImage = Completer<ConversationImageData>();
        when(() => client.sessionImage('s-1', 'img-ready')).thenAnswer(
          (_) async => _pngData(),
        );
        when(
          () => client.sessionImage('s-1', 'img-loading'),
        ).thenAnswer((_) => pendingImage.future);

        final item = ConversationItem.fromJson({
          'id': 'msg-4-states',
          'kind': 'user-message',
          'timestamp': '2026-11-28T10:00:00Z',
          'content': '请看看这几个附件。',
          'attachment_count': 4,
          'attachments': [
            {
              'name': 'screenshot.png',
              'kind': 'image',
              'mimeType': 'image/png',
              'size': 58317,
              'available': true,
              'imageId': 'img-ready',
            },
            {
              'name': 'slow-capture.png',
              'kind': 'image',
              'mimeType': 'image/png',
              'size': 10240,
              'available': true,
              'imageId': 'img-loading',
            },
            {
              'name': 'quarterly-report.pdf',
              'kind': 'file',
              'mimeType': 'application/pdf',
              'size': 58317,
              'available': true,
            },
            {
              'name': 'older-screenshot.png',
              'kind': 'image',
              'mimeType': 'image/png',
              'size': 22802,
              'available': false,
            },
          ],
          'truncated': false,
        });

        await tester.pumpWidget(
          wrap(MessageCard(item: item, controller: controller, paneWidth: 358)),
        );
        await tester.pump();
        await tester.pump();

        // Strip sits below the user message bubble.
        final bubbleFinder = find.byKey(
          const ValueKey('user-message-bubble:msg-4-states'),
        );
        final stripFinder = find.byKey(const ValueKey('sent-attachment-strip'));
        expect(bubbleFinder, findsOneWidget);
        expect(stripFinder, findsOneWidget);
        expect(
          tester.getTopLeft(stripFinder).dy,
          greaterThan(tester.getTopLeft(bubbleFinder).dy),
        );
        // No spurious 📎 N fallback count since all 4 attachments are shown.
        expect(find.textContaining('📎'), findsNothing);

        // Card size matches ComposerAttachmentStrip.cardSize (84x84).
        final readyCard = find.byKey(
          const ValueKey('sent-attachment-state:image:img-ready'),
        );
        expect(readyCard, findsOneWidget);
        expect(
          tester.getSize(readyCard),
          const Size.square(ComposerAttachmentStrip.cardSize),
        );

        // Delayed loading skeleton: not visible before 300ms (U44), visible after.
        expect(
          find.byKey(const ValueKey('sent-attachment-skeleton:img-loading')),
          findsNothing,
        );
        await tester.pump(const Duration(milliseconds: 350));
        expect(
          find.byKey(const ValueKey('sent-attachment-skeleton:img-loading')),
          findsOneWidget,
        );

        // Readable file card shows badge, formatted size, and middle-truncated filename.
        expect(
          find.byKey(
            const ValueKey('sent-attachment-state:file:quarterly-report.pdf'),
          ),
          findsOneWidget,
        );
        expect(find.text('PDF'), findsOneWidget);
        expect(find.text('57 KB'), findsOneWidget);
        expect(find.byType(MiddleTruncatedFilename), findsNWidgets(2));

        // Unavailable attachment renders as muted file card with filename, zero fetch, zero prose.
        expect(
          find.byKey(
            const ValueKey(
              'sent-attachment-state:unavailable:older-screenshot.png',
            ),
          ),
          findsOneWidget,
        );
        expect(find.text('22 KB'), findsOneWidget);
        expect(find.textContaining('不可用'), findsNothing);
        expect(find.textContaining('已过期'), findsNothing);

        // Tapping loaded image opens existing full-screen InteractiveViewer preview.
        await tester.tap(
          find.byKey(const ValueKey('sent-attachment-tap:img-ready')),
        );
        await tester.pumpAndSettle();
        expect(find.byType(InteractiveViewer), findsOneWidget);
        expect(find.text('screenshot.png'), findsOneWidget);

        // Clean up pending future.
        pendingImage.complete(_pngData());
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      'failed image fetch shows retryable file card, never auto-retries on rebuild/scroll, and retries only on tap',
      (tester) async {
        var calls = 0;
        when(() => client.sessionImage('s-1', 'img-flaky')).thenAnswer((_) async {
          calls++;
          if (calls == 1) {
            throw const ApiException('request_timeout', statusCode: 504);
          }
          return _pngData();
        });

        final item = ConversationItem.fromJson({
          'id': 'msg-retry',
          'kind': 'user-message',
          'content': '重试图片',
          'attachment_count': 1,
          'attachments': [
            {
              'name': 'flaky-shot.png',
              'kind': 'image',
              'mimeType': 'image/png',
              'size': 4096,
              'available': true,
              'imageId': 'img-flaky',
            },
          ],
          'truncated': false,
        });

        await tester.pumpWidget(
          wrap(MessageCard(item: item, controller: controller, paneWidth: 358)),
        );
        await tester.pump();
        await tester.pump();

        expect(calls, 1);
        expect(
          find.byKey(const ValueKey('sent-attachment-state:retry:img-flaky')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('sent-attachment-retry:img-flaky')),
          findsOneWidget,
        );
        expect(find.text('重试'), findsOneWidget);

        // Simulating scroll off-screen and back on-screen (unmount + remount):
        // must NOT automatically re-fetch!
        await tester.pumpWidget(wrap(const SizedBox.shrink()));
        await tester.pumpWidget(
          wrap(MessageCard(item: item, controller: controller, paneWidth: 358)),
        );
        await tester.pump();
        await tester.pump();
        expect(calls, 1);
        expect(
          find.byKey(const ValueKey('sent-attachment-state:retry:img-flaky')),
          findsOneWidget,
        );

        // Explicit user tap retries and loads the image thumbnail.
        await tester.tap(
          find.byKey(const ValueKey('sent-attachment-tap:img-flaky')),
        );
        await tester.pump();
        await tester.pump();
        expect(calls, 2);
        expect(
          find.byKey(const ValueKey('sent-attachment-state:image:img-flaky')),
          findsOneWidget,
        );

        // Invalidating cache clears resolved bytes for that client.
        MessageImageStore.invalidate(client);
        expect(
          MessageImageStore.of(client).cachedBytes('s-1', 'img-flaky'),
          isNull,
        );
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      'attachment-only user message renders no empty bubble and aligns strip right',
      (tester) async {
        when(() => client.sessionImage('s-1', 'img-only')).thenAnswer(
          (_) async => _pngData(),
        );
        final item = ConversationItem.fromJson({
          'id': 'msg-attach-only',
          'kind': 'user-message',
          'content': '   ',
          'attachment_count': 2,
          'attachments': [
            {
              'name': 'only-photo.png',
              'kind': 'image',
              'mimeType': 'image/png',
              'size': 20480,
              'available': true,
              'imageId': 'img-only',
            },
            {
              'name': 'notes.txt',
              'kind': 'file',
              'mimeType': 'text/plain',
              'size': 122,
              'available': true,
            },
          ],
          'truncated': false,
        });

        expect(isHiddenBlankMessage(item), isFalse);
        await tester.pumpWidget(
          wrap(MessageCard(item: item, controller: controller, paneWidth: 358)),
        );
        await tester.pump();
        await tester.pump();

        expect(
          find.byKey(const ValueKey('user-message-bubble:msg-attach-only')),
          findsNothing,
        );
        final strip = find.byKey(const ValueKey('sent-attachment-strip'));
        expect(strip, findsOneWidget);
        expect(tester.widget<Wrap>(strip).alignment, WrapAlignment.end);
        expect(find.text('122 B'), findsOneWidget);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      'older host without attachments keeps plain text + count, and dedupes overlapping native images without double counting',
      (tester) async {
        final raw =
            jsonDecode(
                  File(
                    'packages/agentkib_client/fixtures/conversation-sent-attachments.json',
                  ).readAsStringSync(),
                )
                as Map<String, Object?>;
        final previousEvents = ((raw['previous'] as Map)['events'] as List)
            .cast<Map<String, Object?>>();
        final legacyItem = ConversationItem.fromJson(previousEvents.single);

        await tester.pumpWidget(
          wrap(
            MessageCard(
              item: legacyItem,
              controller: controller,
              paneWidth: 358,
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byType(SentAttachmentStrip), findsNothing);
        expect(find.textContaining('请看看这张图。'), findsOneWidget);

        // Older host with native image + extra attachment count.
        when(() => client.sessionImage('s-1', 'native-1')).thenAnswer(
          (_) async => _pngData(),
        );
        final legacyWithCount = ConversationItem.fromJson({
          'id': 'legacy-count',
          'kind': 'user-message',
          'content': '旧主机消息',
          'attachment_count': 2,
          'images': [
            {'id': 'native-1', 'mimeType': 'image/png'},
          ],
          'truncated': false,
        });
        await tester.pumpWidget(
          wrap(
            MessageCard(
              item: legacyWithCount,
              controller: controller,
              paneWidth: 358,
            ),
          ),
        );
        await tester.pump();
        await tester.pump();
        expect(find.byType(MessageImages), findsOneWidget);
        expect(find.byType(SentAttachmentStrip), findsNothing);
        expect(find.text('📎 1'), findsOneWidget);

        // New host carrying BOTH native images and attachments referencing the same imageId:
        // renders only once in SentAttachmentStrip with zero duplicate MessageImages and zero 📎 count.
        when(() => client.sessionImage('s-1', 'shared-1')).thenAnswer(
          (_) async => _pngData(),
        );
        final deduped = ConversationItem.fromJson({
          'id': 'deduped-msg',
          'kind': 'user-message',
          'content': '同时带原图和结构化附件',
          'attachment_count': 2,
          'images': [
            {'id': 'shared-1', 'mimeType': 'image/png'},
          ],
          'attachments': [
            {
              'name': 'shared.png',
              'kind': 'image',
              'mimeType': 'image/png',
              'size': 8192,
              'available': true,
              'imageId': 'shared-1',
            },
            {
              'name': 'spec.md',
              'kind': 'file',
              'mimeType': 'text/markdown',
              'size': 512,
              'available': true,
            },
          ],
          'truncated': false,
        });
        await tester.pumpWidget(
          wrap(
            MessageCard(item: deduped, controller: controller, paneWidth: 358),
          ),
        );
        await tester.pump();
        await tester.pump();
        expect(find.byType(MessageImages), findsNothing);
        expect(find.byType(SentAttachmentStrip), findsOneWidget);
        expect(find.textContaining('📎'), findsNothing);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      'localized sentAttachments semantics label covers all 4 locales',
      (tester) async {
        final item = ConversationItem.fromJson({
          'id': 'msg-l10n',
          'kind': 'user-message',
          'content': 'Hi',
          'attachment_count': 1,
          'attachments': [
            {
              'name': 'log.txt',
              'kind': 'file',
              'mimeType': 'text/plain',
              'size': 122,
              'available': true,
            },
          ],
          'truncated': false,
        });
        final expected = <(Locale, String)>[
          (const Locale('zh'), '已发送的附件'),
          (
            const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'),
            '已傳送的附件',
          ),
          (const Locale('ja'), '送信済みの添付ファイル'),
          (const Locale('en'), 'Sent attachments'),
        ];
        for (final (locale, label) in expected) {
          await tester.pumpWidget(
            wrap(
              MessageCard(item: item, controller: controller, paneWidth: 358),
              locale: locale,
            ),
          );
          await tester.pump();
          expect(find.bySemanticsLabel(label), findsOneWidget);
        }
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  });
}
