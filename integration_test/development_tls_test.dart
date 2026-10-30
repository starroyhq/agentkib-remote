import 'dart:io';

import 'package:agentkib_remote/core/development_transport.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:agentkib_remote/l10n/app_localizations.dart';

/// Start tool/beta/start.mjs and pass its build-defines.json to this target.
/// The default wrong hostname reaches the same loopback server on iOS Simulator.
/// Other devices must supply AGENTKIB_TLS_WRONG_HOST_ORIGIN: a reachable HTTPS
/// address for that same server whose hostname is absent from its certificate.
void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'development TLS imports CA and enforces the certificate hostname',
    (tester) async {
      const development = bool.fromEnvironment('AGENTKIB_DEV');
      const pem = String.fromEnvironment('AGENTKIB_TEST_CA_PEM_BASE64');
      const accountOrigin = String.fromEnvironment('AGENTKIB_ACCOUNT_ORIGIN');
      const wrongOrigin = String.fromEnvironment(
        'AGENTKIB_TLS_WRONG_HOST_ORIGIN',
      );
      expect(
        development,
        isTrue,
        reason: 'Use the local beta build-defines.json.',
      );
      expect(pem, isNotEmpty, reason: 'The local beta CA must be explicit.');
      final origin = Uri.parse(accountOrigin);
      expect(origin.scheme, 'https');
      expect(origin.userInfo, isEmpty);
      expect(origin.hasQuery, isFalse);
      final wrongHost = wrongOrigin.isEmpty
          ? origin.replace(host: 'localhost')
          : Uri.parse(wrongOrigin);
      expect(wrongHost.scheme, 'https');
      expect(wrongHost.userInfo, isEmpty);
      expect(wrongHost.hasQuery, isFalse);
      expect(wrongHost.host, isNot(origin.host));

      await tester.pumpWidget(
        const MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: Scaffold(body: Text('Development TLS check')),
        ),
      );
      final verified = await tester.runAsync<bool>(() async {
        // This is the same startup factory used by account and host clients.
        final client = createDevelopmentHttpClient(
          development: development,
          testCaPemBase64: pem,
        );
        final independentClient = createDevelopmentHttpClient(
          development: development,
          testCaPemBase64: pem,
        );
        try {
          final response = await client
              .get(origin)
              .timeout(const Duration(seconds: 15));
          expect(response.statusCode, 200);
          expect(response.body, isNotEmpty);
          await expectLater(
            client.get(wrongHost).timeout(const Duration(seconds: 15)),
            throwsA(isA<HandshakeException>()),
            reason:
                'A connection error alone does not prove hostname validation.',
          );
          expect(
            (await client.get(origin).timeout(const Duration(seconds: 15)))
                .statusCode,
            200,
          );
          expect(
            () => createDevelopmentHttpClient(
              development: false,
              testCaPemBase64: pem,
            ),
            throwsStateError,
          );
          client.close();
          expect(
            (await independentClient
                    .get(origin)
                    .timeout(const Duration(seconds: 15)))
                .statusCode,
            200,
          );
          return true;
        } finally {
          client.close();
          independentClient.close();
        }
      });
      expect(verified, isTrue);
      binding.reportData = {
        'developmentTls': {
          'system': Platform.operatingSystem,
          'trustedResponse': true,
          'wrongHostnameRejected': true,
          'productionCaRejected': true,
          'independentClientSurvivesClose': true,
        },
      };
      await tester.pumpWidget(
        const MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: Scaffold(body: Text('Development TLS verified')),
        ),
      );
    },
  );
}
