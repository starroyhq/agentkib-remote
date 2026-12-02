import 'conversation.dart';
import 'conversation_block_merge.dart';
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
  final proved = {
    for (final item in incoming)
      if (!item.ephemeral && item.blockIdentity != null) item.blockIdentity!,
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
    if (item.activityOnly) return false;
    final identity = item.blockIdentity;
    if (identity != null && proved.contains(identity)) return false;
    // A complete native turn can retire the preview even when the host omits
    // its optional identity. A bounded tail alone still cannot do so.
    final native = persisted[item.id];
    final legacyMatch =
        native != null && (identity == null || native.blockIdentity == null);
    if (legacyMatch &&
        item.content.length > native.content.length &&
        item.content.startsWith(native.content)) {
      // An HTTP page can have been captured before newer text deltas arrived.
      // Its final-answer phase alone cannot roll that same message backward.
      return true;
    }
    if (item.truncated &&
        legacyMatch &&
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
  final loaded = mergeBlockItems(const [], previous);
  final authority = {
    for (final item in loaded)
      if (!item.ephemeral && item.blockIdentity != null)
        item.blockIdentity!: item,
  };
  final confirmedById = {
    for (final item in loaded)
      if (!item.ephemeral) item.id: item,
  };
  final page = mergeBlockItems(
    const [],
    incoming.map((item) {
      final identity = item.blockIdentity;
      final old = authority[identity];
      if (old != null) return preferConversationAuthority(old, item);
      final confirmed = confirmedById[item.id];
      if (confirmed != null) {
        final previousIdentity = confirmed.blockIdentity;
        // A preview or an older continuation can share a transport ID with
        // confirmed history. Neither supersedes an already established row.
        if (item.ephemeral && (identity != null || previousIdentity != null) ||
            older &&
                identity != null &&
                previousIdentity != null &&
                identity.scope != previousIdentity.scope) {
          return confirmed;
        }
      }
      return item;
    }).toList(),
  );
  final identityByWireId = {
    for (final item in [...loaded, ...page])
      if (item.blockIdentity != null) item.id: item.blockIdentity!,
  };
  Object keyOf(ConversationItem item) =>
      item.blockIdentity ?? identityByWireId[item.id] ?? item.id;
  final ids = page.map(keyOf).toSet();
  final pageWireKeys = {for (final item in page) item.id: keyOf(item)};
  Object? anchorOf(ConversationItem item) {
    final key = keyOf(item);
    return ids.contains(key) ? key : pageWireKeys[item.id];
  }

  final retainedIds = _removePersistedOverlays(
    loaded,
    page,
    preserveOutsideCoverage,
  ).map(keyOf).toSet();
  final retained = loaded
      .where((v) => retainedIds.contains(keyOf(v)) || anchorOf(v) != null)
      .toList();
  final prefix = <ConversationItem>[],
      gaps = <Object, List<ConversationItem>>{};
  Object? anchor;
  for (final item in retained) {
    final key = anchorOf(item);
    if (key != null) {
      anchor = key;
      gaps.putIfAbsent(anchor, () => []);
    } else if (anchor == null) {
      prefix.add(item);
    } else {
      gaps[anchor]!.add(item);
    }
  }
  if (anchor == null) {
    final boundary = retained.indexWhere((v) => beforeItemIds.contains(v.id));
    if (boundary >= 0) {
      return orderConversationBlocks([
        ...retained.take(boundary),
        ...page,
        ...retained.skip(boundary),
      ]);
    }
    final after = retained.lastIndexWhere((v) => afterItemIds.contains(v.id));
    if (after >= 0) {
      return orderConversationBlocks([
        ...retained.take(after + 1),
        ...page,
        ...retained.skip(after + 1),
      ]);
    }
    return orderConversationBlocks(
      older ? [...page, ...retained] : [...retained, ...page],
    );
  }
  final suffix = gaps.remove(anchor)!;
  return orderConversationBlocks([
    ...prefix,
    for (final item in page) ...[item, ...?gaps[keyOf(item)]],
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
    this.blockSourceScope,
    Map<String, String>? authoritativeTurnScopes,
  }) : authoritativeTurnScopes =
           authoritativeTurnScopes ??
           (authoritativeTurnIds.isEmpty
               ? const {}
               : rememberProvedHistoryScopes(const {}, [
                   for (final item in items)
                     if (authoritativeTurnIds.contains(item.turnId)) item,
                 ]));
  final List<ConversationItem> items;
  final Set<String> authoritativeTurnIds,
      removedTurnIds,
      removedItemIds,
      removedEphemeralItemIds;
  final bool preserveOutsideCoverage;
  final String? blockSourceScope;
  final Map<String, String> authoritativeTurnScopes;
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

bool _provedHttpBeatsOverlay(
  ConversationItem history,
  ConversationItem overlay,
  Map<String, String> provedHistoryScopes, {
  String? blockSourceScope,
  bool fromHttpHistory = false,
}) {
  if (history.ephemeral) return false;
  if (blockSourceScope != null && fromHttpHistory) {
    return overlay.blockIdentity?.scope != blockSourceScope;
  }
  final scope = history.blockIdentity?.scope;
  // A UUID can survive replacement even when its turn is rebound. Check the
  // scope of the HTTP row that owns that UUID.
  return scope != null &&
      provedHistoryScopes[history.turnId] == scope &&
      overlay.blockIdentity?.scope != scope;
}

List<ConversationItem> mergeNativeCoverage(
  List<ConversationItem> history,
  NativeHistoryCoverage coverage, {
  Map<String, String> provedHistoryScopes = const {},
  String? blockSourceScope,
  Map<String, String?> httpHistoryScopes = const {},
}) {
  // Coverage belongs to the snapshot that declared it. A later upsert may
  // verify its own block, but cannot extend that claim to a newer generation.
  final excluded = {
    for (final turn in coverage.authoritativeTurnIds)
      if ((blockSourceScope ?? provedHistoryScopes[turn]) == null ||
          (coverage.blockSourceScope ??
                  coverage.authoritativeTurnScopes[turn]) ==
              (blockSourceScope ?? provedHistoryScopes[turn]))
        turn,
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
            inProvedConversationScope(
              v,
              provedHistoryScopes,
              sourceScope: blockSourceScope,
              retainNativeHistory:
                  blockSourceScope == null ||
                  httpHistoryScopes.containsKey(v.id),
            ) &&
            !_retiresEphemeralItem(
              v,
              coverage.removedEphemeralItemIds,
              retiredFollowerTools,
            ),
      )
      .toList();
  final loaded = {for (final item in history) item.id: item};
  final visibleIds = visible.map((item) => item.id).toSet();
  final proved = {
    for (final item in history)
      if (!item.ephemeral &&
          item.blockIdentity != null &&
          !coverage.removedItemIds.contains(item.id) &&
          !coverage.removedTurnIds.contains(item.turnId))
        item.blockIdentity!: item,
  };
  final native =
      _removePersistedOverlays(
            coverage.items,
            visible,
            coverage.preserveOutsideCoverage,
          )
          .where((v) {
            if (coverage.removedItemIds.contains(v.id) ||
                coverage.removedTurnIds.contains(v.turnId) ||
                isForeignConversationBlock(
                  provedHistoryScopes,
                  v.turnId,
                  v.blockIdentity,
                  sourceScope: blockSourceScope,
                ) ||
                _retiresEphemeralItem(
                  v,
                  coverage.removedEphemeralItemIds,
                  retiredFollowerTools,
                )) {
              return false;
            }
            final existing = loaded[v.id];
            final authority = proved[v.blockIdentity];
            if (existing != null &&
                visibleIds.contains(existing.id) &&
                _provedHttpBeatsOverlay(
                  existing,
                  v,
                  provedHistoryScopes,
                  blockSourceScope: blockSourceScope,
                  fromHttpHistory: httpHistoryScopes.containsKey(existing.id),
                )) {
              return false;
            }
            if (v.ephemeral &&
                authority != null &&
                visibleIds.contains(authority.id)) {
              // Keep the native block in its existing position when a stale
              // stream item names an already displayed block.
              return false;
            }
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
            final proof = proved[item.blockIdentity];
            if (proof != null) return preferConversationAuthority(proof, item);
            final old = loaded[item.id];
            if (item.truncated &&
                old != null &&
                (item.blockIdentity == null || old.blockIdentity == null) &&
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

Set<String> _unprovedPreviewIds(String type, JsonMap payload) {
  if (type == 'text-delta') {
    final id = payload['itemId'];
    if (id is String &&
        payload.containsKey('block_identity') &&
        conversationBlockIdentity(payload['block_identity'])?.kind != 'text') {
      return {id};
    }
  }
  if (type == 'item-upsert' || type == 'snapshot') {
    final rows = type == 'snapshot'
        ? (payload['items'] as List?) ?? const []
        : [payload];
    return {
      for (final raw in rows)
        if (ConversationItem.fromJson(jsonObject(raw)) case final row
            when row.activityOnly)
          row.id,
    };
  }
  return const {};
}

/// UI-facing merge state. Capture [generation] before a page request and pass it
/// to [mergePage]; a cache epoch reset then rejects stale in-flight results.
/// [applyStream] returns true when an authoritative history reread is required.
class ConversationHistory {
  ConversationHistory({this.onPageApplied, this.onHistoryReplaced});

  final void Function(ConversationEventPage page)? onPageApplied;
  final void Function()? onHistoryReplaced;
  List<ConversationItem> _items = const [], _sourceItems = const [];
  NativeHistoryCoverage _coverage = NativeHistoryCoverage();
  String? _historyCacheEpoch;
  Map<String, String> _provedHistoryScopes = const {};
  String? _provedBlockSourceScope;
  // A non-ephemeral stream confirmation is still an overlay. An HTTP row
  // is independently authoritative only within its transcript generation.
  final _httpHistoryScopes = <String, String?>{};
  // False after requesting a reread, true after this generation is retired.
  final _seenBlockSources = <String, bool>{};
  (String, Object)? _streamWindow;
  int _latestPageRead = 0;
  int _generation = 0;
  String? nextCursor;

  /// The page [nextCursor] came from. An older page goes right before it, so
  /// pages read after [restartPaging] fill the space up to what is shown.
  List<String> _cursorPage = const [];
  List<String> warnings = const [];
  List<ConversationItem> get items => _items;
  int get generation => _generation;
  String? get historyCacheEpoch => _historyCacheEpoch;
  Map<String, String> get provedHistoryScopes => _provedHistoryScopes;
  String? get provedBlockSourceScope => _provedBlockSourceScope;

  int beginLatestPageRead() => ++_latestPageRead;
  bool isLatestPageRead(int read) => read == _latestPageRead;

  void clear() {
    _clear();
    onHistoryReplaced?.call();
  }

  void _clear() {
    _generation++;
    _items = _sourceItems = const [];
    _coverage = NativeHistoryCoverage();
    _historyCacheEpoch = null;
    _provedHistoryScopes = const {};
    _provedBlockSourceScope = null;
    _httpHistoryScopes.clear();
    _seenBlockSources.clear();
    _streamWindow = null;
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
    if (snapshot &&
        update.state.runtimeBootId != null &&
        (event.runtimeBootId != update.state.runtimeBootId ||
            event.epoch != update.state.epoch)) {
      return false;
    }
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
    final window = (event.runtimeBootId, event.epoch);
    final knownSource = _provedBlockSourceScope ?? _coverage.blockSourceScope;
    final declaredSource = conversationBlockSourceScope(p['blockSourceScope']);
    final runtimeChanged =
        _streamWindow != null && _streamWindow?.$1 != window.$1;
    final differentRuntimeSource =
        snapshot &&
        runtimeChanged &&
        declaredSource != null &&
        knownSource != null &&
        declaredSource != knownSource;
    // A same-runtime snapshot can witness a new source or replay an old one.
    // Ask HTTP once per unfamiliar source before changing the visible history.
    if (snapshot && knownSource != null && !runtimeChanged) {
      final rows = ((p['items'] as List?) ?? const []).map(
        (value) => ConversationItem.fromJson(jsonObject(value)),
      );
      final snapshotSource =
          declaredSource ?? update.state.rejectedBlockSourceScope;
      final foreign = foreignConversationBlockSource(
        rows,
        knownSource,
        snapshotSourceScope: snapshotSource,
      );
      if (foreign != null ||
          hasOnlyForeignBlockSources(
            rows,
            knownSource,
            snapshotSourceScope: snapshotSource,
          )) {
        final key = foreign ?? (reset ? 'cache:$cacheEpoch' : null);
        if (key == null || _seenBlockSources.containsKey(key)) return false;
        _rememberBlockSource(key, retired: false);
        return true;
      }
    }
    final scopeReset =
        (_provedHistoryScopes.isNotEmpty || _provedBlockSourceScope != null) &&
        _streamWindow != null &&
        _streamWindow != window &&
        (_provedBlockSourceScope == null || _streamWindow?.$1 != window.$1);
    if (reset || differentRuntimeSource) {
      // The first cache stamp establishes a scope without replacing it.
      final replaced = _historyCacheEpoch != null || differentRuntimeSource;
      _clear();
      _historyCacheEpoch = cacheEpoch;
      if (replaced) onHistoryReplaced?.call();
    } else if (scopeReset) {
      _provedHistoryScopes = const {};
      _provedBlockSourceScope = null;
      _seenBlockSources.clear();
      _generation++;
    }
    _streamWindow = window;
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
    final withdrawn = _unprovedPreviewIds(event.type, p);
    // Match wire IDs here so a persisted HTTP tool remains available for
    // reconciliation when a full snapshot replaces stream previews.
    final replacedItems = {
      if (replace && !preserve)
        for (final item in _sourceItems) sessionStreamItemWireId(item): item,
    };
    _sourceItems = update.state.items;
    final incomingPreviews = {
      if (replace)
        for (final item in _sourceItems)
          if (item.ephemeral && item.blockIdentity != null) item.blockIdentity!,
    };
    bool preservesRowOnReplacement(ConversationItem item) {
      if (!replace || preserve) return true;
      if (item.ephemeral) return false;
      final previous = replacedItems[item.id];
      return previous == null ||
          incomingPreviews.contains(item.blockIdentity) ||
          _provedHttpBeatsOverlay(
            item,
            previous,
            _provedHistoryScopes,
            blockSourceScope: _provedBlockSourceScope,
            fromHttpHistory: _httpHistoryScopes.containsKey(item.id),
          );
    }

    _coverage = NativeHistoryCoverage(
      items: _sourceItems,
      blockSourceScope: snapshot ? declaredSource : _coverage.blockSourceScope,
      authoritativeTurnIds: snapshot
          ? _ids(p['authoritativeTurnIds'])
          : _coverage.authoritativeTurnIds,
      authoritativeTurnScopes: snapshot
          ? null
          : _coverage.authoritativeTurnScopes,
      removedTurnIds: removedTurns,
      removedItemIds: removedItems,
      removedEphemeralItemIds: removedEphemeralItems,
      preserveOutsideCoverage: preserve,
    );
    _items = mergeNativeCoverage(
      _items
          .where(
            (v) =>
                (!v.ephemeral ||
                    !withdrawn.contains(sessionStreamItemWireId(v))) &&
                !_retiresEphemeralItem(
                  v,
                  removedEphemeralItems,
                  retiredFollowerTools,
                ) &&
                preservesRowOnReplacement(v),
          )
          .toList(),
      _coverage,
      provedHistoryScopes: _provedHistoryScopes,
      blockSourceScope: _provedBlockSourceScope,
      httpHistoryScopes: _httpHistoryScopes,
    );
    _retainVisibleHttpRows();
    return reset ||
        differentRuntimeSource ||
        scopeReset ||
        event.type == 'invalidate' && _ids(p['domains']).contains('history');
  }

  bool mergePage(
    ConversationEventPage page, {
    bool older = false,
    int? generation,
    int? latestRead,
  }) {
    if (generation != null && generation != _generation) return false;
    final pageScope = page.blockSourceScope;
    if (_seenBlockSources[pageScope] == true) return false;
    if (pageScope == null &&
        hasOnlyForeignBlockSources(page.events, _provedBlockSourceScope)) {
      return false;
    }
    if (older &&
        pageScope != null &&
        _provedBlockSourceScope != null &&
        pageScope != _provedBlockSourceScope) {
      return false;
    }
    final knownSource =
        _provedBlockSourceScope ??
        _coverage.blockSourceScope ??
        (pageScope == null
            ? null
            : foreignConversationBlockSource(_coverage.items, pageScope));
    final sourceChanged =
        !older && pageScope != null && pageScope != _provedBlockSourceScope;
    final replacesSource =
        sourceChanged && knownSource != null && knownSource != pageScope;
    final targetSource = pageScope ?? _provedBlockSourceScope;
    final rows = targetSource == null
        ? page.events
        : [
            for (final item in page.events)
              if (item.blockIdentity?.scope == null ||
                  item.blockIdentity?.scope == targetSource)
                item,
          ];
    final previousScopes = _provedHistoryScopes;
    if (!older) {
      final scopes = rememberProvedHistoryScopes(
        replacesSource ? const {} : _provedHistoryScopes,
        rows,
        sourceScope: pageScope,
      );
      if (latestRead != null && !isLatestPageRead(latestRead)) {
        // A superseded latest request must not re-establish a previous scope.
        if (sourceChanged || !identical(scopes, _provedHistoryScopes)) {
          return false;
        }
      } else {
        _provedHistoryScopes = scopes;
        if (sourceChanged) {
          if (replacesSource) {
            // Retire all old-generation text, including unstamped rows in a
            // stamped snapshot and rows loaded by older HTTP pages.
            _rememberBlockSource(knownSource, retired: true);
            _items = _sourceItems = const [];
            _httpHistoryScopes.clear();
            _coverage = NativeHistoryCoverage();
            onHistoryReplaced?.call();
          } else if (hasOnlyForeignBlockSources(
            _coverage.items,
            pageScope,
            snapshotSourceScope: _coverage.blockSourceScope,
          )) {
            _coverage = NativeHistoryCoverage();
            _sourceItems = const [];
          }
          _provedBlockSourceScope = pageScope;
          _generation++;
        }
      }
    }
    final empty = _items.isEmpty;
    final replacementAnchors = {
      if (!identical(previousScopes, _provedHistoryScopes))
        for (final item in rows)
          if (!item.ephemeral &&
              (item.blockIdentity != null || pageScope != null))
            item.id,
    };
    final legacyTurns = {
      if (!older)
        for (final item in rows)
          if (!item.ephemeral &&
              item.blockIdentity == null &&
              item.turnId != null)
            item.turnId,
    };
    // A legacy partial page cannot place a proved preview within its history.
    // Without a shared anchor, show the native rows before the live overlay.
    final pageBoundary = older
        ? _cursorPage
        : [
            if (legacyTurns.isNotEmpty)
              for (final item in _items)
                if (item.ephemeral &&
                    item.blockIdentity != null &&
                    legacyTurns.contains(item.turnId))
                  item.id,
          ];
    final retained = _items.where((item) {
      // A new HTTP proof withdraws old rows in this turn. Older native
      // continuations outside its coverage and reused IDs keep their anchors.
      final actual = item.blockIdentity?.scope ?? _httpHistoryScopes[item.id];
      if (_provedBlockSourceScope != null &&
          actual != null &&
          actual != _provedBlockSourceScope) {
        return false;
      }
      final fromHttp = _httpHistoryScopes.containsKey(item.id);
      if (!item.ephemeral &&
          (_provedBlockSourceScope == null || fromHttp) &&
          (previousScopes[item.turnId] == _provedHistoryScopes[item.turnId] ||
              replacementAnchors.contains(item.id))) {
        return true;
      }
      final expected =
          _provedBlockSourceScope ?? _provedHistoryScopes[item.turnId];
      return expected == null || actual == null || actual == expected;
    }).toList();
    final ordered = mergeOrderedHistory(
      retained,
      rows,
      older: older,
      preserveOutsideCoverage: _coverage.preserveOutsideCoverage,
      beforeItemIds: pageBoundary,
    );
    for (final item in rows) {
      if (!item.ephemeral) {
        _httpHistoryScopes[item.id] = pageScope ?? item.blockIdentity?.scope;
      }
    }
    _items = mergeNativeCoverage(
      ordered,
      _coverage,
      provedHistoryScopes: _provedHistoryScopes,
      blockSourceScope: _provedBlockSourceScope,
      httpHistoryScopes: _httpHistoryScopes,
    );
    _retainVisibleHttpRows();
    if (older || empty || sourceChanged || nextCursor == null) {
      nextCursor = page.nextCursor;
      _cursorPage = [for (final item in rows) item.id];
    }
    warnings = older
        ? List.unmodifiable({...warnings, ...page.warnings})
        : List.unmodifiable(page.warnings);
    onPageApplied?.call(page);
    return true;
  }

  void _rememberBlockSource(String scope, {required bool retired}) {
    _seenBlockSources.remove(scope);
    _seenBlockSources[scope] = retired;
    if (_seenBlockSources.length > 64) {
      _seenBlockSources.remove(_seenBlockSources.keys.first);
    }
  }

  void _retainVisibleHttpRows() {
    if (_httpHistoryScopes.isEmpty) return;
    final nativeIds = {
      for (final item in _items)
        if (!item.ephemeral) item.id,
    };
    _httpHistoryScopes.removeWhere((id, _) => !nativeIds.contains(id));
  }

  /// Merges [latest], the newest page read just now, and pages on from its
  /// cursor: the computer keeps a cursor only for a while, so the one from an
  /// earlier read may be gone. Returns false when [generation] is stale.
  bool restartPaging(
    ConversationEventPage latest, {
    required int generation,
    int? latestRead,
  }) {
    if (!mergePage(latest, generation: generation, latestRead: latestRead)) {
      return false;
    }
    nextCursor = latest.nextCursor;
    _cursorPage = [for (final item in latest.events) item.id];
    return true;
  }
}
