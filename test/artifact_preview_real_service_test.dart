import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/files/artifact_preview_bridge.dart';
import 'package:agentkib_remote/files/artifact_transport.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

void main() {
  final source = Platform.environment['AGENTKIB_SOURCE'];
  test(
    'real desktop MIME policies pass through the anonymous bridge on both routes',
    () async {
      final process = await Process.start(
        'node',
        [File('tool/integration_host/start.mjs').absolute.path, source!],
        environment: {'AGENTKIB_TEST_DIRECT': '1'},
      );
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
      expect(
        await output.moveNext().timeout(const Duration(seconds: 30)),
        true,
        reason: 'Fixture exited before ready: $errors',
      );
      // Pairing code and the temporary CA stay in this private process pipe.
      final config = jsonObject(jsonDecode(output.current));
      expect(config['event'], 'ready');
      Future<JsonMap> command(JsonMap value) async {
        process.stdin.writeln(jsonEncode(value));
        expect(
          await output.moveNext().timeout(const Duration(seconds: 5)),
          true,
        );
        final result = jsonObject(jsonDecode(output.current));
        expect(result['event'], value['operation']);
        return result;
      }

      final context = SecurityContext(withTrustedRoots: false)
        ..setTrustedCertificates(config['certificate'] as String);
      final client = AgentKibClient(
        connection: HostConnection.https(Uri.parse(config['origin'] as String)),
        credentialStore: MemoryCredentialStore(),
        enableDirectConnections: true,
        directSecurityContext: context,
        requestTimeout: const Duration(seconds: 2),
        directProbeTimeout: const Duration(milliseconds: 500),
      );
      addTearDown(client.close);
      await client.connect();
      expect(
        (await client.pair(
          code: config['code'] as String,
          deviceName: 'Synthetic preview bridge integration',
        )).approved,
        true,
      );
      await command({'operation': 'route', 'direct': true});
      await client.networkChanged();
      expect(client.routeState, ConnectionRouteState.lan);
      final entry = (await client.listFiles(
        'integration-workspace',
      )).entries.singleWhere((entry) => entry.name == 'preview.html');
      final ticket = await client.artifactTicket(
        'integration-workspace',
        entry.id,
        expectedRevision: entry.revision,
      );
      expect(ticket.sourceRevision, entry.revision);
      expect(
        ticket.manifest!.map((file) => file.path),
        containsAll(['preview.html', 'app.js', 'style.css']),
      );
      final transport = ArtifactTransport(
        client: client.createPreviewHttpClient(),
      );
      addTearDown(transport.close);
      final bridge = await ArtifactPreviewBridge.start(
        ticket: ticket,
        transport: transport,
        controlOrigin: client.connection.origin,
        isCurrent: () => client.accessState?.approved == true,
        entryMime: entry.mime,
        entrySize: entry.size,
      );
      addTearDown(bridge.close);
      final browser = http.Client();
      addTearDown(browser.close);
      final stableUrl = bridge.documentUrl;
      final wrapper = await browser.get(bridge.wrapperUrl);
      expect(wrapper.statusCode, 200);
      expect(wrapper.body, contains('sandbox="allow-scripts"'));
      for (final file in ticket.manifest!) {
        final response = await browser.get(stableUrl.resolve(file.path));
        expect(response.statusCode, 200, reason: file.path);
        expect(response.bodyBytes.length, file.size, reason: file.path);
        expect(response.headers['content-type'], startsWith(file.mime));
        final policy = response.headers['content-security-policy']!;
        expect(policy, contains("default-src 'none'"));
        expect(policy, contains('frame-ancestors ${bridge.wrapperUrl.origin}'));
        expect(
          policy.contains('sandbox'),
          file.mime.split(';').first.trim() == 'text/html',
        );
        expect(response.headers, isNot(contains('set-cookie')));
      }
      final range = await browser.get(
        stableUrl.resolve('app.js'),
        headers: {'Origin': 'null', 'Range': 'bytes=0-7'},
      );
      expect(range.statusCode, 206);
      expect(range.body, 'document');
      expect(range.headers['content-range'], startsWith('bytes 0-7/'));
      final directStats = jsonObject(
        (await command({'operation': 'stats'}))['routeRequests'],
      );
      expect(directStats['previewDirect'], ticket.manifest!.length + 1);
      expect(directStats['previewPublic'], 0);
      expect(
        (await browser.get(stableUrl.resolve('outside.js'))).statusCode,
        404,
      );
      expect(
        jsonObject((await command({'operation': 'stats'}))['routeRequests']),
        directStats,
      );
      await command({'operation': 'route', 'direct': false});
      final fallback = client.routeChanges.firstWhere(
        (state) => state == ConnectionRouteState.public,
      );
      await client.networkChanged();
      expect(client.routeState, ConnectionRouteState.lan);
      await fallback.timeout(const Duration(seconds: 5));
      expect(bridge.documentUrl, stableUrl);
      final stylesheet = await browser.get(stableUrl.resolve('style.css'));
      expect(stylesheet.statusCode, 200);
      expect(stylesheet.body, contains('rgb(0, 128, 0)'));
      expect(
        jsonObject(
          (await command({'operation': 'stats'}))['routeRequests'],
        )['previewPublic'],
        1,
      );
    },
    skip: source == null || source.isEmpty
        ? 'Set AGENTKIB_SOURCE to run the isolated desktop service regression'
        : false,
    timeout: const Timeout(Duration(seconds: 60)),
  );
}
