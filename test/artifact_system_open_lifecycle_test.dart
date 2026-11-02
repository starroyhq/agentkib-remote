import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/files/artifact_preview_screen.dart';
import 'package:agentkib_remote/files/artifact_transport.dart';
import 'package:agentkib_remote/ui/preview_parts.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:open_filex/open_filex.dart';

import 'files_history_screen_test.dart' show shell;
import 'files_test_support.dart';

const _pathChannel = MethodChannel('plugins.flutter.io/path_provider');
const _contents = [83, 121, 110, 116, 104, 101, 116, 105, 99];

class _Transport extends ArtifactTransport {
  @override
  Future<Uint8List> download(
    Uri url, {
    required CancellationToken cancellation,
    void Function(int, int?)? progress,
  }) async => Uint8List.fromList(_contents);
}

Future<void> _startOpen(WidgetTester tester) =>
    (tester.widget<FileActionBar>(find.byType(FileActionBar)).onOpen!
        as Future<void> Function())();

Future<void> _waitForCleanup(Directory directory) async {
  for (var attempt = 0; attempt < 100; attempt++) {
    if (directory.listSync().isEmpty) return;
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

void main() {
  testWidgets(
    'leaving while the temporary path is pending removes the late copy',
    (tester) async {
      final directory = Directory.systemTemp.createTempSync(
        'agentkib-open-test-',
      );
      addTearDown(() => directory.deleteSync(recursive: true));
      late Completer<String> reply;
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          _pathChannel,
          null,
        ),
      );
      var opens = 0;
      final client = ContentClient()
        ..readTicket = (_) async => contentTicket(kind: 'download');
      final host = contentHost(client);
      addTearDown(host.dispose);
      await tester.pumpWidget(
        shell(
          ArtifactPreviewScreen(
            host: host,
            workspaceId: 'workspace-a',
            entry: contentEntry('synthetic-report', 'download'),
            transport: _Transport(),
            systemOpen: (_) async {
              opens++;
              return OpenResult();
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      late Future<void> operation;
      await tester.runAsync(() async {
        final requested = Completer<void>();
        reply = Completer<String>();
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          _pathChannel,
          (call) async {
            expect(call.method, 'getTemporaryDirectory');
            requested.complete();
            return reply.future;
          },
        );
        operation = _startOpen(tester);
        await requested.future.timeout(const Duration(seconds: 3));
      });
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(() async {
        reply.complete(directory.path);
        await operation;
        expect(directory.listSync(), isEmpty);
      });
      expect(opens, 0);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'a successful system open retains its copy only until page disposal',
    (tester) async {
      final directory = Directory.systemTemp.createTempSync(
        'agentkib-open-test-',
      );
      addTearDown(() => directory.deleteSync(recursive: true));
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        _pathChannel,
        (call) async {
          expect(call.method, 'getTemporaryDirectory');
          return directory.path;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          _pathChannel,
          null,
        ),
      );
      final openedPaths = <String>[];
      final client = ContentClient()
        ..readTicket = (_) async => contentTicket(kind: 'download');
      final host = contentHost(client);
      addTearDown(host.dispose);
      await tester.pumpWidget(
        shell(
          ArtifactPreviewScreen(
            host: host,
            workspaceId: 'workspace-a',
            entry: contentEntry('synthetic-report', 'download'),
            transport: _Transport(),
            systemOpen: (path) async {
              openedPaths.add(path);
              expect(File(path).readAsBytesSync(), _contents);
              return OpenResult();
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.runAsync(() => _startOpen(tester));
      await tester.pumpAndSettle();
      expect(openedPaths, hasLength(1));
      final file = File(openedPaths.single);
      expect(file.existsSync(), isTrue);
      expect(directory.listSync(), hasLength(1));

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(() => _waitForCleanup(directory));
      expect(file.existsSync(), isFalse);
      expect(directory.listSync(), isEmpty);
      expect(tester.takeException(), isNull);
    },
  );
}
