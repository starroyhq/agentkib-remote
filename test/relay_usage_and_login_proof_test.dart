import 'dart:async';
import 'dart:convert';

import 'package:agentkib_remote/account/account_repository.dart';
import 'package:agentkib_remote/account/relay_usage_panel.dart';
import 'package:agentkib_remote/core/config.dart';
import 'package:agentkib_remote/l10n/app_localizations.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'support/fakes.dart';
import 'support/ui_harness.dart';

const _device = '0123456789abcdef0123456789abcdef';
Map<String, Object?> _usage({
  int used = 2000000000,
  int limit = 100000000000,
}) => {
  'periodStart': DateTime.utc(2026, 11).millisecondsSinceEpoch,
  'periodEnd': DateTime.utc(2026, 12).millisecondsSinceEpoch,
  'limitBytes': limit,
  'usedBytes': used,
  'remainingBytes': used < limit ? limit - used : 0,
  'exhausted': used >= limit,
  'updatedAt': DateTime.utc(2026, 11, 3).millisecondsSinceEpoch,
};

Map<String, Object?> _tokens() => {
  'accessToken': 'a' * 43,
  'refreshToken': 'r' * 43,
  'expiresIn': 600,
  'account': {
    'id': 'account',
    'username': 'tester',
    'deviceCount': 1,
    'deviceLimit': 3,
    'totpEnabled': false,
  },
};

http.Response _json(Object value, [int status = 200]) => http.Response(
  jsonEncode(value),
  status,
  headers: {'content-type': 'application/json'},
);

AccountRepository _repository(
  Future<http.Response> Function(http.Request) handler,
) => AccountRepository(
  config: AppConfig.environment(),
  store: MemorySecrets(),
  client: MockClient(
    (request) async => request.url.path == '/v1/auth/native/login'
        ? _json(_tokens())
        : handler(request),
  ),
);

Future<void> _login(AccountRepository account) => account.login(
  username: 'tester',
  password: 'Synthetic password phrase 729!',
);

void main() {
  test(
    'monthly usage validates confirmed bytes and runtime-adjustable limits',
    () {
      expect(RelayUsage.fromJson(_usage()).limitBytes, 100000000000);
      expect(
        RelayUsage.fromJson(_usage(limit: 5000000000)).remainingBytes,
        3000000000,
      );
      expect(RelayUsage.fromJson(_usage(limit: 1000000000)).exhausted, isTrue);
      for (final invalid in [
        {..._usage(), 'usedBytes': -1},
        {..._usage(), 'remainingBytes': 0},
        {..._usage(), 'limitBytes': 0},
        {..._usage(), 'exhausted': true},
        {..._usage(), 'periodEnd': 0},
      ]) {
        expect(() => RelayUsage.fromJson(invalid), throwsFormatException);
      }
    },
  );

  test(
    'meter failure keeps confirmed usage and never invents a zero balance',
    () async {
      var status = 200;
      final account = _repository((request) async {
        expect(request.url.path, '/v1/account/relay-usage');
        return status == 200
            ? _json(_usage())
            : _json({'error': 'traffic_unavailable'}, status);
      });
      addTearDown(account.dispose);
      await _login(account);
      await account.refreshRelayUsage();
      status = 503;
      await expectLater(
        account.refreshRelayUsage(),
        throwsA(isA<AccountException>()),
      );
      expect(account.relayUsage!.usedBytes, 2000000000);
      expect(account.relayUsageError, 'traffic_unavailable');
      expect(account.profile, isNotNull);
      status = 404;
      expect(await account.refreshRelayUsage(), isNull);
      expect(account.relayUsageSupported, isFalse);
      expect(account.relayUsage, isNull);
    },
  );

  test('late usage cannot replace a newer read or survive logout', () async {
    final pending = <Completer<http.Response>>[];
    final account = _repository((_) {
      final value = Completer<http.Response>();
      pending.add(value);
      return value.future;
    });
    addTearDown(account.dispose);
    await _login(account);
    final first = account.refreshRelayUsage();
    await Future<void>.delayed(Duration.zero);
    final second = account.refreshRelayUsage();
    await Future<void>.delayed(Duration.zero);
    pending[1].complete(_json(_usage(used: 3000000000)));
    await second;
    pending[0].complete(_json(_usage(used: 1000000000)));
    await first;
    expect(account.relayUsage!.usedBytes, 3000000000);
    final late = account.refreshRelayUsage();
    final rejected = expectLater(late, throwsA(isA<AccountException>()));
    await Future<void>.delayed(Duration.zero);
    await account.forgetLocalLogin();
    pending[2].complete(_json(_usage()));
    await rejected;
    expect(account.relayUsage, isNull);
    expect(account.relayUsageError, isNull);
  });

  test(
    'mobile proof uses PKCE and a host challenge without exposing cloud tokens',
    () async {
      http.Request? sent;
      final account = _repository((request) async {
        sent = request;
        return _json({
          'code': 'c' * 43,
          'expiresAt': DateTime.now()
              .add(const Duration(minutes: 2))
              .millisecondsSinceEpoch,
        });
      });
      addTearDown(account.dispose);
      await _login(account);
      final proof = await account.deviceLoginProof(
        deviceId: _device,
        hostChallenge: 'h' * 43,
      );
      expect(sent!.url.path, '/v1/account/devices/$_device/login-proof');
      expect(sent!.headers['authorization'], 'Bearer ${'a' * 43}');
      final body = jsonDecode(sent!.body) as Map;
      expect(body.keys.toSet(), {'codeChallenge', 'hostChallenge'});
      expect(body['hostChallenge'], 'h' * 43);
      expect(
        body['codeChallenge'],
        base64Url
            .encode(sha256.convert(utf8.encode(proof.codeVerifier)).bytes)
            .replaceAll('=', ''),
      );
      expect(proof.redemptionId, isNot(proof.codeVerifier));
      expect(proof.toString(), isNot(contains(proof.code)));
    },
  );

  test(
    'a proof arriving after account logout cannot be delivered to a host',
    () async {
      final pending = Completer<http.Response>();
      final account = _repository((_) => pending.future);
      addTearDown(account.dispose);
      await _login(account);
      final proof = account.deviceLoginProof(
        deviceId: _device,
        hostChallenge: 'h' * 43,
      );
      final rejected = expectLater(proof, throwsA(isA<AccountException>()));
      await Future<void>.delayed(Duration.zero);
      await account.forgetLocalLogin();
      pending.complete(
        _json({
          'code': 'c' * 43,
          'expiresAt': DateTime.now().millisecondsSinceEpoch + 120000,
        }),
      );
      await rejected;
    },
  );

  for (final locale in appLocales) {
    testWidgets(
      'relay allowance and failure fit 320 wide at 1.8x in ${locale.toLanguageTag()}',
      (tester) async {
        final account = _repository((_) async => _json(_usage()));
        addTearDown(account.dispose);
        await _login(account);
        account.relayUsage = RelayUsage.fromJson(
          _usage(used: 5000000000, limit: 5000000000),
        );
        account.relayUsageError = 'traffic_unavailable';
        final s = lookupAppLocalizations(locale);
        await pumpComponent(
          tester,
          RelayUsagePanel(account: account),
          locale: locale,
          size: const Size(320, 900),
          textScale: 1.8,
        );
        expect(find.text(s.relayUsageExhausted), findsOneWidget);
        expect(find.text(s.relayUsageUnavailable), findsOneWidget);
        expect(
          find.text(s.relayUsageAmounts('5.00 GB', '5.00 GB')),
          findsOneWidget,
        );
        expect(find.textContaining('100.00 GB'), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );
  }
}
