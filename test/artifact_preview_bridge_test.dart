import 'dart:async';
import 'dart:convert';
import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/files/artifact_preview_bridge.dart';
import 'package:agentkib_remote/files/artifact_preview_controller.dart';
import 'package:agentkib_remote/files/artifact_transport.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'artifact_preview_policy.dart';
import 'files_test_support.dart';

const _token = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
const _html = '<!doctype html><script src="script.js"></script>';
const _script = 'fetch("data.json").then(r => r.json())';
final _control = Uri.parse('https://control.example.test');
final _bodies = {
  'index.html': _html,
  'script.js': _script,
  'data.json': '{"ok":true}',
  'style.css': 'body { color: green }',
  'pixel.png': 'synthetic image bytes',
  'icons.ttf': 'synthetic font bytes',
  'nested.html': '<!doctype html><p>Nested document</p>',
};
const _mimes = {
  'index.html': 'text/html',
  'script.js': 'text/javascript',
  'data.json': 'application/json',
  'style.css': 'text/css',
  'pixel.png': 'image/png',
  'icons.ttf': 'font/ttf',
  'nested.html': 'text/html',
};

ArtifactTicket _ticket({
  String token = _token,
  String revision = 'bundle-a',
  DateTime? expires,
  List<Map<String, Object>>? manifest,
}) => ArtifactTicket.fromJson({
  'url': 'https://preview.example.test/p/$token/index.html',
  'kind': 'html',
  'sourceRevision': 'entry-a',
  'revision': revision,
  'expiresAt': (expires ?? DateTime.now().add(const Duration(minutes: 1)))
      .millisecondsSinceEpoch,
  'manifest':
      manifest ??
      [
        for (final entry in _bodies.entries)
          {
            'path': entry.key,
            'mime': _mimes[entry.key]!,
            'size': utf8.encode(entry.value).length,
          },
      ],
});

String _policy(Uri request) => desktopArtifactPreviewPolicy(
  request,
  mime: _mimes[request.pathSegments.last]!,
  controlOrigin: _control,
);

http.Response _resource(
  http.Request request, {
  Map<String, String> extra = const {},
}) => http.Response(
  _bodies[request.url.pathSegments.last]!,
  200,
  headers: {
    'content-type': _mimes[request.url.pathSegments.last]!,
    'content-security-policy': _policy(request.url),
    'etag': '"bundle-a"',
    ...extra,
  },
);

Future<ArtifactPreviewBridge> _start(
  ArtifactTransport transport, {
  ArtifactTicket? ticket,
  bool Function()? current,
}) => ArtifactPreviewBridge.start(
  ticket: ticket ?? _ticket(),
  transport: transport,
  controlOrigin: _control,
  isCurrent: current ?? () => true,
  entryMime: 'text/html',
  entrySize: _html.length,
);

void main() {
  test(
    'HTML bundle resources retain the host MIME-specific CSP without sandbox',
    () async {
      final transport = ArtifactTransport(
        client: MockClient((request) async => _resource(request)),
      );
      final bridge = await _start(transport);
      final browser = http.Client();
      addTearDown(() async {
        browser.close();
        await bridge.close();
        transport.close();
      });
      for (final path in _bodies.keys) {
        final response = await browser.get(bridge.documentUrl.resolve(path));
        expect(response.statusCode, 200, reason: path);
        expect(response.body, _bodies[path]);
        expect(response.headers['content-type'], startsWith(_mimes[path]!));
        final policy = response.headers['content-security-policy']!;
        expect(policy, contains("default-src 'none'"));
        expect(policy, contains('frame-ancestors ${bridge.wrapperUrl.origin}'));
        if (_mimes[path] == 'text/html') {
          expect(policy, contains('sandbox allow-scripts'));
          expect(policy, contains(bridge.documentUrl.resolve('./').toString()));
        } else {
          expect(policy, isNot(contains('sandbox')));
          expect(policy, isNot(contains('unsafe-inline')));
        }
      }
    },
  );

  test('HTML validates entry revision independently of bundle revision', () {
    validateArtifactTicket(_ticket(), _control, 'entry-a');
    expect(
      () => validateArtifactTicket(_ticket(), _control, 'different-entry'),
      throwsA(
        isA<ApiException>().having((e) => e.code, 'code', 'artifact_changed'),
      ),
    );
    final legacy = ArtifactTicket.fromJson(
      {..._ticket().json}..remove('sourceRevision'),
    );
    expect(
      () => validateArtifactTicket(legacy, _control, 'entry-a'),
      throwsA(
        isA<ApiException>().having(
          (e) => e.code,
          'code',
          'preview_host_update_required',
        ),
      ),
    );
    final download = ArtifactTicket.fromJson({
      ...legacy.json,
      'revision': 'entry-a',
    });
    validateArtifactTicket(
      download,
      _control,
      'entry-a',
      requireHtmlBundle: false,
    );
  });

  for (final (name, kind, mime, usesBridge) in [
    ('index.html', 'html', 'text/html', true),
    ('drawing.svg', 'image', 'image/svg+xml', true),
    ('pixel.png', 'image', 'image/png', false),
  ]) {
    test('controller selects the correct presentation for $mime', () async {
      final client = ContentClient()
        ..readTicket = (_) async => kind == 'html'
            ? _ticket()
            : ArtifactTicket.fromJson({
                'url': 'https://preview.example.test/p/$_token/$name',
                'kind': kind,
                'revision': 'entry-a',
                'expiresAt': DateTime.now()
                    .add(const Duration(minutes: 1))
                    .millisecondsSinceEpoch,
              });
      final host = contentHost(client);
      var downloaded = false;
      final model = ArtifactPreviewController(
        host,
        workspaceId: 'workspace-a',
        entry: ArtifactEntry.fromJson({
          'id': name,
          'name': name,
          'kind': 'file',
          'mime': mime,
          'size': kind == 'html' ? _html.length : 4,
          'revision': 'entry-a',
          'previewKind': kind,
        }),
        transport: ArtifactTransport(
          client: MockClient((_) async {
            downloaded = true;
            return http.Response.bytes([1, 2, 3, 4], 200);
          }),
        ),
      );
      addTearDown(() {
        model.dispose();
        host.dispose();
      });
      expect(model.usesContentBridge, isFalse);
      await model.load();
      expect(model.error, isNull);
      expect(model.usesContentBridge, usesBridge);
      expect(model.previewUrl != null, usesBridge);
      expect(downloaded, !usesBridge);
      expect(model.bytes, usesBridge ? isNull : [1, 2, 3, 4]);
      model.clearPrivate();
      expect(model.usesContentBridge, isFalse);
    });
  }

  test(
    'controller retains ticket across foreground but closes each old capability',
    () async {
      final client = ContentClient()..readTicket = (_) async => _ticket();
      final host = contentHost(client);
      final transport = ArtifactTransport(
        client: MockClient((request) async => _resource(request)),
      );
      final entry = ArtifactEntry.fromJson({
        'id': 'html',
        'name': 'index.html',
        'kind': 'file',
        'mime': 'text/html',
        'size': _html.length,
        'revision': 'entry-a',
        'previewKind': 'html',
      });
      final model = ArtifactPreviewController(
        host,
        workspaceId: 'workspace-a',
        entry: entry,
        transport: transport,
      );
      final browser = http.Client();
      addTearDown(() {
        browser.close();
        model.dispose();
        host.dispose();
      });
      await model.load();
      expect(model.error, isNull);
      final first = model.previewUrl!;
      final retained = model.ticket;
      expect((await browser.get(first)).statusCode, 200);
      await model.setForeground(false);
      expect(model.previewUrl, isNull);
      expect(model.ticket, same(retained));
      await expectLater(
        browser.get(first),
        throwsA(isA<http.ClientException>()),
      );
      await model.setForeground(true);
      expect(model.previewUrl, isNotNull);
      expect(model.previewUrl, isNot(first));
      expect(model.ticket, same(retained));
      expect((await browser.get(model.previewUrl!)).statusCode, 200);
      final second = model.previewUrl!;
      client.identity = contentAccess(files: false);
      host.synchronizeAccess();
      expect(model.ended, isTrue);
      expect(model.previewUrl, isNull);
      expect(model.ticket, isNull);
      await expectLater(
        browser.get(second),
        throwsA(isA<http.ClientException>()),
      );
    },
  );

  test(
    'SVG uses the anonymous bridge with script-disabled server policy',
    () async {
      const svg = '<svg xmlns="http://www.w3.org/2000/svg" />';
      final ticket = ArtifactTicket.fromJson({
        'url': 'https://preview.example.test/p/$_token/drawing.svg',
        'kind': 'image',
        'revision': 'entry-a',
        'expiresAt': DateTime.now()
            .add(const Duration(minutes: 1))
            .millisecondsSinceEpoch,
      });
      var reads = 0;
      final transport = ArtifactTransport(
        client: MockClient((request) async {
          reads++;
          expect(request.headers, {'origin': 'null'});
          return http.Response(
            svg,
            200,
            headers: {
              'content-type': 'image/svg+xml',
              'content-security-policy':
                  "default-src 'none'; base-uri 'none'; form-action 'none'; frame-ancestors ${_control.origin}",
            },
          );
        }),
      );
      final bridge = await ArtifactPreviewBridge.start(
        ticket: ticket,
        transport: transport,
        controlOrigin: _control,
        isCurrent: () => true,
        entryMime: 'image/svg+xml',
        entrySize: svg.length,
      );
      final browser = http.Client();
      addTearDown(() async {
        browser.close();
        await bridge.close();
        transport.close();
      });
      final response = await browser.get(bridge.documentUrl);
      expect(response.statusCode, 200);
      expect(response.body, svg);
      expect(
        response.headers['content-security-policy'],
        contains("default-src 'none'"),
      );
      expect(
        response.headers['content-security-policy'],
        isNot(contains('unsafe-inline')),
      );
      expect(
        (await browser.get(
          bridge.documentUrl.resolve('another.svg'),
        )).statusCode,
        404,
      );
      expect(reads, 1);
    },
  );

  test(
    'wrapper and manifest resources stay anonymous, isolated and routed',
    () async {
      var route = 'lan';
      final routes = <String>[];
      final requests = <http.Request>[];
      final transport = ArtifactTransport(
        client: MockClient((request) async {
          routes.add(route);
          requests.add(request);
          return _resource(
            request,
            extra: {
              'set-cookie': 'private=secret',
              'www-authenticate': 'Basic realm="private"',
              'location': 'https://control.example.test',
              'refresh': '0;url=https://control.example.test',
            },
          );
        }),
      );
      final bridge = await _start(transport);
      final browser = http.Client();
      addTearDown(() async {
        browser.close();
        await bridge.close();
        transport.close();
      });
      final wrapper = await browser.get(bridge.wrapperUrl);
      expect(wrapper.statusCode, 200);
      expect(wrapper.body, contains('sandbox="allow-scripts"'));
      expect(wrapper.body, isNot(contains('allow-same-origin')));
      expect(wrapper.body, isNot(contains('preview.example.test')));
      expect(wrapper.body, contains(bridge.documentUrl.toString()));
      final initialUrl = bridge.wrapperUrl;
      final document = await browser.get(bridge.documentUrl);
      expect(document.statusCode, 200);
      expect(document.body, _html);
      final csp = document.headers['content-security-policy']!;
      expect(csp, contains('sandbox allow-scripts'));
      expect(csp, contains('frame-ancestors ${bridge.wrapperUrl.origin}'));
      expect(csp, contains(bridge.documentUrl.resolve('./').toString()));
      expect(csp, isNot(contains('preview.example.test')));
      for (final name in [
        'set-cookie',
        'www-authenticate',
        'location',
        'refresh',
      ]) {
        expect(document.headers, isNot(contains(name)));
      }
      route = 'public';
      final resource = await browser.get(
        bridge.documentUrl.resolve('data.json?v=1'),
        headers: {'origin': 'null'},
      );
      expect(resource.statusCode, 200);
      expect(resource.body, _bodies['data.json']);
      expect(resource.headers['access-control-allow-origin'], 'null');
      expect(bridge.wrapperUrl, initialUrl);
      expect(routes, ['lan', 'public']);
      expect(requests.last.url.query, 'v=1');
      for (final request in requests) {
        expect(request.headers, {'origin': 'null'});
        expect(request.followRedirects, isFalse);
      }
    },
  );

  test(
    'capability, manifest, origin and request methods fence the upstream',
    () async {
      var requests = 0;
      final transport = ArtifactTransport(
        client: MockClient((request) async {
          requests++;
          return _resource(request);
        }),
      );
      final bridge = await _start(transport);
      final browser = http.Client();
      addTearDown(() async {
        browser.close();
        await bridge.close();
        transport.close();
      });
      final attempts = [
        bridge.documentUrl.resolve('not-in-manifest.json'),
        bridge.wrapperUrl.replace(path: '/wrong/resources/index.html'),
        bridge.documentUrl.resolve('../index.html'),
        bridge.documentUrl.replace(
          path: '${bridge.documentUrl.path}/../private',
        ),
        bridge.wrapperUrl.replace(path: '/api/web/v1/access'),
      ];
      for (final uri in attempts) {
        expect((await browser.get(uri)).statusCode, isNot(200));
      }
      for (final headers in [
        {'origin': 'https://evil.example'},
        {'host': 'evil.example'},
        {'authorization': 'Bearer secret'},
        {'cookie': 'secret=value'},
        {'range': 'bytes=0-1,3-4'},
      ]) {
        expect(
          (await browser.get(bridge.documentUrl, headers: headers)).statusCode,
          isNot(200),
        );
      }
      expect(
        (await browser.post(bridge.documentUrl, body: 'private')).statusCode,
        403,
      );
      expect(requests, 0);
    },
  );

  for (final path in ['index.html', 'data.json']) {
    test(
      'range, HEAD and controlled CORS preflight retain their semantics for $path',
      () async {
        final body = _bodies[path]!;
        final seen = <http.Request>[];
        final transport = ArtifactTransport(
          client: MockClient((request) async {
            seen.add(request);
            if (request.method == 'OPTIONS') return http.Response('', 204);
            if (request.method == 'HEAD') {
              return http.Response(
                '',
                200,
                headers: {
                  'content-type': _mimes[path]!,
                  'content-security-policy': _policy(request.url),
                  'content-length': '${body.length}',
                },
              );
            }
            return http.Response(
              body.substring(0, 4),
              206,
              headers: {
                'content-type': _mimes[path]!,
                'content-security-policy': _policy(request.url),
                'content-range': 'bytes 0-3/${body.length}',
                'accept-ranges': 'bytes',
              },
            );
          }),
        );
        final bridge = await _start(transport);
        final browser = http.Client();
        addTearDown(() async {
          browser.close();
          await bridge.close();
          transport.close();
        });
        final range = await browser.get(
          bridge.documentUrl.resolve(path),
          headers: {
            'origin': 'null',
            'range': 'bytes=0-3',
            'if-range': '"bundle-a"',
          },
        );
        expect(range.statusCode, 206);
        expect(range.body, body.substring(0, 4));
        expect(range.headers['content-range'], 'bytes 0-3/${body.length}');
        expect(seen.last.headers['range'], 'bytes=0-3');
        expect(seen.last.headers['if-range'], '"bundle-a"');
        final head = await browser.head(bridge.documentUrl.resolve(path));
        expect(head.statusCode, 200);
        expect(head.body, isEmpty);
        final request =
            http.Request('OPTIONS', bridge.documentUrl.resolve(path))
              ..headers.addAll({
                'origin': bridge.wrapperUrl.origin,
                'access-control-request-method': 'GET',
                'access-control-request-headers': 'Range, If-Range',
              });
        final preflight = await browser.send(request);
        await preflight.stream.drain<void>();
        expect(preflight.statusCode, 204);
        expect(
          preflight.headers['access-control-allow-origin'],
          bridge.wrapperUrl.origin,
        );
        expect(seen.last.headers['origin'], 'null');
        final rejected =
            http.Request('OPTIONS', bridge.documentUrl.resolve(path))
              ..headers.addAll({
                'origin': 'null',
                'access-control-request-method': 'POST',
              });
        expect(
          (await http.Response.fromStream(
            await browser.send(rejected),
          )).statusCode,
          403,
        );
        expect(seen.length, 3);
      },
    );
  }

  test(
    'redirects, missing policy and hostile frame ancestors fail closed',
    () async {
      final outputs = <http.Response Function(http.Request)>[
        (_) => http.Response(
          '',
          302,
          headers: {'location': 'https://control.example.test'},
        ),
        (_) =>
            http.Response(_html, 200, headers: {'content-type': 'text/html'}),
        (request) => _resource(
          request,
          extra: {
            'content-security-policy': _policy(request.url).replaceFirst(
              'frame-ancestors ${_control.origin}',
              "frame-ancestors 'none'",
            ),
          },
        ),
        (request) => _resource(
          request,
          extra: {
            'content-security-policy': _policy(request.url).replaceFirst(
              'sandbox allow-scripts',
              'sandbox allow-scripts allow-same-origin',
            ),
          },
        ),
      ];
      for (final output in outputs) {
        final transport = ArtifactTransport(
          client: MockClient((request) async => output(request)),
        );
        final bridge = await _start(transport);
        final browser = http.Client();
        try {
          expect((await browser.get(bridge.documentUrl)).statusCode, 502);
        } finally {
          browser.close();
          await bridge.close();
          transport.close();
        }
      }
    },
  );

  test('every HTML document requires sandbox with an opaque origin', () async {
    for (final path in ['index.html', 'nested.html']) {
      for (final sandbox in ['', 'sandbox allow-scripts allow-same-origin;']) {
        final transport = ArtifactTransport(
          client: MockClient(
            (request) async => _resource(
              request,
              extra: {
                'content-security-policy': _policy(
                  request.url,
                ).replaceFirst('sandbox allow-scripts;', sandbox),
              },
            ),
          ),
        );
        final bridge = await _start(transport);
        final browser = http.Client();
        try {
          expect(
            (await browser.get(bridge.documentUrl.resolve(path))).statusCode,
            502,
            reason: path,
          );
        } finally {
          browser.close();
          await bridge.close();
          transport.close();
        }
      }
    }
  });

  test('a resource MIME cannot bypass the authorized manifest', () async {
    final transport = ArtifactTransport(
      client: MockClient(
        (request) async => _resource(
          request,
          extra: {
            'content-type': 'text/javascript',
            'content-security-policy': desktopArtifactPreviewPolicy(
              request.url,
              mime: 'text/javascript',
              controlOrigin: _control,
            ),
          },
        ),
      ),
    );
    final bridge = await _start(transport);
    final browser = http.Client();
    addTearDown(() async {
      browser.close();
      await bridge.close();
      transport.close();
    });
    expect((await browser.get(bridge.documentUrl)).statusCode, 502);
    expect(
      (await browser.get(bridge.documentUrl.resolve('nested.html'))).statusCode,
      502,
    );
  });

  test(
    'ticket rotation preserves URL while changing only the signed upstream',
    () async {
      final seen = <Uri>[];
      final transport = ArtifactTransport(
        client: MockClient((request) async {
          seen.add(request.url);
          return _resource(request);
        }),
      );
      final bridge = await _start(transport);
      final browser = http.Client();
      addTearDown(() async {
        browser.close();
        await bridge.close();
        transport.close();
      });
      final url = bridge.documentUrl;
      await browser.get(url);
      bridge.renew(_ticket(token: 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb'));
      expect(bridge.documentUrl, url);
      await browser.get(url);
      expect(seen.map((uri) => uri.pathSegments[1]), [
        _token,
        'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb',
      ]);
      expect(
        () => bridge.renew(_ticket(revision: 'different-bundle')),
        throwsA(isA<ApiException>()),
      );
    },
  );

  test('invalid manifests are rejected before a listener is exposed', () async {
    final transport = ArtifactTransport(
      client: MockClient((request) async => _resource(request)),
    );
    addTearDown(transport.close);
    for (final manifest in [
      <Map<String, Object>>[],
      [
        {'path': '../index.html', 'mime': 'text/html', 'size': 1},
      ],
      [
        {'path': 'index.html', 'mime': 'text/html', 'size': -1},
      ],
      [
        {'path': 'index.html', 'mime': 'text/html', 'size': 33 * 1024 * 1024},
      ],
      [
        {'path': 'index.html', 'mime': 'text/html', 'size': 1},
        {'path': 'index.html', 'mime': 'text/html', 'size': 1},
      ],
    ]) {
      await expectLater(
        _start(transport, ticket: _ticket(manifest: manifest)),
        throwsA(isA<ApiException>()),
      );
    }
  });

  test(
    'revocation refuses late response and closing cancels the upstream',
    () async {
      var current = true;
      final started = Completer<void>();
      final headers = Completer<http.Response>();
      final transport = ArtifactTransport(
        client: MockClient((request) {
          started.complete();
          return headers.future;
        }),
      );
      final bridge = await _start(transport, current: () => current);
      final browser = http.Client();
      addTearDown(() async {
        browser.close();
        await bridge.close();
        transport.close();
      });
      final read = browser.get(bridge.documentUrl);
      await started.future;
      current = false;
      headers.complete(
        http.Response(_html, 200, headers: {'content-type': 'text/html'}),
      );
      expect((await read).statusCode, 410);
      await bridge.close();
      await expectLater(
        browser.get(bridge.wrapperUrl),
        throwsA(isA<http.ClientException>()),
      );
    },
  );

  test('expiry closes the capability listener', () async {
    final transport = ArtifactTransport(
      client: MockClient((request) async => _resource(request)),
    );
    final bridge = await _start(
      transport,
      ticket: _ticket(
        expires: DateTime.now().add(const Duration(milliseconds: 150)),
      ),
    );
    final browser = http.Client();
    addTearDown(() async {
      browser.close();
      await bridge.close();
      transport.close();
    });
    expect((await browser.get(bridge.wrapperUrl)).statusCode, 200);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    await expectLater(
      browser.get(bridge.wrapperUrl),
      throwsA(isA<http.ClientException>()),
    );
  });
}
