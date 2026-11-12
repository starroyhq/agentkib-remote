import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/conversations/conversation_screen.dart';
import 'package:agentkib_remote/core/strings.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

/// A computer that offers no sending, for the reason it gives.
class _ReasonClient extends FakeHostClient {
  _ReasonClient(super.connection);

  /// Why sending is not offered, as the session's capabilities say.
  String? sendReason;

  @override
  Future<SessionCapabilities> sessionCapabilities(
    String sessionId, {
    String agent = 'codex',
  }) async => SessionCapabilities.fromJson({
    'sessionId': sessionId,
    'features': {
      if (sendReason != null)
        'send': {'available': false, 'reason': sendReason},
    },
  });
}

void main() {
  late _ReasonClient client;

  Future<void> open(
    WidgetTester tester,
    LiveState live, {
    String? sendReason,
  }) async {
    tester.view.physicalSize = const Size(393, 852);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final host = HostRepository(
      MemorySecrets(),
      clientFactory: (connection, _, _) => client = _ReasonClient(connection)
        ..state = live
        ..sendReason = sendReason,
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

  LiveState blocked(String? reason) => LiveState.fromJson({
    ...idleLive().json,
    'sendEnabled': false,
    'reason': ?reason,
  });

  testWidgets(
    'a conversation the computer will not take says why, not that the computer is unreachable',
    (tester) async {
      await open(tester, blocked('codex-session-directory-missing'));
      expect(
        find.text(
          "The conversation's folder no longer exists. This conversation is "
          'view only. Restore the folder, then refresh to retry',
        ),
        findsOneWidget,
      );
      expect(
        find.text('The computer cannot accept a message right now'),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('the reason may come from the send capability alone', (
    tester,
  ) async {
    await open(tester, blocked(null), sendReason: 'session-archived');
    expect(
      find.text('This conversation is archived. Unarchive it first'),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });
}
