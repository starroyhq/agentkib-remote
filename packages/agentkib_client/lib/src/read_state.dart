import 'models.dart';

/// Agents whose provider supports host-authoritative read state and manual
/// read/unread marking.
const readStateMarkAgents = <String>{'codex', 'claude-code', 'devin'};

/// Host-authoritative reading state. Versions are opaque equality tokens;
/// execution status and history timestamps are never reading cursors.
class ConversationReadState extends WireModel {
  ConversationReadState.fromJson(super.value) {
    if (!{'codex-native', 'agentkib'}.contains(source) ||
        !{'read', 'unread', 'unknown'}.contains(status) ||
        !{'current', 'stale'}.contains(freshness) ||
        !_nullableId(json['version']) ||
        (json['canAcknowledge'] != null && json['canAcknowledge'] is! bool)) {
      throw const FormatException('Invalid conversation read state');
    }
    if (json['firstUnread'] != null) {
      final first = jsonObject(json['firstUnread']);
      if (first['type'] == 'result') {
        if (!_id(first['resultId']) || !_nullableId(first['turnId'])) {
          throw const FormatException('Invalid first unread result');
        }
      } else if (first['type'] != 'threadStart') {
        throw const FormatException('Invalid first unread type');
      }
    }
    if (json['latestResult'] != null) {
      final result = jsonObject(json['latestResult']);
      if (!_id(result['id']) ||
          !_nullableId(result['turnId']) ||
          !_nullableId(result['itemId']) ||
          !{
            'completed',
            'failed',
            'cancelled',
            'ended',
          }.contains(result['outcome']) ||
          (result['completedAt'] != null &&
              (result['completedAt'] is! String ||
                  dateValue(result['completedAt']) == null))) {
        throw const FormatException('Invalid latest result');
      }
    }
  }
  static bool _id(Object? value) =>
      value is String && value.isNotEmpty && value.length <= 4096;
  static bool _nullableId(Object? value) => value == null || _id(value);
  String get source => string('source');
  String get status => string('status');
  String get freshness => string('freshness');
  String? get version => optionalString('version');
  JsonMap? get firstUnread =>
      json['firstUnread'] == null ? null : jsonObject(json['firstUnread']);
  ConversationResult? get latestResult => json['latestResult'] == null
      ? null
      : ConversationResult.fromJson(jsonObject(json['latestResult']));
  bool get current =>
      freshness == 'current' && status != 'unknown' && version != null;
  bool get canAcknowledge => json['canAcknowledge'] != false;
  bool get canAutoAcknowledge => unread && current && canAcknowledge;

  /// Whether this state carries a verified current status and version usable
  /// for an explicit `mark: "read" | "unread"` update.
  bool get canManualMark =>
      current && canAcknowledge && (status == 'read' || status == 'unread');
  bool get unread => status == 'unread';
  bool get emptyThreadUnread =>
      unread && firstUnread?['type'] == 'threadStart' && latestResult == null;
  ConversationReadState get stale =>
      ConversationReadState.fromJson({...json, 'freshness': 'stale'});
}

class ConversationResult extends WireModel {
  ConversationResult.fromJson(super.value);
  String get id => string('id');
  String? get turnId => optionalString('turnId');
  String? get itemId => optionalString('itemId');
  String get outcome => string('outcome');
  DateTime? get completedAt => dateValue(json['completedAt']);
}
