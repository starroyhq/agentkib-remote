import 'models.dart';

Object conversationMergeKey(ConversationItem item) =>
    item.blockIdentity ?? item.id;

const _maxProvedHistoryTurns = 4096;

Map<String, String> rememberProvedHistoryScopes(
  Map<String, String> previous,
  List<ConversationItem> rows, {
  String? sourceScope,
}) {
  final proved = <String, String?>{};
  for (final item in rows) {
    final turn = item.turnId;
    final scope = sourceScope ?? item.blockIdentity?.scope;
    if (item.ephemeral || turn == null || turn.isEmpty || scope == null) {
      continue;
    }
    if (!proved.containsKey(turn)) {
      proved[turn] = scope;
    } else if (proved[turn] != scope) {
      proved[turn] = null;
    }
  }
  Map<String, String>? next;
  for (final entry in proved.entries) {
    final scope = entry.value;
    if (scope == null || previous[entry.key] == scope) continue;
    next ??= {...previous};
    next.remove(entry.key);
    next[entry.key] = scope;
    if (next.length > _maxProvedHistoryTurns) next.remove(next.keys.first);
  }
  return next == null ? previous : Map.unmodifiable(next);
}

bool inProvedConversationScope(
  ConversationItem item,
  Map<String, String> scopes, {
  String? sourceScope,
  bool retainNativeHistory = false,
}) =>
    retainNativeHistory && !item.ephemeral ||
    !isForeignConversationBlock(
      scopes,
      item.turnId,
      item.blockIdentity,
      sourceScope: sourceScope,
    );

bool isForeignConversationBlock(
  Map<String, String> scopes,
  Object? turn,
  ConversationBlockIdentity? identity, {
  String? sourceScope,
}) {
  final scope = sourceScope ?? scopes[turn];
  return scope != null && identity != null && scope != identity.scope;
}

bool hasOnlyForeignBlockSources(
  Iterable<ConversationItem> rows,
  String? sourceScope, {
  Object? snapshotSourceScope,
}) {
  if (sourceScope == null) return false;
  final declared = conversationBlockSourceScope(snapshotSourceScope);
  if (declared != null) return declared != sourceScope;
  var foreign = false;
  for (final row in rows) {
    final scope = row.blockIdentity?.scope;
    if (scope == sourceScope) return false;
    if (scope != null) foreign = true;
  }
  return foreign;
}

/// Identify a foreign generation for deduplicating a history reread. Mixed
/// stamps cannot name a generation without an explicit snapshot source.
String? foreignConversationBlockSource(
  Iterable<ConversationItem> rows,
  String sourceScope, {
  Object? snapshotSourceScope,
}) {
  final declared = conversationBlockSourceScope(snapshotSourceScope);
  if (declared != null) return declared != sourceScope ? declared : null;
  String? candidate;
  for (final row in rows) {
    final scope = row.blockIdentity?.scope;
    if (scope == null) continue;
    if (scope == sourceScope || candidate != null && candidate != scope) {
      return null;
    }
    candidate = scope;
  }
  return candidate;
}

bool hasSameProvenBlock(ConversationItem first, ConversationItem second) =>
    first.blockIdentity != null && first.blockIdentity == second.blockIdentity;

ConversationItem preferConversationAuthority(
  ConversationItem old,
  ConversationItem incoming,
) {
  if (!hasSameProvenBlock(old, incoming)) return incoming;
  if (incoming.ephemeral && !old.ephemeral) return old;
  // Once the native block is available a preview never supplies its text.
  if (!incoming.ephemeral &&
      !old.ephemeral &&
      incoming.truncated &&
      old.content.length > incoming.content.length &&
      old.content.startsWith(incoming.content)) {
    return ConversationItem.fromJson({
      ...incoming.json,
      'content': old.content,
      'truncated': old.truncated,
    });
  }
  return incoming;
}

List<ConversationItem> mergeBlockItems(
  List<ConversationItem> previous,
  List<ConversationItem> incoming,
) {
  if (!previous.any((item) => item.blockIdentity != null) &&
      !incoming.any((item) => item.blockIdentity != null)) {
    final items = previous.where((item) => !item.activityOnly).toList();
    final positions = {for (var i = 0; i < items.length; i++) items[i].id: i};
    for (final item in incoming) {
      if (item.activityOnly) continue;
      final index = positions[item.id];
      if (index == null) {
        positions[item.id] = items.length;
        items.add(item);
      } else {
        items[index] = item;
      }
    }
    return List.unmodifiable(items);
  }
  final items = <ConversationItem?>[];
  final positions = <ConversationBlockIdentity, int>{};
  final wirePositions = <String, int>{};
  void remove(int position) {
    final old = items[position];
    if (old == null) return;
    positions.remove(old.blockIdentity);
    wirePositions.remove(old.id);
    items[position] = null;
  }

  void insert(ConversationItem item) {
    if (item.activityOnly) return;
    final identity = item.blockIdentity;
    final wireIndex = wirePositions[item.id];
    final index = positions[identity] ?? wireIndex ?? items.length;
    if (index < items.length) {
      final old = items[index];
      if (old != null) {
        if ((old.blockIdentity != null || identity != null) &&
            item.ephemeral &&
            !old.ephemeral) {
          return;
        }
        item = preferConversationAuthority(old, item);
      }
      remove(index);
      if (wireIndex != null && wireIndex != index) remove(wireIndex);
    } else {
      items.add(null);
    }
    if (identity != null) positions[identity] = index;
    wirePositions[item.id] = index;
    items[index] = item;
  }

  for (final item in previous) {
    insert(item);
  }
  for (final item in incoming) {
    insert(item);
  }
  return orderConversationBlocks(items.nonNulls.toList());
}

// A retired preview can reappear in a replay after its native row has scrolled
// out of the bounded state. Retain a bounded set of identities, never text.
const _maxSettledBlocks = 4096;

Set<ConversationBlockIdentity> rememberSettledBlocks(
  Set<ConversationBlockIdentity> settled,
  List<ConversationItem> items,
) {
  Set<ConversationBlockIdentity>? next;
  for (final item in items) {
    final identity = item.blockIdentity;
    if (item.ephemeral ||
        identity == null ||
        (next ?? settled).contains(identity)) {
      continue;
    }
    next ??= {...settled};
    next.add(identity);
    if (next.length > _maxSettledBlocks) next.remove(next.first);
  }
  return next == null ? settled : Set.unmodifiable(next);
}

/// Sort only known blocks of the same API message in the same visible run.
/// Unrelated messages, user input and compaction keep their existing positions.
List<ConversationItem> orderConversationBlocks(List<ConversationItem> items) {
  for (var start = 0; start < items.length;) {
    final identity = items[start].blockIdentity;
    final turn = items[start].turnId;
    if (identity == null || turn == null || turn.isEmpty) {
      start++;
      continue;
    }
    var end = start + 1;
    while (end < items.length) {
      final next = items[end].blockIdentity;
      if (next == null ||
          next.scope != identity.scope ||
          next.message != identity.message ||
          items[end].turnId != turn) {
        break;
      }
      end++;
    }
    if (end - start > 1) {
      final run = [for (var i = start; i < end; i++) (i, items[i])]
        ..sort((left, right) {
          final a = left.$2.blockIdentity!;
          final b = right.$2.blockIdentity!;
          final byPosition = a.index.compareTo(b.index);
          return byPosition != 0 ? byPosition : left.$1.compareTo(right.$1);
        });
      items.setRange(start, end, run.map((row) => row.$2));
    }
    start = end;
  }
  assert(_uniqueProvenBlocks(items), 'Repeated conversation block identities');
  return List.unmodifiable(items);
}

bool _uniqueProvenBlocks(Iterable<ConversationItem> items) {
  final seen = <ConversationBlockIdentity>{};
  return items.every((item) {
    final identity = item.blockIdentity;
    return identity == null || seen.add(identity);
  });
}
