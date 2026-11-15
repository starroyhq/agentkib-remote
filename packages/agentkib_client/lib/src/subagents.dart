import 'models.dart';

const _statuses = {
  'starting',
  'running',
  'waiting-input',
  'waiting-approval',
  'completed',
  'failed',
  'stopped',
  'unknown',
};

String _text(
  JsonMap value,
  String key, {
  int maximum = 256,
  bool codePoints = false,
}) {
  final text = value[key];
  if (text is! String ||
      text.isEmpty ||
      (codePoints ? text.runes.length : text.length) > maximum) {
    throw FormatException('Invalid subagent $key');
  }
  return text;
}

void _fields(
  JsonMap value, {
  List<String> strings = const [],
  List<String> integers = const [],
}) {
  for (final key in strings) {
    if (value[key] != null && value[key] is! String) {
      throw FormatException('Invalid subagent $key');
    }
  }
  for (final key in integers) {
    if (value[key] != null && value[key] is! int) {
      throw FormatException('Invalid subagent $key');
    }
  }
}

// Conversation items elsewhere are lazy wire models. This read-only page must
// reject invalid rendering fields before the Sheet retains them: a parse error
// then becomes a history error, instead of throwing during a parent UI build.
void _validateItem(ConversationItem item) {
  _text(item.json, 'id', maximum: 1024);
  _text(item.json, 'kind');
  _fields(
    item.json,
    strings: ['content', 'tool_name', 'tool_status'],
    integers: ['duration_ms', 'attachment_count'],
  );
  final tool = item.tool;
  if (tool == null) return;
  _fields(tool.json, strings: ['kind', 'title']);
  final agent = tool.agent;
  if (agent != null) _fields(agent.json, strings: ['action', 'name']);
  final mcp = tool.mcp;
  if (mcp != null) _fields(mcp.json, strings: ['server', 'tool']);
  for (final location in tool.locations) {
    _fields(location.json, strings: ['path'], integers: ['line']);
  }
  for (final entry in tool.content) {
    switch (entry) {
      case ConversationToolTextContent():
        _fields(entry.json, strings: ['label', 'text']);
      case ConversationToolTerminalContent():
        _fields(
          entry.json,
          strings: ['command', 'output'],
          integers: ['exit_code'],
        );
      case ConversationToolDiffContent():
        _fields(
          entry.json,
          strings: ['path', 'change', 'move_path', 'preview'],
          integers: ['added', 'removed'],
        );
    }
  }
}

/// A child can be read only through its authorized parent. Its identity is
/// opaque; it is never a path or a normal, independently controllable session.
class SubagentSummary extends WireModel {
  SubagentSummary.fromJson(super.value) {
    _text(json, 'id');
    _text(json, 'name', codePoints: true);
    if (!{
          'codex',
          'claude-code',
          'deepseek-harness',
          'devin',
        }.contains(json['agent']) ||
        json['status'] is! String ||
        json['readable'] is! bool) {
      throw const FormatException('Invalid subagent');
    }
    if (json['parentId'] != null) _text(json, 'parentId');
    if (json['updatedAt'] != null) _text(json, 'updatedAt', maximum: 64);
  }

  String get id => string('id');
  String? get parentId => optionalString('parentId');
  String get name => string('name');
  String get agent => string('agent');
  String get status =>
      _statuses.contains(json['status']) ? string('status') : 'unknown';
  String? get updatedAt => optionalString('updatedAt');
  bool get readable => flag('readable');
  bool get active => const {
    'starting',
    'running',
    'waiting-input',
    'waiting-approval',
  }.contains(status);
}

/// Versioned independently from conversation controls. Unknown versions never
/// become a guessed list of running agents.
class SubagentCatalog extends WireModel {
  SubagentCatalog.fromJson(super.value) {
    if (version != 1) {
      throw const FormatException('Unsupported subagent protocol');
    }
    _text(json, 'sessionId');
    if (json['available'] != null && json['available'] is! bool) {
      throw const FormatException('Invalid subagent availability');
    }
    if (json['partial'] != null && json['partial'] is! bool) {
      throw const FormatException('Invalid subagent projection');
    }
    final raw = json['agents'];
    if (raw is! List || raw.length > 256) {
      throw const FormatException('Invalid subagent list');
    }
    final children = agents;
    final byId = <String, SubagentSummary>{};
    for (final entry in children) {
      if (byId.containsKey(entry.id) || entry.parentId == entry.id) {
        throw const FormatException('Invalid subagent identity');
      }
      byId[entry.id] = entry;
    }
    for (final entry in children) {
      final visited = <String>{entry.id};
      var ancestor = entry.parentId;
      while (ancestor != null && byId.containsKey(ancestor)) {
        if (!visited.add(ancestor)) {
          throw const FormatException('Cyclic subagent hierarchy');
        }
        ancestor = byId[ancestor]!.parentId;
      }
    }
  }

  int get version => integer('version');
  String get sessionId => string('sessionId');
  List<SubagentSummary> get agents =>
      list('agents', (value) => SubagentSummary.fromJson(jsonObject(value)));
  bool get truncated => flag('truncated');
  bool get partial => flag('partial');
}

class SubagentEventPage extends ConversationEventPage {
  SubagentEventPage.fromJson(super.value) : super.fromJson() {
    if (integer('version') != 1) {
      throw const FormatException('Unsupported subagent protocol');
    }
    _text(json, 'sessionId');
    _text(json, 'subagentId');
    if (json['epoch'] != null) _text(json, 'epoch');
    final page = events;
    if (page.length > 100 || (nextCursor?.length ?? 0) > 1024) {
      throw const FormatException('Invalid subagent history');
    }
    for (final item in page) {
      _validateItem(item);
    }
  }

  int get version => integer('version');
  String get sessionId => string('sessionId');
  String get subagentId => string('subagentId');
  String? get epoch => optionalString('epoch');
}
