import 'dart:convert' show jsonEncode;
import 'dart:math';
import 'conversation_block_merge.dart';
import 'conversation_tools.dart';
import 'direct_transport.dart';
import 'generated/remote_protocol.g.dart';
import 'models.dart';
import 'task_summary.dart';

class SessionStreamEvent extends WireModel {
  SessionStreamEvent.fromJson(super.value);
  int get protocolVersion => integer('protocolVersion');
  String get subscriptionId => string('subscriptionId');
  String get sessionId => string('sessionId');
  String get runtimeBootId => string('runtimeBootId');
  Object get epoch {
    final value = json['epoch'];
    if (value is! String && value is! int) {
      throw const FormatException('Invalid stream epoch');
    }
    return value!;
  }

  int get seq => integer('seq', -1);
  String get cursor => string('cursor');
  String get type => string('type');
  JsonMap get payload => jsonObject(json['payload']);
}

enum StreamDisconnectPhase {
  routeChange,
  connect,
  headers,
  firstBytes,
  firstFrame,
  readiness,
  idle,
  read,
  close,
  validation,
}

enum StreamAttemptState { started, connected, failed, cancelled }

/// Metadata about one dispatched SSE request. [sessionId] is for routing to
/// the observer and must be anonymized by any persistent log.
class StreamAttemptDetails {
  const StreamAttemptDetails({
    required this.sessionId,
    required this.attemptId,
    required this.route,
    required this.phase,
    required this.state,
    required this.elapsedMs,
    this.reason,
    this.httpStatus,
    this.retryDelayMs,
  });

  final String sessionId;
  final int attemptId;
  final ConnectionRouteState route;
  final StreamDisconnectPhase phase;
  final StreamAttemptState state;
  final int elapsedMs;
  final String? reason;
  final int? httpStatus, retryDelayMs;
}

/// Local stream observations. No response body, cursor, URL or error text is
/// included. The retry delay is the scheduled wait, which can be interrupted
/// by a route change or by closing the subscription.
class StreamDisconnectDetails {
  const StreamDisconnectDetails({
    required this.reason,
    required this.phase,
    required this.wasReady,
    this.httpStatus,
    this.retryDelayMs,
    this.transportCategory,
  });

  final String reason;
  final StreamDisconnectPhase phase;
  final bool wasReady;
  final int? httpStatus, retryDelayMs;
  final ConnectionRouteFailureCategory? transportCategory;

  JsonMap toJson() => {
    'reason': reason,
    'phase': phase.name,
    'wasReady': wasReady,
    'httpStatus': ?httpStatus,
    'retryDelayMs': ?retryDelayMs,
    'transportCategory': ?transportCategory?.name,
  };
}

class HostEvent {
  const HostEvent({
    required this.type,
    this.data = const {},
    this.cursor,
    this.streamDisconnect,
  });

  HostEvent.disconnected(StreamDisconnectDetails details)
    : this(
        type: 'disconnected',
        data: {'reason': details.reason},
        streamDisconnect: details,
      );

  final String type;
  final JsonMap data;
  final String? cursor;
  final StreamDisconnectDetails? streamDisconnect;
  SessionStreamEvent? get sessionEvent =>
      type == 'session-event' ? SessionStreamEvent.fromJson(data) : null;

  bool get _taskSummaryEvent =>
      type == 'session-ready' || type == 'catalog-invalidated';

  /// Snapshot on the opted-in global stream, including after reconnect.
  TaskSummary? get taskSummary =>
      _taskSummaryEvent ? TaskSummary.tryFromJson(data['taskSummary']) : null;

  /// Marker used when the snapshot exceeds the stream frame limit.
  String? get taskSummaryVersion => switch (data['taskSummaryVersion']) {
    final String version when _taskSummaryEvent && version.isNotEmpty =>
      version,
    _ => null,
  };
}

class ConversationUpdate {
  const ConversationUpdate({
    required this.state,
    required this.event,
    this.connected = true,
  });
  final ConversationState state;
  final HostEvent event;
  final bool connected;
}

class ConversationState {
  ConversationState({
    required this.sessionId,
    this.subscriptionId,
    this.runtimeBootId,
    this.epoch,
    this.seq = -1,
    this.cursor,
    this.live,
    List<ConversationItem> items = const [],
    this.streamText = '',
    this.historyCacheEpoch,
    this.settledBlocks = const {},
    this.provedHistoryScopes = const {},
    this.provedBlockSourceScope,
    ({String? accepted, String? rejected}) blockSources = (
      accepted: null,
      rejected: null,
    ),
    this.resyncRequired,
    List<String> invalidatedDomains = const [],
    List<String> retiredEpochs = const [],
    this.ready = false,
  }) : _blockSources = blockSources,
       items = List.unmodifiable(items),
       invalidatedDomains = List.unmodifiable(invalidatedDomains),
       retiredEpochs = List.unmodifiable(retiredEpochs);
  final String sessionId;
  final String? subscriptionId, runtimeBootId, cursor, resyncRequired;
  final Object? epoch;
  final int seq;
  final LiveState? live;
  final List<ConversationItem> items;
  final String streamText;
  final String? historyCacheEpoch;
  final Set<ConversationBlockIdentity> settledBlocks;
  final Map<String, String> provedHistoryScopes;
  final String? provedBlockSourceScope;
  // Subsequent stream text without an identity inherits the latest witness.
  // Keep it out of history while that snapshot's generation lacks proof.
  final ({String? accepted, String? rejected}) _blockSources;
  String? get rejectedBlockSourceScope => _blockSources.rejected;
  final List<String> invalidatedDomains, retiredEpochs;
  final bool ready;

  /// Record proved native rows from a history page that the caller accepted
  /// in this stream's current history generation.
  ConversationState rememberNativeBlocks(
    List<ConversationItem> rows, {
    Map<String, String>? latestScopes,
    String? blockSourceScope,
  }) {
    final scopes = latestScopes ?? provedHistoryScopes;
    final sourceScope = blockSourceScope ?? provedBlockSourceScope;
    final previousSource = provedBlockSourceScope ?? _blockSources.accepted;
    final wireSource = _blockSources.rejected ?? _blockSources.accepted;
    final replacesSource =
        sourceScope != null &&
        previousSource != null &&
        sourceScope != previousSource;
    final next = rememberSettledBlocks(
      replacesSource ? const {} : settledBlocks,
      rows,
    );
    if (!identical(scopes, provedHistoryScopes) ||
        sourceScope != provedBlockSourceScope) {
      return copyWith(
        settledBlocks: next,
        provedHistoryScopes: scopes,
        provedBlockSourceScope: sourceScope,
        blockSources: sourceScope == null
            ? _blockSources
            : (
                accepted: sourceScope,
                rejected: wireSource == sourceScope ? null : wireSource,
              ),
        streamText: replacesSource ? '' : null,
        items: items
            .where(
              (item) =>
                  (!replacesSource ||
                      item.blockIdentity?.scope == sourceScope) &&
                  inProvedConversationScope(
                    item,
                    scopes,
                    sourceScope: sourceScope,
                  ),
            )
            .toList(),
      );
    }
    return identical(next, settledBlocks)
        ? this
        : copyWith(settledBlocks: next);
  }

  ConversationState copyWith({
    String? subscriptionId,
    String? runtimeBootId,
    Object? epoch,
    int? seq,
    String? cursor,
    LiveState? live,
    List<ConversationItem>? items,
    String? streamText,
    String? historyCacheEpoch,
    Set<ConversationBlockIdentity>? settledBlocks,
    Map<String, String>? provedHistoryScopes,
    String? provedBlockSourceScope,
    ({String? accepted, String? rejected})? blockSources,
    String? resyncRequired,
    List<String>? invalidatedDomains,
    List<String>? retiredEpochs,
    bool? ready,
  }) => ConversationState(
    sessionId: sessionId,
    subscriptionId: subscriptionId ?? this.subscriptionId,
    runtimeBootId: runtimeBootId ?? this.runtimeBootId,
    epoch: epoch ?? this.epoch,
    seq: seq ?? this.seq,
    cursor: cursor ?? this.cursor,
    live: live ?? this.live,
    items: items ?? this.items,
    streamText: streamText ?? this.streamText,
    historyCacheEpoch: historyCacheEpoch ?? this.historyCacheEpoch,
    settledBlocks: settledBlocks ?? this.settledBlocks,
    provedHistoryScopes: provedHistoryScopes ?? this.provedHistoryScopes,
    provedBlockSourceScope:
        provedBlockSourceScope ?? this.provedBlockSourceScope,
    blockSources: blockSources ?? _blockSources,
    resyncRequired: resyncRequired ?? this.resyncRequired,
    invalidatedDomains: invalidatedDomains ?? this.invalidatedDomains,
    retiredEpochs: retiredEpochs ?? this.retiredEpochs,
    ready: ready ?? this.ready,
  );
}

List<ConversationItem> mergeConversationItems(
  List<ConversationItem> previous,
  List<ConversationItem> incoming,
) => mergeBlockItems(previous, incoming);

final _streamWireIds = Expando<String>('sessionStreamItemWireId');

/// Original wire ID received on the session stream for [item], which may carry
/// [claudeFollowerToolPrefix] while [ConversationItem.id] holds the native ID.
String sessionStreamItemWireId(ConversationItem item) =>
    _streamWireIds[item] ?? item.id;

List<ConversationItem> _withdrawPreview(
  List<ConversationItem> items,
  String id,
) => items
    .where((item) => !item.ephemeral || sessionStreamItemWireId(item) != id)
    .toList();

List<ConversationItem> _mergeStreamItems(
  List<ConversationItem> previous,
  List<ConversationItem> incoming,
) {
  Set<String>? persistedTools;
  final items = <ConversationItem>[];
  for (final item in incoming) {
    // The wire keeps preview IDs separate so older clients can remove them
    // independently. Use native identity only for the local view.
    final nativeId = item.ephemeral && item.kind == 'tool-summary'
        ? nativeIdOfClaudeFollowerTool(item.id)
        : null;
    if (nativeId == null) {
      items.add(item);
      continue;
    }
    persistedTools ??= {
      for (final candidate in [...previous, ...incoming])
        if (candidate.kind == 'tool-summary' && !candidate.ephemeral)
          candidate.id,
    };
    if (persistedTools.contains(nativeId)) continue;
    final preview = ConversationItem.fromJson({...item.json, 'id': nativeId});
    _streamWireIds[preview] = item.id;
    items.add(preview);
  }
  return items.isEmpty ? previous : mergeConversationItems(previous, items);
}

/// Returns the unpersisted trailing suffix of terminal streaming [text] for
/// [transcriptTurnId], removing only contiguous prefixes that exactly match
/// persisted non-CLI `agent-message` items in that same turn.
String terminalStreamRemainder(
  String text,
  List<ConversationItem> events,
  String transcriptTurnId,
) {
  if (text.isEmpty) return '';
  var covered = 0;
  for (final event in events) {
    if (event.turnId != transcriptTurnId ||
        event.kind != 'agent-message' ||
        event.ephemeral ||
        event.cliOutput ||
        event.content.isEmpty) {
      continue;
    }
    if (!text.startsWith(event.content, covered)) {
      if (event.content.startsWith(text.substring(covered))) return '';
      break;
    }
    covered += event.content.length;
    if (covered == text.length) break;
  }
  return text.substring(covered);
}

/// Port of conversation-state v2. Delivery sequence and control revision are
/// independent. Rejected frames never advance the applied cursor.
ConversationState reduceSessionEvent(
  ConversationState state,
  SessionStreamEvent event,
) {
  ConversationState resync(String reason) =>
      state.copyWith(resyncRequired: reason, ready: false);
  if (event.sessionId != state.sessionId) return state;
  if (event.protocolVersion !=
      AgentKibRemoteContract.conversationProtocolVersion) {
    return resync('incompatible-protocol');
  }
  if (event.seq < 0 || event.seq > 9007199254740991) {
    return resync('invalid-sequence');
  }
  final sameEpoch =
      state.epoch == event.epoch && state.runtimeBootId == event.runtimeBootId;
  final sameRuntime = state.runtimeBootId == event.runtimeBootId;
  final epochKey = jsonEncode([event.runtimeBootId, event.epoch]);
  final bootPrefix = '[${jsonEncode(event.runtimeBootId)},';
  if (state.retiredEpochs.contains(epochKey) ||
      !sameRuntime &&
          state.retiredEpochs.any((key) => key.startsWith(bootPrefix))) {
    return state;
  }
  final payload = event.payload;
  if (event.type == 'snapshot') {
    if (sameEpoch && event.seq < state.seq) return state;
    final live = LiveState.fromJson(jsonObject(payload['live']));
    if (live.sessionId != state.sessionId) {
      return resync('snapshot-session-mismatch');
    }
    final retired = [
      ...state.retiredEpochs,
      if (!sameEpoch && state.epoch != null)
        jsonEncode([state.runtimeBootId, state.epoch]),
    ];
    final snapshotItems = ((payload['items'] as List?) ?? const [])
        .map((v) => ConversationItem.fromJson(jsonObject(v)))
        .toList();
    final declaredSource = conversationBlockSourceScope(
      payload['blockSourceScope'],
    );
    final establishedSource =
        state.provedBlockSourceScope ?? state._blockSources.accepted;
    final stampedSource =
        declaredSource ?? (sameRuntime ? state._blockSources.rejected : null);
    final staleCoverage =
        sameRuntime &&
        hasOnlyForeignBlockSources(
          snapshotItems,
          establishedSource,
          snapshotSourceScope: stampedSource,
        );
    final cacheEpoch = staleCoverage
        ? state.historyCacheEpoch
        : payload['historyCacheEpoch'] as String? ??
              (sameEpoch || sameRuntime && state.provedBlockSourceScope != null
                  ? state.historyCacheEpoch
                  : null);
    final sameHistory =
        sameRuntime &&
        cacheEpoch == state.historyCacheEpoch &&
        (sameEpoch || establishedSource != null);
    final settled = sameHistory
        ? state.settledBlocks
        : const <ConversationBlockIdentity>{};
    final provedScopes = sameHistory
        ? state.provedHistoryScopes
        : const <String, String>{};
    final sourceScope = sameHistory ? state.provedBlockSourceScope : null;
    final removedIds = (payload['removedItemIds'] as List?) ?? const [];
    final removedTurns = (payload['removedTurnIds'] as List?) ?? const [];
    final authority = {
      if (sameHistory)
        for (final item in state.items)
          if (!item.ephemeral &&
              item.blockIdentity != null &&
              !removedIds.contains(item.id) &&
              !removedTurns.contains(item.turnId))
            item.blockIdentity!: item,
    };
    final incoming = snapshotItems
        .where(
          (item) => inProvedConversationScope(
            item,
            provedScopes,
            sourceScope: sourceScope,
          ),
        )
        .map((item) {
          final identity = item.blockIdentity;
          final old = authority[identity];
          if (old != null) return preferConversationAuthority(old, item);
          if (item.ephemeral && settled.contains(identity)) return null;
          return item;
        })
        .nonNulls
        .toList();
    return ConversationState(
      sessionId: state.sessionId,
      subscriptionId: event.subscriptionId,
      runtimeBootId: event.runtimeBootId,
      epoch: event.epoch,
      seq: event.seq,
      cursor: event.cursor,
      live: live,
      items: staleCoverage
          ? state.items
          : _mergeStreamItems(const [], incoming),
      streamText: staleCoverage ? '' : live.streamText,
      blockSources: (
        accepted: staleCoverage
            ? state._blockSources.accepted
            : declaredSource ??
                  (sameHistory ? state._blockSources.accepted : null),
        rejected: staleCoverage ? stampedSource : null,
      ),
      historyCacheEpoch: cacheEpoch,
      settledBlocks: staleCoverage
          ? settled
          : rememberSettledBlocks(settled, incoming),
      provedHistoryScopes: provedScopes,
      provedBlockSourceScope: sourceScope,
      retiredEpochs: retired.length > 16
          ? retired.sublist(retired.length - 16)
          : retired,
      // The host sends session-ready once per connection, after its replay.
      // A later snapshot on the same subscription is a complete baseline, so
      // the stream stays caught up; a new subscription waits for its marker.
      ready: state.ready && event.subscriptionId == state.subscriptionId,
    );
  }
  if (!sameEpoch) return resync('epoch-changed');
  if (event.seq <= state.seq) return state;
  if (event.type == 'resync-required') {
    return resync(payload['reason'] as String? ?? 'snapshot-required');
  }
  if (state.resyncRequired != null) return state;
  if (event.seq != state.seq + 1) return resync('sequence-gap');
  final next = state.copyWith(
    subscriptionId: event.subscriptionId,
    seq: event.seq,
    cursor: event.cursor,
  );
  switch (event.type) {
    case 'state':
      if (state.live == null) return resync('snapshot-required');
      return next.copyWith(
        live: state.live!.merge(payload),
        streamText:
            state._blockSources.rejected == null &&
                payload.containsKey('streamText')
            ? (payload['streamText'] as String? ?? '')
            : state.streamText,
      );
    case 'item-upsert':
      final item = ConversationItem.fromJson(payload);
      if (state._blockSources.rejected != null && item.blockIdentity == null) {
        return next;
      }
      if (item.activityOnly) {
        return next.copyWith(items: _withdrawPreview(state.items, item.id));
      }
      if (!inProvedConversationScope(
            item,
            state.provedHistoryScopes,
            sourceScope:
                state.provedBlockSourceScope ?? state._blockSources.accepted,
          ) ||
          item.ephemeral && state.settledBlocks.contains(item.blockIdentity)) {
        return next;
      }
      return next.copyWith(
        items: _mergeStreamItems(state.items, [item]),
        settledBlocks: rememberSettledBlocks(state.settledBlocks, [item]),
      );
    case 'invalidate':
      final domains = payload['domains'];
      if (domains is! List || domains.any((v) => v is! String)) {
        return resync('invalid-invalidation');
      }
      return next.copyWith(
        invalidatedDomains: {
          ...state.invalidatedDomains,
          ...domains.cast<String>(),
        }.toList(),
      );
    case 'text-delta':
      final text = payload['text'], offset = payload['offset'];
      final itemId = payload['itemId'] as String?;
      final identity = conversationBlockIdentity(payload['block_identity']);
      if (state._blockSources.rejected != null && identity == null) return next;
      if (identity != null &&
          (state.settledBlocks.contains(identity) ||
              isForeignConversationBlock(
                state.provedHistoryScopes,
                payload['turnId'],
                identity,
                sourceScope:
                    state.provedBlockSourceScope ??
                    state._blockSources.accepted,
              ))) {
        return next;
      }
      if (payload.containsKey('block_identity') &&
          (itemId == null || identity == null || identity.kind != 'text')) {
        // The live state also carries the active turn's streaming feedback.
        // Consume this preview's cursor without adding it to history.
        return itemId == null
            ? next
            : next.copyWith(items: _withdrawPreview(state.items, itemId));
      }
      ConversationItem? existing;
      if (itemId != null) {
        for (final item in state.items) {
          if (identity != null && item.blockIdentity == identity) {
            existing = item;
            break;
          }
          if (item.id == itemId &&
              (identity == null || item.blockIdentity == null)) {
            existing = item;
            if (identity == null) break;
          }
        }
      }
      if (identity != null && existing != null && !existing.ephemeral) {
        // The payload's offset belongs to a preview. Once its native block has
        // arrived, even a new delivery sequence cannot resume that preview.
        return next;
      }
      final previous = itemId != null
          ? (existing?.content ?? '')
          : state.streamText;
      if (text is! String ||
          offset is! int ||
          offset < 0 ||
          offset > previous.length) {
        return resync('text-offset-gap');
      }
      final overlap = min(text.length, previous.length - offset);
      if (previous.substring(offset, offset + overlap) !=
          text.substring(0, overlap)) {
        return resync('text-offset-conflict');
      }
      final content = previous + text.substring(overlap);
      if (itemId == null) return next.copyWith(streamText: content);
      final item = ConversationItem.fromJson({
        'id': itemId,
        'kind': 'agent-message',
        'attachment_count': 0,
        'truncated': false,
        ...?existing?.json,
        if (payload['turnId'] != null) 'turn_id': payload['turnId'],
        if (identity != null)
          'ephemeral': true
        else if (payload.containsKey('ephemeral'))
          'ephemeral': payload['ephemeral'],
        if (identity != null) 'block_identity': payload['block_identity'],
        'content': content,
      });
      return next.copyWith(items: mergeConversationItems(state.items, [item]));
    default:
      return resync('unsupported-event');
  }
}
