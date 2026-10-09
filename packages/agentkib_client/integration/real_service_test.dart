import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:agentkib_client/agentkib_client.dart';
import 'package:http/io_client.dart';
import 'package:test/test.dart';

void main() {
  test(
    'real isolated WebAccessService: TLS pair, cookies, history, SSE, control receipt and revoke',
    () async {
      final source = Platform.environment['AGENTKIB_SOURCE'];
      if (source == null || source.isEmpty) {
        fail(
          'Set AGENTKIB_SOURCE to the existing AgentKib repository with installed Node dependencies.',
        );
      }
      final harness = File(
        '../../tool/integration_host/start.mjs',
      ).absolute.path;
      final process = await Process.start('node', [harness, source]);
      final output = StreamIterator(
        process.stdout.transform(utf8.decoder).transform(const LineSplitter()),
      );
      final errors = StringBuffer();
      final stderr = process.stderr
          .transform(utf8.decoder)
          .listen(errors.write);
      addTearDown(() async {
        await process.stdin.close();
        try {
          await process.exitCode.timeout(const Duration(seconds: 5));
        } on TimeoutException {
          process.kill();
        }
        await output.cancel();
        await stderr.cancel();
      });
      final ready = await output.moveNext().timeout(
        const Duration(seconds: 30),
      );
      if (!ready) fail('Fixture exited before ready: $errors');
      final config = jsonObject(jsonDecode(output.current));
      expect(config['event'], 'ready');
      // Trust only this fixture certificate; production TLS policy is unchanged.
      final context = SecurityContext(withTrustedRoots: false)
        ..setTrustedCertificates(config['certificate'] as String);
      final credentials = MemoryCredentialStore();
      final client = AgentKibClient(
        connection: HostConnection.https(Uri.parse(config['origin'] as String)),
        httpClient: IOClient(HttpClient(context: context)),
        credentialStore: credentials,
      );
      addTearDown(client.close);
      final unpaired = await client.connect();
      expect(unpaired.status, 'unpaired');
      final paired = await client.pair(
        code: config['code'] as String,
        deviceName: 'Synthetic Dart integration',
      );
      expect(paired.approved, isTrue);
      expect(paired.experimentalEnabled, isTrue);
      expect(paired.device!.send, isTrue);
      expect(paired.device!.accessMode, 'full');
      expect(
        (await credentials.read(
          client.connection.storageKey,
        ))!.cookies.single.secure,
        isTrue,
      );
      final catalog = await client.catalog();
      expect(catalog.sessions.single.id, 'integration-session');
      final sessionId = catalog.sessions.single.id;
      final history = await client.events(sessionId);
      expect(history.events.single.content, 'Synthetic integration history');
      final live = await client.live(sessionId);
      expect(live.revision, 4);
      final readyStream = Completer<void>(),
          reply = Completer<void>(),
          revoked = Completer<void>();
      final updates = <ConversationUpdate>[];
      final subscription = client
          .watchSession(sessionId)
          .listen(
            (update) {
              updates.add(update);
              if (update.state.ready && !readyStream.isCompleted) {
                readyStream.complete();
              }
              if (update.state.items.any(
                    (v) => v.content == 'Synthetic 😀 reply',
                  ) &&
                  !reply.isCompleted) {
                reply.complete();
              }
              if (update.event.type == 'access-ended' && !revoked.isCompleted) {
                revoked.complete();
              }
            },
            onError: (Object error) {
              if (!readyStream.isCompleted) readyStream.completeError(error);
              if (!reply.isCompleted) reply.completeError(error);
            },
          );
      addTearDown(subscription.cancel);
      await readyStream.future.timeout(const Duration(seconds: 5));
      final result = await client.send(
        ControlContext.from(paired, live),
        text: 'Synthetic hello',
      );
      expect(result.accepted, isTrue);
      expect(await client.pendingControls(), isEmpty);
      final receipt = await client.receipt(result.requestId!);
      expect(receipt.found, isTrue);
      expect(receipt.operation, 'send');
      expect(receipt.status, 'accepted');
      expect(receipt.completionObserved, isFalse);
      await reply.future.timeout(const Duration(seconds: 5));
      process.stdin.writeln(jsonEncode({'operation': 'stats'}));
      expect(
        await output.moveNext().timeout(const Duration(seconds: 5)),
        isTrue,
      );
      expect(jsonObject(jsonDecode(output.current))['sendCount'], 1);
      process.stdin.writeln(
        jsonEncode({'operation': 'revoke', 'id': paired.device!.id}),
      );
      await revoked.future.timeout(const Duration(seconds: 5));
      expect(client.accessState!.status, 'ended');
      expect(updates.last.state.items, isEmpty);
      expect(await credentials.read(client.connection.storageKey), isNull);
    },
    timeout: const Timeout(Duration(seconds: 60)),
  );
}
