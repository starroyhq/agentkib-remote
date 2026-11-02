import 'dart:async';
import 'dart:convert';

import 'package:agentkib_remote/account/account_repository.dart';
import 'package:agentkib_remote/account/computer_names.dart';
import 'package:agentkib_remote/core/config.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'support/fakes.dart';

const id = '0123456789abcdef0123456789abcdef';
const address = 'https://$id.control.remote.agentkib.com';
Json device([String? name = 'Studio']) => {
  'deviceId': id,
  'controlHost': '$id.control.remote.agentkib.com',
  'name': name,
  'online': true,
  'revoked': false,
};
http.Response response(Object value) => http.Response(
  jsonEncode(value),
  200,
  headers: {'content-type': 'application/json'},
);

Future<AccountRepository> repository(
  FutureOr<http.Response> Function(http.Request) handler,
) async {
  final account = AccountRepository(
    config: AppConfig(
      apiOrigin: Uri.parse('https://api.example.test'),
      accountOrigin: Uri.parse('https://account.example.test'),
      clientId: 'agentkib-remote-ios',
    ),
    store: MemorySecrets(),
    client: MockClient((request) async {
      if (request.url.path == '/v1/auth/native/login') {
        return response({
          'accessToken': 'a' * 43,
          'refreshToken': 'r' * 43,
          'expiresIn': 600,
          'account': {
            'id': 'owner',
            'username': 'owner',
            'deviceCount': 1,
            'deviceLimit': 3,
            'totpEnabled': false,
          },
        });
      }
      if (request.url.path == '/v1/auth/logout') return response({'ok': true});
      return handler(request);
    }),
  );
  addTearDown(account.dispose);
  await account.login(
    username: 'owner',
    password: 'Synthetic password phrase!',
  );
  return account;
}

void main() {
  test('old descriptors remain readable but cannot offer name editing', () {
    final old = device()..remove('name');
    expect(AccountDevice.fromJson(old).renamable, isFalse);
    expect(AccountDevice.fromJson(old).name, isNull);
    expect(AccountDevice.fromJson(device(null)).renamable, isTrue);
    expect(AccountDevice.fromJson(device()).name, 'Studio');
  });

  test('rename uses PATCH and retains directory connection metadata', () async {
    final account = await repository((request) {
      if (request.method == 'GET') {
        return response({
          'devices': [device()],
        });
      }
      expect(request.method, 'PATCH');
      expect(request.url.path, '/v1/account/devices/$id');
      expect(jsonDecode(request.body), {'name': 'Studio'});
      expect(request.headers.containsKey('origin'), isFalse);
      return response({
        'deviceId': id,
        'controlHost': '$id.control.remote.agentkib.com',
        'name': 'Studio (2)',
      });
    });
    await account.devices();
    final renamed = await account.renameDevice(id, 'Studio');
    expect(renamed.name, 'Studio (2)');
    expect(account.computerAt(address)!.name, 'Studio (2)');
    expect(account.computerAt(address)!.online, isTrue);
  });

  test('late directory responses cannot undo a completed rename', () async {
    final late = Completer<http.Response>();
    var reads = 0;
    final account = await repository((request) {
      if (request.method == 'PATCH') return response(device('New name'));
      return ++reads == 1
          ? response({
              'devices': [device()],
            })
          : late.future;
    });
    await account.devices();
    final pending = account.devices();
    await account.renameDevice(id, 'New name');
    late.complete(
      response({
        'devices': [device('Old name')],
      }),
    );
    expect((await pending).single.name, 'New name');
    expect(account.computerAt(address)!.name, 'New name');
  });

  test(
    'logout clears names and rejects a previous identity directory response',
    () async {
      final late = Completer<http.Response>();
      var reads = 0;
      final account = await repository(
        (_) => ++reads == 1
            ? response({
                'devices': [device()],
              })
            : late.future,
      );
      await account.devices();
      final pending = account.devices();
      final rejected = expectLater(
        pending,
        throwsA(
          isA<AccountException>().having(
            (error) => error.code,
            'code',
            'identity_changed',
          ),
        ),
      );
      await account.logout();
      late.complete(
        response({
          'devices': [device()],
        }),
      );
      await rejected;
      expect(account.cachedDevices, isEmpty);
      expect(account.computerAt(address), isNull);
    },
  );

  test(
    'uncertain rename is sent once and can be observed with a read',
    () async {
      var patches = 0;
      final account = await repository((request) {
        if (request.method == 'PATCH') {
          patches++;
          throw http.ClientException('Synthetic lost response');
        }
        return response({
          'devices': [device('New name')],
        });
      });
      await expectLater(
        account.renameDevice(id, 'New name'),
        throwsA(isA<AccountException>()),
      );
      expect(account.uncertain, isTrue);
      await account.devices();
      expect(account.computerAt(address)!.name, 'New name');
      expect(account.uncertain, isTrue);
      expect(patches, 1);
    },
  );

  test(
    'explicit refresh only unlocks after profile and directory both succeed',
    () async {
      var failDirectory = true, patches = 0;
      final directory = Completer<http.Response>();
      final account = await repository((request) {
        if (request.method == 'PATCH') {
          patches++;
          throw http.ClientException('Synthetic lost response');
        }
        if (request.url.path == '/v1/account') {
          return response({
            'id': 'owner',
            'username': 'owner',
            'deviceCount': 1,
            'deviceLimit': 3,
            'totpEnabled': false,
          });
        }
        return failDirectory
            ? http.Response('{"error":"unavailable"}', 503)
            : directory.future;
      });
      await expectLater(
        account.renameDevice(id, 'New name'),
        throwsA(isA<AccountException>()),
      );
      await expectLater(
        account.refresh(includeDevices: true),
        throwsA(isA<AccountException>()),
      );
      expect(account.uncertain, isTrue);
      failDirectory = false;
      final refresh = account.refresh(includeDevices: true);
      await Future<void>.delayed(Duration.zero);
      expect(account.busy, isTrue);
      expect(account.uncertain, isTrue);
      directory.complete(
        response({
          'devices': [device('New name')],
        }),
      );
      await refresh;
      expect(account.uncertain, isFalse);
      expect(account.busy, isFalse);
      expect(account.computerAt(address)!.name, 'New name');
      expect(patches, 1);
    },
  );

  testWidgets(
    'cloud name overlays a local name without changing its saved value',
    (tester) async {
      final account = await repository(
        (request) => response(
          request.method == 'PATCH'
              ? device('Renamed')
              : {
                  'devices': [device()],
                },
        ),
      );
      const host = SavedHost(address: address, name: 'Local custom name');
      await account.devices();
      await tester.pumpWidget(
        AccountComputerNames(
          account: account,
          child: Directionality(
            textDirection: TextDirection.ltr,
            child: Builder(
              builder: (context) => Text(context.computerName(host)),
            ),
          ),
        ),
      );
      expect(find.text('Studio'), findsOneWidget);
      await account.renameDevice(id, 'Renamed');
      await tester.pump();
      expect(find.text('Renamed'), findsOneWidget);
      expect(host.toJson()['name'], 'Local custom name');
      await account.logout();
      await tester.pump();
      expect(find.text('Local custom name'), findsOneWidget);
    },
  );
}
