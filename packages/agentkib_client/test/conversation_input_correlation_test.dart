import 'dart:convert';
import 'dart:io';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:test/test.dart';

void main() {
  final fixture = jsonObject(
    jsonDecode(
      File('fixtures/conversation-input-correlation.json').readAsStringSync(),
    ),
  );

  test(
    'reads the authoritative input request ID separately from the row ID',
    () {
      final item = ConversationItem.fromJson(
        jsonObject(fixture['managedInsertion']),
      );
      expect(item.clientUserMessageId, '00000000-0000-4000-8000-000000000102');
      expect(item.clientUserMessageId, isNot(item.id));
      expect(
        ConversationItem.fromJson({'id': item.id}).clientUserMessageId,
        isNull,
      );
    },
  );

  test(
    'distinguishes verified native ID, explicit null, and missing evidence',
    () {
      ControlReceipt receipt(String key) =>
          ControlReceipt.fromJson(jsonObject(fixture[key]));
      final terminal = receipt('terminalReceipt');
      expect(terminal.status, 'accepted');
      expect(
        terminal.ack?.nativeMessageId,
        '00000000-0000-4000-8000-000000000005',
      );
      expect(terminal.ack?.endsNativeMessageWait, isFalse);
      final exited = receipt('exitedWriterReceipt');
      expect(exited.status, 'unknown');
      expect(exited.ack?.nativeMessageId, isNull);
      expect(exited.ack?.endsNativeMessageWait, isTrue);
      expect(receipt('pendingReceipt').ack, isNull);
      expect(
        ControlResult.fromJson({'accepted': true}).endsNativeMessageWait,
        isFalse,
      );
      final malformed = ControlResult.fromJson({'nativeMessageId': 1});
      expect(malformed.nativeMessageId, isNull);
      expect(malformed.endsNativeMessageWait, isFalse);
    },
  );
}
