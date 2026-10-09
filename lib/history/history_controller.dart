import 'dart:async';
import 'dart:convert';
import 'package:agentkib_client/agentkib_client.dart';
import 'package:crypto/crypto.dart';
import '../files/host_content_scope.dart';

bool _boundary(String text, int offset) =>
    offset == 0 ||
    offset == text.length ||
    !(text.codeUnitAt(offset - 1) >= 0xd800 &&
        text.codeUnitAt(offset - 1) <= 0xdbff &&
        text.codeUnitAt(offset) >= 0xdc00 &&
        text.codeUnitAt(offset) <= 0xdfff);

HistoryReference referenceFromSelection(
  HistoryLocatedRecord record,
  int start,
  int end,
) {
  final text = record.content;
  if (start < 0 ||
      end <= start ||
      end > text.length ||
      !_boundary(text, start) ||
      !_boundary(text, end) ||
      utf8.encode(text.substring(start, end)).length > 8192 ||
      !RegExp(r'^[a-f0-9]{64}$').hasMatch(record.contentHash) ||
      sha256.convert(utf8.encode(text)).toString() != record.contentHash) {
    throw const ApiException('invalid_history_reference');
  }
  return HistoryReference(
    location: record.location,
    start: start,
    end: end,
    contentHash: record.contentHash,
  );
}

class HistoryController extends HostContentScope {
  HistoryController(super.host) : super(history: true) {
    _statusTimer = Timer.periodic(
      const Duration(seconds: 5),
      (_) => unawaited(refreshStatus()),
    );
  }
  Timer? _statusTimer;
  HistorySearchStatus? status;
  List<HistorySearchHit> hits = [];
  HistoryLocatedRecord? located;
  String? cursor;
  bool limited = false, busy = false, _statusBusy = false;
  HistorySearchQuery? _query;
  CancellationToken? _cancel;
  int _request = 0;
  @override
  void clearPrivate() {
    _request++;
    _cancel?.cancel();
    hits = [];
    located = null;
    cursor = null;
    status = null;
    _query = null;
    limited = false;
    busy = false;
    error = null;
  }

  Future<void> refreshStatus() async {
    if (_statusBusy || !current) {
      if (!current) invalidate();
      return;
    }
    _statusBusy = true;
    try {
      if (!await verifyAccess()) return;
      final result = await client!.historyStatus();
      if (!current) return;
      if (!result.enabled ||
          status != null && status!.generation != result.generation) {
        clearPrivate();
      }
      status = result;
      changed();
    } catch (e) {
      if (current) {
        clearPrivate();
        fail(e);
      }
    } finally {
      _statusBusy = false;
    }
  }

  Future<void> search(HistorySearchQuery query, {bool more = false}) async {
    if (!current || status?.enabled != true) return;
    if (query.query.trim().isEmpty || query.query.runes.length > 256) {
      fail(const ApiException('invalid_query'));
      return;
    }
    if (more && cursor == null) return;
    _cancel?.cancel();
    final cancel = _cancel = CancellationToken();
    final request = ++_request;
    final previousGeneration = status?.generation;
    final input = more && _query != null ? _query! : query;
    _query = input;
    busy = true;
    error = null;
    located = null;
    if (!more) {
      hits = [];
      cursor = null;
    }
    changed();
    try {
      final result = await client!.historySearch(
        HistorySearchQuery(
          query: input.query,
          workspaceIds: input.workspaceIds,
          agents: input.agents,
          kinds: input.kinds,
          archived: input.archived,
          limit: 30,
          cursor: more ? cursor : null,
        ),
        cancellation: cancel,
      );
      if (!await _accept(request, cancel)) return;
      if (!result.status.enabled) {
        clearPrivate();
        status = result.status;
        changed();
        return;
      }
      final old = more && previousGeneration == result.status.generation
          ? hits
          : <HistorySearchHit>[];
      hits = {
        for (final hit in [...old, ...result.hits])
          jsonEncode(hit.location.json): hit,
      }.values.toList();
      cursor = result.nextCursor;
      status = result.status;
      limited = result.limited;
    } catch (e) {
      if (request == _request && !cancel.isCancelled) fail(e);
    } finally {
      if (request == _request && !disposed) {
        busy = false;
        changed();
      }
    }
  }

  Future<bool> _accept(int request, CancellationToken cancel) async =>
      request == _request &&
      !cancel.isCancelled &&
      await verifyAccess() &&
      request == _request &&
      !cancel.isCancelled;
  Future<void> locate(HistoryLocation location) async {
    if (!current || status?.enabled != true) return;
    _cancel?.cancel();
    final cancel = _cancel = CancellationToken();
    final request = ++_request;
    located = null;
    busy = true;
    error = null;
    changed();
    try {
      final result = await client!.historyLocate(
        location,
        cancellation: cancel,
      );
      if (await _accept(request, cancel)) located = result;
    } catch (e) {
      if (request == _request && !cancel.isCancelled) fail(e);
    } finally {
      if (request == _request && !disposed) {
        busy = false;
        changed();
      }
    }
  }

  void backToResults() {
    _request++;
    _cancel?.cancel();
    located = null;
    busy = false;
    error = null;
    changed();
  }

  Future<HistoryReference?> reference(int start, int end) async {
    if (!current ||
        busy ||
        located == null ||
        host.access?.device?.send != true) {
      return null;
    }
    final record = located!;
    final request = ++_request;
    busy = true;
    error = null;
    changed();
    try {
      final value = referenceFromSelection(record, start, end);
      final result = await client!.historyReferences([value]);
      if (request != _request || !await verifyAccess() || request != _request) {
        return null;
      }
      if (result.references.length != 1 ||
          !sameJson(result.references.single.reference.json, value.json) ||
          result.references.single.content !=
              record.content.substring(start, end)) {
        throw const ApiException('invalid_history_reference');
      }
      return host.access?.device?.send == true ? value : null;
    } catch (e) {
      if (request == _request) fail(e);
      return null;
    } finally {
      if (request == _request && !disposed) {
        busy = false;
        changed();
      }
    }
  }

  @override
  void dispose() {
    _statusTimer?.cancel();
    super.dispose();
  }
}
