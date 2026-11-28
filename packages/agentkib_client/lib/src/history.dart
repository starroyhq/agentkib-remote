import 'conversation.dart';
import 'conversation_tools.dart';
import 'models.dart';

List<ConversationItem> _removePersistedOverlays(
  List<ConversationItem> previous,
  List<ConversationItem> incoming,
  bool preserve,
) {
  final finished = incoming
      .where(
        (v) =>
            v.kind == 'agent-message' &&
            v.messagePhase == 'final_answer' &&
            v.turnId != null,
      )
      .map((v) => v.turnId)
      .toSet();
  final first = <String, ConversationItem>{};
  for (final item in incoming) {
    if (item.turnId != null) first.putIfAbsent(item.turnId!, () => item);
  }
  final completed = preserve
      ? finished.where((id) => first[id]?.kind == 'user-message').toSet()
      : finished;
  final persisted = {
    for (final v in incoming.where((v) => !v.ephemeral)) v.id: v,
  };
  final persistedIds = preserve
      ? incoming
            .where(
              (v) =>
                  !v.ephemeral &&
                  v.turnId != null &&
                  finished.contains(v.turnId),
            )
            .map((v) => v.id)
            .toSet()
      : <String>{};
  return previous.where((item) {
    if (!item.ephemeral) return true;
    final native = persisted[item.id];
    if (native != null &&
        item.content.length > native.content.length &&
        item.content.startsWith(native.content)) {
      // An HTTP page can have been captured before newer text deltas arrived.
      // Its final-answer phase alone cannot roll that same message backward.
      return true;
    }
    if (item.truncated &&
        native != null &&
        native.content.startsWith(item.content) &&
        (!native.truncated || native.content.length > item.content.length)) {
      return false;
    }
    return !persistedIds.contains(item.id) && !completed.contains(item.turnId);
  }).toList();
}

/// Preserve page order and anchors, including older records recovered before a
/// bounded native tail. Equal text is never used as an identity.
List<ConversationItem> mergeOrderedHistory(
  List<ConversationItem> previous,
  List<ConversationItem> incoming, {
  bool older = false,
  bool preserveOutsideCoverage = false,
  List<String> beforeItemIds = const [],
  List<String> afterItemIds = const [],
}) {
  final page = {for (final item in incoming) item.id: item}.values.toList();
  final ids = page.map((v) => v.id).toSet();
  final loaded = {for (final item in previous) item.id: item}.values.toList();
  final retainedIds = _removePersistedOverlays(
    loaded,
    page,
    preserveOutsideCoverage,
  ).map((v) => v.id).toSet();
  final retained = loaded
      .where((v) => retainedIds.contains(v.id) || ids.contains(v.id))
      .toList();
  final prefix = <ConversationItem>[],
      gaps = <String, List<ConversationItem>>{};
  String? anchor;
  for (final item in retained) {
    if (ids.contains(item.id)) {
      anchor = item.id;
      gaps[anchor] = [];
    } else if (anchor == null) {
      prefix.add(item);
    } else {
      gaps[anchor]!.add(item);
    }
  }
  if (anchor == null) {
    final boundary = retained.indexWhere((v) => beforeItemIds.contains(v.id));
    if (boundary >= 0) {
      return List.unmodifiable([
        ...retained.take(boundary),
        ...page,
        ...retained.skip(boundary),
      ]);
    }
    final after = retained.lastIndexWhere((v) => afterItemIds.contains(v.id));
    if (after >= 0) {
      return List.unmodifiable([
        ...retained.take(after + 1),
        ...page,
        ...retained.skip(after + 1),
      ]);
    }
    return List.unmodifiable(
      older ? [...page, ...retained] : [...retained, ...page],
    );
  }
  final suffix = gaps.remove(anchor)!;
  return List.unmodifiable([
    ...prefix,
    for (final item in page) ...[item, ...?gaps[item.id]],
    ...suffix,
  ]);
}

class NativeHistoryCoverage {
  NativeHistoryCoverage({
    this.items = const [],
    this.authoritativeTurnIds = const {},
    this.removedTurnIds = const {},
    this.removedItemIds = const {},
    this.removedEphemeralItemIds = const {},
    this.preserveOutsideCoverage = false,
  });
  final List<ConversationItem> items;
  final Set<String> authoritativeTurnIds,
      removedTurnIds,
      removedItemIds,
      removedEphemeralItemIds;
  final bool preserveOutsideCoverage;
}

Set<String> _retiredFollowerToolIds(
  Set<String> removedItemIds,
  Set<String> removedEphemeralItemIds,
) => {
  for (final id in removedItemIds) ?nativeIdOfClaudeFollowerTool(id),
  for (final id in removedEphemeralItemIds) ?nativeIdOfClaudeFollowerTool(id),
};

bool _retiresEphemeralItem(
  ConversationItem item,
  Set<String> removedEphemeralItemIds,
  Set<String> retiredFollowerToolIds,
) {
  if (!item.ephemeral) return false;
  final wireId = sessionStreamItemWireId(item);
  if (removedEphemeralItemIds.contains(item.id) ||
      removedEphemeralItemIds.contains(wireId)) {
    return true;
  }
  final nativeFromWire = nativeIdOfClaudeFollowerTool(wireId);
  if (nativeFromWire != null &&
      removedEphemeralItemIds.contains(nativeFromWire)) {
    return true;
  }
  return item.kind == 'tool-summary' &&
      retiredFollowerToolIds.contains(item.id);
}

List<ConversationItem> mergeNativeCoverage(
  List<ConversationItem> history,
  NativeHistoryCoverage coverage,
) {
  final excluded = {
    ...coverage.authoritativeTurnIds,
    ...coverage.removedTurnIds,
  };
  final retiredFollowerTools = _retiredFollowerToolIds(
    coverage.removedItemIds,
    coverage.removedEphemeralItemIds,
  );
  final visible = history
      .where(
        (v) =>
            !coverage.removedItemIds.contains(v.id) &&
            !excluded.contains(v.turnId) &&
            !_retiresEphemeralItem(
              v,
              coverage.removedEphemeralItemIds,
              retiredFollowerTools,
            ),
      )
      .toList();
  final loaded = {for (final item in history) item.id: item};
  final native =
      _removePersistedOverlays(
            coverage.items,
            visible,
            coverage.preserveOutsideCoverage,
          )
          .where((v) {
            if (coverage.removedItemIds.contains(v.id) ||
                coverage.removedTurnIds.contains(v.turnId) ||
                _retiresEphemeralItem(
                  v,
                  coverage.removedEphemeralItemIds,
                  retiredFollowerTools,
                )) {
              return false;
            }
            final existing = loaded[v.id];
            // Leaving the history row in place also keeps its native ordering.
            if (v.ephemeral &&
                v.kind == 'tool-summary' &&
                existing != null &&
                existing.kind == 'tool-summary' &&
                !existing.ephemeral) {
              return false;
            }
            return true;
          })
          .map((item) {
            final old = loaded[item.id];
            if (item.truncated &&
                old != null &&
                old.content.length > item.content.length &&
                old.content.startsWith(item.content)) {
              return ConversationItem.fromJson({
                ...item.json,
                'content': old.content,
                'truncated': old.truncated,
              });
            }
            return item;
          })
          .toList();
  return mergeOrderedHistory(
    visible,
    native,
    preserveOutsideCoverage: coverage.preserveOutsideCoverage,
  );
}

/// Stateless convenience; prefer [ConversationHistory] to retain tombstones
/// across delayed history pages and consecutive bounded snapshots.
List<ConversationItem> mergeHistoryWithSnapshot(
  List<ConversationItem> history,
  SessionStreamEvent event,
  List<ConversationItem> overlay,
) => mergeNativeCoverage(
  history,
  NativeHistoryCoverage(
    items: overlay,
    authoritativeTurnIds: _ids(event.payload['authoritativeTurnIds']),
    removedTurnIds: _ids(event.payload['removedTurnIds']),
    removedItemIds: _ids(event.payload['removedItemIds']),
    removedEphemeralItemIds: _ids(event.payload['removedEphemeralItemIds']),
    preserveOutsideCoverage:
        event.payload['preserveItemsOutsideCoverage'] == true,
  ),
);

Set<String> _ids(Object? value) =>
    value == null ? {} : (value as List).cast<String>().toSet();

/// UI-facing merge state. Capture [generation] before a page request and pass it
/// to [mergePage]; a cache epoch reset then rejects stale in-flight results.
/// [applyStream] returns true when an authoritative history reread is required.
class ConversationHistory {
  List<ConversationItem> _items = const [], _sourceItems = const [];
  NativeHistoryCoverage _coverage = NativeHistoryCoverage();
  String? _historyCacheEpoch;
  int _generation = 0;
  String? nextCursor;

  /// The page [nextCursor] came from. An older page goes right before it, so
  /// pages read after [restartPaging] fill the space up to what is shown.
  List<String> _cursorPage = const [];
  List<String> warnings = const [];
  List<ConversationItem> get items => _items;
  int get generation => _generation;
  String? get historyCacheEpoch => _historyCacheEpoch;

  void clear() {
    _generation++;
    _items = _sourceItems = const [];
    _coverage = NativeHistoryCoverage();
    _historyCacheEpoch = null;
    nextCursor = null;
    _cursorPage = const [];
    warnings = const [];
  }

  bool applyStream(ConversationUpdate update) {
    final event = update.event.sessionEvent;
    if (event == null ||
        update.state.resyncRequired != null ||
        event.cursor != update.state.cursor ||
        event.seq != update.state.seq) {
      return false;
    }
    final snapshot = event.type == 'snapshot';
    final p = event.payload;
    if (!snapshot &&
        event.type != 'item-upsert' &&
        !(event.type == 'text-delta' && p['itemId'] is String)) {
      // Live state and fallback stream text do not change message coverage.
      // Retain list identity so a token/state burst does not regroup history.
      return event.type == 'invalidate' &&
          _ids(p['domains']).contains('history');
    }
    final cacheEpoch = snapshot ? p['historyCacheEpoch'] as String? : null;
    final reset = cacheEpoch != null && cacheEpoch != _historyCacheEpoch;
    if (reset) {
      clear();
      _historyCacheEpoch = cacheEpoch;
    }
    final removedTurns = {
      ..._coverage.removedTurnIds,
      if (snapshot) ..._ids(p['removedTurnIds']),
    };
    final removedItems = {
      ..._coverage.removedItemIds,
      if (snapshot) ..._ids(p['removedItemIds']),
    };
    final removedEphemeralItems = {
      ..._coverage.removedEphemeralItemIds,
      if (snapshot) ..._ids(p['removedEphemeralItemIds']),
    };
    final retiredFollowerTools = _retiredFollowerToolIds(
      removedItems,
      removedEphemeralItems,
    );
    final preserve = snapshot
        ? p['preserveItemsOutsideCoverage'] == true
        : _coverage.preserveOutsideCoverage;
    final replace = snapshot && p['replaceItems'] == true;
    // Match wire IDs here so a persisted HTTP tool remains available for
    // reconciliation when a full snapshot replaces stream previews.
    final replacedIds = _sourceItems.map(sessionStreamItemWireId).toSet();
    _sourceItems = update.state.items;
    _coverage = NativeHistoryCoverage(
      items: _sourceItems,
      authoritativeTurnIds: snapshot
          ? _ids(p['authoritativeTurnIds'])
          : _coverage.authoritativeTurnIds,
      removedTurnIds: removedTurns,
      removedItemIds: removedItems,
      removedEphemeralItemIds: removedEphemeralItems,
      preserveOutsideCoverage: preserve,
    );
    _items = mergeNativeCoverage(
      _items
          .where(
            (v) =>
                !_retiresEphemeralItem(
                  v,
                  removedEphemeralItems,
                  retiredFollowerTools,
                ) &&
                (!replace ||
                    preserve ||
                    !v.ephemeral && !replacedIds.contains(v.id)),
          )
          .toList(),
      _coverage,
    );
    return reset ||
        event.type == 'invalidate' && _ids(p['domains']).contains('history');
  }

  bool mergePage(
    ConversationEventPage page, {
    bool older = false,
    int? generation,
  }) {
    if (generation != null && generation != _generation) return false;
    final empty = _items.isEmpty;
    _items = mergeNativeCoverage(
      mergeOrderedHistory(
        _items,
        page.events,
        older: older,
        preserveOutsideCoverage: _coverage.preserveOutsideCoverage,
        beforeItemIds: older ? _cursorPage : const [],
      ),
      _coverage,
    );
    if (older || empty || nextCursor == null) {
      nextCursor = page.nextCursor;
      _cursorPage = [for (final item in page.events) item.id];
    }
    warnings = older
        ? List.unmodifiable({...warnings, ...page.warnings})
        : List.unmodifiable(page.warnings);
    return true;
  }

  /// Merges [latest], the newest page read just now, and pages on from its
  /// cursor: the computer keeps a cursor only for a while, so the one from an
  /// earlier read may be gone. Returns false when [generation] is stale.
  bool restartPaging(ConversationEventPage latest, {required int generation}) {
    if (!mergePage(latest, generation: generation)) return false;
    nextCursor = latest.nextCursor;
    _cursorPage = [for (final item in latest.events) item.id];
    return true;
  }
}
