import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:agentkib_mobile/core/development_transport.dart';
import 'package:flutter_test/flutter_test.dart';

class _ImportContext {
  _ImportContext({this.failure});
  final context = SecurityContext();
  final Object? failure;
  final imports = <List<int>>[];

  void setTrustedCertificatesBytes(List<int> certBytes, {String? password}) {
    imports.add([...certBytes]);
    if (failure != null) throw failure!;
  }
}

void main() {
  final syntheticPem = utf8.encode(
    '-----BEGIN CERTIFICATE-----\nMAMCAQA=\n-----END CERTIFICATE-----\n',
  );
  test('current iOS runtime uses PEM without attempting DER', () {
    final context = _ImportContext();
    var creations = 0;
    final result = createDevelopmentSecurityContext(
      syntheticPem,
      isIOS: true,
      contextFactory: () {
        creations++;
        return context.context;
      },
      certificateImporter: (_, bytes) =>
          context.setTrustedCertificatesBytes(bytes),
    );
    expect(result, same(context.context));
    expect(creations, 1);
    expect(context.imports, [syntheticPem]);
  });

  test('legacy iOS PEM rejection imports DER into a fresh context', () {
    final rejected = _ImportContext(
      failure: const TlsException('PEM rejected'),
    );
    final accepted = _ImportContext();
    final contexts = [rejected, accepted];
    var creations = 0;
    final result = createDevelopmentSecurityContext(
      syntheticPem,
      isIOS: true,
      contextFactory: () => contexts[creations++].context,
      certificateImporter: (context, bytes) => contexts
          .firstWhere((entry) => identical(entry.context, context))
          .setTrustedCertificatesBytes(bytes),
    );
    expect(result, same(accepted.context));
    expect(creations, 2);
    expect(rejected.imports, [syntheticPem]);
    expect(accepted.imports, [developmentCaPemToDer(syntheticPem)]);
  });

  test('non-iOS TLS rejection and non-TLS errors do not trigger fallback', () {
    for (final (ios, failure) in <(bool, Object)>[
      (false, const TlsException('Import rejected')),
      (true, StateError('Import unavailable')),
    ]) {
      var creations = 0;
      expect(
        () => createDevelopmentSecurityContext(
          syntheticPem,
          isIOS: ios,
          contextFactory: () {
            creations++;
            return SecurityContext();
          },
          certificateImporter: (_, _) => throw failure,
        ),
        throwsA(same(failure)),
      );
      expect(creations, 1);
    }
  });

  test('failed iOS DER fallback propagates without further attempts', () {
    var creations = 0;
    const rejectedDer = TlsException('DER rejected');
    expect(
      () => createDevelopmentSecurityContext(
        syntheticPem,
        isIOS: true,
        contextFactory: () {
          creations++;
          return SecurityContext();
        },
        certificateImporter: (_, _) => throw creations == 1
            ? const TlsException('PEM rejected')
            : rejectedDer,
      ),
      throwsA(same(rejectedDer)),
    );
    expect(creations, 2);
  });

  test('single PEM converts to DER with LF, CRLF and surrounding whitespace', () {
    final der = [0x30, 0x03, 0x02, 0x01, 0x00];
    for (final separator in ['\n', '\r\n']) {
      final pem =
          ' \t$separator-----BEGIN CERTIFICATE-----$separator${base64Encode(der)}$separator-----END CERTIFICATE-----$separator';
      expect(developmentCaPemToDer(utf8.encode(pem)), der);
    }
  });

  test(
    'DER conversion rejects bundles, keys, extra data and malformed bodies',
    () {
      const certificate =
          '-----BEGIN CERTIFICATE-----\nMAMCAQA=\n-----END CERTIFICATE-----\n';
      for (final pem in [
        '',
        '$certificate$certificate',
        '${certificate}extra material',
        'prefix$certificate',
        certificate.replaceAll('CERTIFICATE', 'PRIVATE KEY'),
        certificate.replaceAll('MAMCAQA=', '%%%'),
        certificate.replaceAll('MAMCAQA=', 'M'),
        certificate.replaceAll('MAMCAQA=', 'AA=='),
        certificate.replaceAll('MAMCAQA=', ''),
        ' ' * (64 * 1024 + 1),
      ]) {
        expect(
          () => developmentCaPemToDer(utf8.encode(pem)),
          throwsFormatException,
        );
      }
      expect(() => developmentCaPemToDer([0xff]), throwsFormatException);
    },
  );

  test('production refuses an explicitly configured test CA', () {
    expect(
      () => createDevelopmentHttpClient(
        development: false,
        testCaPemBase64: base64Encode(utf8.encode('test')),
      ),
      throwsStateError,
    );
  });

  test(
    'explicit dev CA retains certificate and hostname verification',
    () async {
      final process = await Process.start('node', [
        'tool/beta/start.mjs',
        '--backend',
        Platform.environment['AGENTKIB_BACKEND_SOURCE'] ??
            '../agentkib-backend',
        '--agentkib',
        Platform.environment['AGENTKIB_SOURCE'] ?? '../agentkib',
        '--account-port',
        '0',
        '--api-port',
        '0',
        '--host-port',
        '0',
      ]);
      final output = StreamIterator(
        process.stdout.transform(utf8.decoder).transform(const LineSplitter()),
      );
      final errors = process.stderr.listen((_) {});
      addTearDown(() async {
        await process.stdin.close();
        try {
          await process.exitCode.timeout(const Duration(seconds: 7));
        } on TimeoutException {
          process.kill();
        }
        await output.cancel();
        await errors.cancel();
      });
      expect(
        await output.moveNext().timeout(const Duration(seconds: 40)),
        isTrue,
      );
      final ready = jsonDecode(output.current) as Map;
      final config =
          jsonDecode(
                await File(
                  '${ready['directory']}/build-defines.json',
                ).readAsString(),
              )
              as Map;
      final origin = Uri.parse(ready['accountOrigin'] as String);
      final pemBytes = base64Decode(
        config['AGENTKIB_TEST_CA_PEM_BASE64'] as String,
      );
      final converted = developmentCaPemToDer(pemBytes);
      final openssl = await Process.run(
        'openssl',
        ['x509', '-outform', 'der', '-in', '${ready['directory']}/test-ca.pem'],
        stdoutEncoding: null,
        stderrEncoding: null,
      );
      expect(openssl.exitCode, 0);
      expect(converted, openssl.stdout as List<int>);
      final trusted = createDevelopmentHttpClient(
        development: true,
        testCaPemBase64: config['AGENTKIB_TEST_CA_PEM_BASE64'] as String,
      );
      final normal = createDevelopmentHttpClient(
        development: true,
        testCaPemBase64: '',
      );
      addTearDown(trusted.close);
      addTearDown(normal.close);
      expect((await trusted.get(origin)).statusCode, 200);
      await expectLater(normal.get(origin), throwsA(isA<HandshakeException>()));
      await expectLater(
        trusted.get(origin.replace(host: 'localhost')),
        throwsA(isA<HandshakeException>()),
      );
      // A failed name check must not affect subsequent correct-host requests.
      expect((await trusted.get(origin)).statusCode, 200);
    },
    timeout: const Timeout(Duration(seconds: 60)),
  );
}
