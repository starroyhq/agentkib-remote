import 'dart:convert';
import 'dart:io';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:test/test.dart';

void main() {
  final fixture = jsonObject(
    jsonDecode(File('fixtures/remote-contract.json').readAsStringSync()),
  );
  const versions = AgentKibRemoteContract.remoteVersions;
  const features = AgentKibRemoteContract.remoteFeatureVersions;
  const capabilities = AgentKibRemoteContract.remoteCapabilities;

  test(
    'shared info responses advertise separate discovery and conversation versions',
    () {
      expect(
        fixture['contractVersion'],
        AgentKibRemoteContract.remoteContractVersion,
      );
      expect(
        AgentKibRemoteContract.protocolVersion,
        versions['runtime']!['minimum'],
      );
      final conversationVersion =
          AgentKibRemoteContract.conversationProtocolVersion;
      expect(conversationVersion, versions['conversation']!['minimum']);
      final discovery = versions['hostDiscovery']!;
      final infoCapabilities = jsonObject(capabilities['info']);

      final info = jsonObject(fixture['info']);
      for (final transport in ['local', 'lan']) {
        final sample = jsonObject(info[transport]);
        final parsed = HostInfo.fromJson(sample);
        expect(parsed.compatible, isTrue);
        expect(parsed.transport, transport);
        expect(parsed.protocolVersion, discovery['advertised']);
        expect(parsed.conversationProtocolVersion, conversationVersion);
        expect(parsed.capabilities[infoCapabilities['read']], isTrue);
        expect(parsed.capabilities[infoCapabilities['send']], isA<bool>());
        expect(parsed.capabilities[infoCapabilities['approve']], isA<bool>());

        final old = HostInfo.fromJson(
          {...sample}..remove('conversationProtocolVersion'),
        );
        final incompatible = HostInfo.fromJson({
          ...sample,
          'conversationProtocolVersion': conversationVersion + 1,
        });
        expect(old.compatible, isFalse);
        expect(incompatible.compatible, isFalse);
      }
    },
  );

  test(
    'shared access responses decode pairing and registered feature versions',
    () {
      final access = jsonObject(fixture['access']);
      final accessCapabilities = jsonObject(capabilities['access']);
      for (final status in ['unpaired', 'approved']) {
        final sample = jsonObject(access[status]);
        final parsed = Access.fromJson(sample);
        expect(parsed.status, status);
        expect(parsed.approved, status == 'approved');
        expect(parsed.csrfToken, isNotEmpty);
        expect(parsed.bootId, isNotEmpty);
        expect(
          parsed.protocolVersion,
          AgentKibRemoteContract.conversationProtocolVersion,
        );
        expect(parsed.readStateVersion, features['readStateVersion']);
        if (parsed.approved) {
          expect(parsed.device?.send, isTrue);
          expect(parsed.device?.approve, isTrue);
          expect(parsed.taskSummaryVersion, features['taskSummaryVersion']);
          expect(parsed.pendingInteractions, isNotNull);
          expect(
            jsonObject(
              sample[accessCapabilities['pendingInteractions']],
            )['version'],
            features['pendingInteractions'],
          );
        } else {
          expect(parsed.device, isNull);
          expect(parsed.pendingInteractions, isNull);
        }
      }
    },
  );

  test('shared error responses cover every declared HTTP and IPC shape', () {
    const contract = AgentKibRemoteContract.remoteErrorContract;
    const codes = AgentKibRemoteContract.remoteErrorCodes;
    final errors = jsonObject(fixture['errors']);
    expect(errors.keys, unorderedEquals(contract.keys));
    expect(codes.keys, unorderedEquals(contract.keys));
    expect(codes.values.toSet(), hasLength(codes.length));

    for (final name in contract.keys) {
      final spec = jsonObject(contract[name]);
      final sample = jsonObject(errors[name]);
      final code = codes[name]!;
      expect(spec['code'], code, reason: name);
      final http = spec['http'];
      if (http != null) {
        final httpSpec = jsonObject(http);
        expect(sample['http'], {
          'status': httpSpec['status'],
          'body': {'error': code},
        }, reason: name);
        expect(
          sample['httpStatusOverrides'],
          httpSpec['overrides'],
          reason: name,
        );
      } else {
        expect(sample['http'], isNull, reason: name);
        expect(sample['httpStatusOverrides'], isNull, reason: name);
      }

      final ipc = jsonObject(spec['ipc']);
      _expectIpc(ipc, sample['ipc'], code, name);
      final additional = jsonObject(ipc['additional'] ?? const {});
      final examples = jsonObject(sample['additionalIpc'] ?? const {});
      expect(examples.keys, unorderedEquals(additional.keys), reason: name);
      for (final variant in additional.keys) {
        _expectIpc(
          jsonObject(additional[variant]),
          examples[variant],
          code,
          '$name/$variant',
        );
      }
    }
  });
}

void _expectIpc(JsonMap spec, Object? sample, String code, String name) {
  switch (spec['kind']) {
    case 'none':
      expect(sample, isNull, reason: name);
    case 'transport':
      expect(sample, {'error': code}, reason: name);
    case 'rpc':
      final error = jsonObject(jsonObject(sample)['error']);
      expect(error['code'], spec['rpcCode'], reason: name);
      if (spec['detail'] case final String detail) {
        expect(error['data'], {'detail': detail}, reason: name);
      }
    case 'result':
      expect(jsonObject(sample)['result'], {
        spec['field']: spec['reason'],
        'status': ?spec['status'],
      }, reason: name);
    default:
      fail('Unsupported IPC response shape for $name');
  }
}
