// Real WebView + loopback bridge acceptance with synthetic anonymous upstream.
// This validates native CSP/CORS/ATS behavior, not the TLS/LAN route itself.
import 'dart:convert';
import 'dart:io';
import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/core/network_monitor.dart';
import 'package:agentkib_remote/files/artifact_preview_screen.dart';
import 'package:agentkib_remote/ui/common.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:integration_test/integration_test.dart';
import 'package:webview_flutter/webview_flutter.dart';
import '../test/files_test_support.dart';

const _html = '''<!doctype html><html><head>
<link rel="stylesheet" href="style.css"><script defer src="script.js"></script>
</head><body><img id="pixel" src="pixel.png"><p>Private synthetic preview</p></body></html>''';
const _css =
    '''@font-face {font-family:PreviewIcons;src:url("icons.ttf")} body {background-color:rgb(1, 2, 3)}''';
const _script = r'''
(async () => {
  try {
    const progress = stage => fetch('progress.json?stage=' + stage);
    await progress('started');
    const violations = [];
    document.addEventListener('securitypolicyviolation', e => violations.push(e.effectiveDirective));
    const data = await fetch('data.json').then(r => r.json());
    if (data.ok !== true) throw Error('relative-fetch');
    if (getComputedStyle(document.body).backgroundColor !== 'rgb(1, 2, 3)') throw Error('relative-css');
    const image = document.getElementById('pixel');
    if (!image.complete) await new Promise((resolve, reject) => { image.onload = resolve; image.onerror = reject; });
    if (!image.naturalWidth) throw Error('relative-image');
    await progress('styles-image-fetch');
    const fonts = await document.fonts.load('16px PreviewIcons');
    if (!fonts.length) throw Error('relative-font');
    await progress('font');
    const range = await fetch('data.json', {headers:{'Range':'bytes=0-3','If-Range':'"bundle-a"'}});
    if (range.status !== 206 || (await range.text()).length !== 4) throw Error('range-cors');
    await progress('range');
    let isolated = false;
    try { void parent.document.body; } catch (_) { isolated = true; }
    if (!isolated) throw Error('sandbox-origin');
    const external = new Image();
    external.src = 'https://preview-outside.invalid/blocked.png';
    document.body.appendChild(external);
    let crossTicketBlocked = false;
    try { await fetch('/other-preview-capability/resources/data.json'); }
    catch (_) { crossTicketBlocked = true; }
    if (!crossTicketBlocked) throw Error('cross-ticket');
    const nested = document.createElement('iframe');
    nested.src = 'index.html';
    document.body.appendChild(nested);
    await new Promise(resolve => setTimeout(resolve, 100));
    if (!violations.includes('img-src') || !violations.includes('connect-src') || !violations.includes('frame-src')) throw Error('csp-enforcement');
    await fetch('passed.json');
  } catch (error) {
    await fetch('failed.json?reason=' + encodeURIComponent(String(error.message || 'unknown')));
  }
})();
''';

class _PreviewClient extends ContentClient {
  _PreviewClient(this.files, this.mimes);
  final Map<String, Uint8List> files;
  final Map<String, String> mimes;
  final seen = <String>[];
  final outcomes = <String>[];
  final stages = <String>[];
  var svg = false;

  @override
  Future<ArtifactTicket> artifactTicket(
    String workspaceId,
    String artifactId, {
    bool download = false,
    String? expectedRevision,
  }) async {
    if (expectedRevision != 'entry-a') {
      throw StateError('expected_revision_missing');
    }
    return ArtifactTicket.fromJson({
      'url':
          'https://preview.example.test/p/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/${svg ? 'drawing.svg' : 'index.html'}',
      'kind': svg ? 'image' : 'html',
      'revision': svg ? 'entry-a' : 'bundle-a',
      'sourceRevision': 'entry-a',
      'expiresAt': DateTime.now()
          .add(const Duration(minutes: 10))
          .millisecondsSinceEpoch,
      if (!svg)
        'manifest': [
          for (final entry in files.entries)
            {
              'path': entry.key,
              'mime': mimes[entry.key],
              'size': entry.value.length,
            },
        ],
    });
  }

  @override
  http.Client createPreviewHttpClient() => MockClient((request) async {
    // Native callbacks run outside tester.pump's guarded zone. Keep transport
    // validation independent from flutter_test; a violation fails the fixture.
    if (request.followRedirects ||
        request.url.origin != 'https://preview.example.test' ||
        request.headers['origin'] != 'null' ||
        request.headers.keys.toSet().difference({
          'origin',
          'range',
          'if-range',
          'access-control-request-method',
          'access-control-request-headers',
        }).isNotEmpty) {
      throw StateError('preview_transport_contract');
    }
    final path = request.url.pathSegments.last;
    seen.add('${request.method}:$path');
    if (path == 'progress.json') {
      stages.add(request.url.queryParameters['stage'] ?? 'unknown');
    }
    if (path == 'passed.json' || path == 'failed.json') {
      outcomes.add(
        path == 'passed.json'
            ? 'passed'
            : request.url.queryParameters['reason'] ?? 'failed',
      );
    }
    if (request.method == 'OPTIONS') return http.Response('', 204);
    final bytes = files[path];
    if (bytes == null) return http.Response('', 404);
    final base = '${request.url.origin}/p/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/';
    final policy = path == 'drawing.svg'
        ? "default-src 'none'; base-uri 'none'; form-action 'none'; frame-ancestors ${connection.baseUri.origin}"
        : "default-src 'none'; script-src 'unsafe-inline' $base; style-src 'unsafe-inline' $base; img-src $base data: blob:; media-src $base blob:; font-src $base data:; connect-src $base; object-src 'none'; worker-src 'none'; frame-src 'none'; base-uri 'none'; form-action 'none'; sandbox allow-scripts; frame-ancestors ${connection.baseUri.origin}";
    final range = request.headers['range'] == 'bytes=0-3';
    return http.Response.bytes(
      range ? bytes.sublist(0, 4) : bytes,
      range ? 206 : 200,
      headers: {
        'content-type': mimes[path]!,
        'content-security-policy': policy,
        'accept-ranges': 'bytes',
        if (range) 'content-range': 'bytes 0-3/${bytes.length}',
      },
    );
  });
}

Future<void> _until(
  WidgetTester tester,
  bool Function() done, {
  _PreviewClient? client,
}) async {
  final deadline = DateTime.now().add(const Duration(seconds: 25));
  while (!done() && DateTime.now().isBefore(deadline)) {
    await tester.pump(const Duration(milliseconds: 100));
  }
  if (!done()) {
    // Only synthetic filenames/stages and boolean document state are reported;
    // never include the local capability URL or the signed upstream URL.
    debugPrint(
      'Preview resources: ${client?.seen}; stages: ${client?.stages}; outcomes: ${client?.outcomes}',
    );
    debugPrint(
      'Preview UI: ${tester.widgetList<Text>(find.byType(Text)).map((v) => v.data).toList()}',
    );
    for (final notice in tester.widgetList<ErrorNotice>(
      find.byType(ErrorNotice),
    )) {
      final error = notice.error;
      if (error is FlutterError) debugPrint('Preview Flutter error: $error');
      debugPrint(
        'Preview error: ${error.runtimeType}; code: ${error is ApiException
            ? error.code
            : error is PlatformException
            ? error.code
            : error is SocketException
            ? error.osError?.errorCode
            : null}',
      );
    }
    final views = tester.widgetList<WebViewWidget>(find.byType(WebViewWidget));
    if (views.isNotEmpty) {
      try {
        final state = await views.first.platform.params.controller
            .runJavaScriptReturningResult(
              "JSON.stringify({readyState:document.readyState,frames:window.frames.length,iframeSandbox:document.querySelector('iframe')?.getAttribute('sandbox'),bodyPresent:!!document.body})",
            );
        debugPrint('Preview document state: $state');
      } catch (_) {
        debugPrint('Preview document state unavailable');
      }
    }
  }
  expect(done(), isTrue, reason: 'Native WebView preview did not finish');
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('native network monitor can cancel and subscribe again', (
    _,
  ) async {
    await PlatformNetworkMonitor.changes.first.timeout(
      const Duration(seconds: 5),
    );
    await PlatformNetworkMonitor.changes.first.timeout(
      const Duration(seconds: 5),
    );
  });
  testWidgets('native preview resources, isolation, foreground restore and SVG', (
    tester,
  ) async {
    final font = await rootBundle.load(
      'packages/cupertino_icons/assets/CupertinoIcons.ttf',
    );
    final files = <String, Uint8List>{
      'index.html': Uint8List.fromList(utf8.encode(_html)),
      'style.css': Uint8List.fromList(utf8.encode(_css)),
      'script.js': Uint8List.fromList(utf8.encode(_script)),
      'data.json': Uint8List.fromList(utf8.encode('{"ok":true}')),
      'passed.json': Uint8List.fromList(utf8.encode('{}')),
      'progress.json': Uint8List.fromList(utf8.encode('{}')),
      'failed.json': Uint8List.fromList(utf8.encode('{}')),
      'pixel.png': base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jxZkAAAAASUVORK5CYII=',
      ),
      'icons.ttf': font.buffer.asUint8List(
        font.offsetInBytes,
        font.lengthInBytes,
      ),
      'drawing.svg': Uint8List.fromList(
        utf8.encode(
          '<svg xmlns="http://www.w3.org/2000/svg" width="64" height="64"><circle cx="32" cy="32" r="24" fill="green"/></svg>',
        ),
      ),
    };
    final mimes = <String, String>{
      'index.html': 'text/html',
      'style.css': 'text/css',
      'script.js': 'text/javascript',
      'data.json': 'application/json',
      'passed.json': 'application/json',
      'progress.json': 'application/json',
      'failed.json': 'application/json',
      'pixel.png': 'image/png',
      'icons.ttf': 'font/ttf',
      'drawing.svg': 'image/svg+xml',
    };
    final client = _PreviewClient(files, mimes);
    final host = contentHost(client);
    addTearDown(host.dispose);
    Widget screen(String name, String kind) => MaterialApp(
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      home: ArtifactPreviewScreen(
        key: ValueKey(name),
        host: host,
        workspaceId: 'workspace-a',
        entry: ArtifactEntry.fromJson({
          'id': name,
          'name': name,
          'kind': 'file',
          'mime': mimes[name],
          'size': files[name]!.length,
          'revision': 'entry-a',
          'previewKind': kind,
        }),
      ),
    );
    await tester.pumpWidget(screen('index.html', 'html'));
    await _until(tester, () => client.outcomes.isNotEmpty, client: client);
    expect(client.outcomes, ['passed']);
    // Policy-error callbacks can arrive after the script's success report.
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(WebViewWidget), findsOneWidget);
    for (final path in [
      'style.css',
      'script.js',
      'pixel.png',
      'icons.ttf',
      'data.json',
    ]) {
      expect(client.seen, contains('GET:$path'));
    }
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    expect(find.byType(WebViewWidget), findsNothing);
    for (final state in [AppLifecycleState.hidden, AppLifecycleState.paused]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    for (final state in [
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await _until(tester, () => client.outcomes.length == 2, client: client);
    expect(client.outcomes, ['passed', 'passed']);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(WebViewWidget), findsOneWidget);
    client.svg = true;
    await tester.pumpWidget(screen('drawing.svg', 'image'));
    await _until(
      tester,
      () => client.seen.contains('GET:drawing.svg'),
      client: client,
    );
    expect(find.byType(WebViewWidget), findsOneWidget);
    expect(tester.takeException(), isNull);
    client.identity = contentAccess(files: false);
    host.synchronizeAccess();
    await tester.pump();
    expect(find.byType(WebViewWidget), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
