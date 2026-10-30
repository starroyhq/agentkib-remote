import 'dart:async';
import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/files/files_controller.dart';
import 'package:agentkib_remote/files/files_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'files_test_support.dart';
import 'package:agentkib_remote/l10n/app_localizations.dart';

class _WorkspaceClient extends ContentClient {
  Future<List<WorkspaceSummary>> Function()? roots;
  String? openedWorkspace;
  @override
  Future<List<WorkspaceSummary>> fileWorkspaces() async => roots == null
      ? [
          WorkspaceSummary.fromJson({
            'id': 'empty-workspace',
            'name': 'Workspace without conversations',
          }),
        ]
      : roots!();
  @override
  Future<ArtifactListing> listFiles(String workspaceId, {String? directoryId}) {
    openedWorkspace = workspaceId;
    return super.listFiles(workspaceId, directoryId: directoryId);
  }
}

void main() {
  testWidgets(
    'authorized files remain accessible when the catalog has no sessions',
    (tester) async {
      final client = _WorkspaceClient();
      final host = contentHost(client)
        ..catalog = ConversationCatalog.fromJson({
          'workspaces': [],
          'sessions': [],
        });
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: FilesScreen(host: host),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Workspace without conversations'), findsOneWidget);
      await tester.tap(find.text('Workspace without conversations'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Files'));
      await tester.pumpAndSettle();
      expect(client.openedWorkspace, 'empty-workspace');
      expect(find.text('report.txt'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      host.dispose();
    },
  );

  testWidgets(
    'a session file browser can open the complete authorized workspace list',
    (tester) async {
      final client = _WorkspaceClient();
      final host = contentHost(client);
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: FilesScreen(
            host: host,
            workspaceId: 'workspace-a',
            sessionId: 'session-a',
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.drive_file_move_outline));
      await tester.pumpAndSettle();
      expect(find.text('Workspace without conversations'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      host.dispose();
    },
  );

  test('late root lists are discarded after the host changes', () async {
    final result = Completer<List<WorkspaceSummary>>();
    final client = _WorkspaceClient()..roots = () => result.future;
    final host = contentHost(client);
    final model = FileWorkspacesController(host);
    final load = model.load();
    host.disconnect();
    result.complete([
      WorkspaceSummary.fromJson({'id': 'old', 'name': 'Old private workspace'}),
    ]);
    await load;
    expect(model.ended, isTrue);
    expect(model.workspaces, isEmpty);
    model.dispose();
    host.dispose();
  });

  test('permission revocation clears workspace names and IDs', () async {
    final client = _WorkspaceClient();
    final host = contentHost(client);
    final model = FileWorkspacesController(host);
    await model.load();
    expect(model.workspaces, hasLength(1));
    client.identity = contentAccess(files: false);
    host.synchronizeAccess();
    expect(model.ended, isTrue);
    expect(model.workspaces, isEmpty);
    model.dispose();
    host.dispose();
  });
}
