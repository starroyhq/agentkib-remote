import 'dart:async';
import 'dart:math' show min;

import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../conversations/approval_choices.dart';
import '../conversations/conversation_controller.dart';
import '../conversations/session_activity.dart';
import '../hosts/host_repository.dart';
import '../ui/approval_card.dart' show ApprovalDecisionRole;
import 'inbox_task_groups.dart' show InboxTaskDirectory, pendingTasks;

/// What the person just decided on the inbox, shown briefly once the
/// computer has accepted it.
enum InboxOutcome { allowed, denied, answered, decided }

class InboxDone {
  const InboxDone(this.session, this.outcome, this.scope);
  final SessionSummary session;
  final InboxOutcome outcome;

  /// The scope of an allowed approval, null for a plain decision.
  final String? scope;
}

/// The approvals and questions waiting on the current computer.
///
/// Each waiting conversation in the catalog gets a [ConversationController]
/// without history, so every decision and answer goes through the same
/// control path as the conversation itself: request IDs, the boot ID, the
/// expected revision and the pending-control store. Nothing here retries a
/// control; an unknown outcome leaves a pending control to verify.
///
/// 最多关注 [limit] 个会话，按新到旧。每个会话读一次实时状态、一次能力和一次
/// 待确认控制，不开事件流：电脑对每台设备只给两条流，留给目录和正在看的会话。
/// 目录流报告变化（[HostRepository.catalogChanges]）时重读已关注会话的实时
/// 状态（两轮至少隔 [rereadInterval]，每轮只核对一次待确认控制的回执），在这里
/// 做出决定或回答后重读那一个会话，读失败的会话各自按退避再读；回到前台和下拉
/// 刷新时重新加载。
///
/// The catalog says a conversation waits by the status of its continuation,
/// for the conversations AgentKib or a connected terminal runs, or by a mark
/// that current computers leave out. For the rest the inbox checks the
/// newest readable conversations itself, within the same [limit]: a checked
/// conversation counts and shows only once its live state holds an approval
/// or a question.
class InboxController extends ChangeNotifier with WidgetsBindingObserver {
  InboxController(this.host) {
    host.addListener(_sync);
    WidgetsBinding.instance.addObserver(this);
    _sync();
  }

  static const limit = 6;
  static const doneDuration = Duration(seconds: 3);

  /// 两轮重读之间至少隔这么久。有会话在跑时电脑大约每 2 秒报告一次目录变化，
  /// 而它对每台设备每分钟只接受 180 个请求；间隔内再来的变化合并成间隔结束时
  /// 的一轮。读失败的会话也按它重试，每个会话各算各的：这个会话失败后隔这么久
  /// 再读，仍失败就把间隔翻倍，最多 8 倍（5、10、20、40 秒），这个会话读成功后
  /// 恢复，别的会话一直失败不影响它。到期的重试同样守两轮之间的间隔，间隔内
  /// 到期的推迟到间隔结束，合并成一轮。
  static const rereadInterval = Duration(seconds: 5);

  final HostRepository host;
  final _sessions = <String, ConversationController>{};
  final _done = <Object, InboxDone>{};
  final _doneTimers = <Object, Timer>{};
  int? _generation;
  String? _bootId, _deviceId;
  bool _catalogPaused = false;

  /// 暂停过的会话要完成整次初始化，不能在能力读取失败后仅重读 live 就恢复控制。
  final _resumePending = <String>{};

  /// 上次处理过的 [HostRepository.catalogChanges]。
  int? _changes;
  int? _controlChanges;
  String? _summaryVersion;

  /// 上一轮重读后的间隔。间隔内又有变化时 [_rereadPending] 为真。
  Timer? _rereadCooldown;
  bool _rereadPending = false;
  bool _rereadTaskSummary = false;

  /// 上次读失败、等着重试的会话，按会话 ID 各记各的退避。
  final _failed = <String, _Retry>{};

  /// 重试已经到期、但还在间隔内的会话，间隔结束时一起重读。
  final _retryDue = <String>{};
  int _waiting = 0;

  /// Followed conversations the computer did not report on.
  final _checking = <String>{};
  bool _unreported = false;
  bool _uncheckable = false;
  bool _foreground = true;
  bool _disposed = false;

  /// Conversations being followed, in catalog order (newest first).
  List<ConversationController> get sessions => _sessions.values.toList();

  /// Waiting conversations beyond [limit], handled from the conversation.
  int get overflow =>
      host.taskSummary == null && _waiting > limit ? _waiting - limit : 0;

  /// The computer did not report whether some conversations wait for you, so
  /// only their newest readable conversations can be checked.
  bool get unreported => _unreported;

  /// Whether [controller] follows a conversation only to check it.
  bool checking(ConversationController controller) =>
      _checking.contains(controller.session.id);

  /// Conversations whose live state holds an open approval or question, for
  /// lists that cannot rely on the catalog's mark.
  Set<String> get waitingSessionIds {
    final summary = host.taskSummary;
    if (summary != null) {
      return {
        for (final kind in [TaskKind.pendingApproval, TaskKind.pendingAnswer])
          for (final entry in summary.group(kind).entries)
            if (!host.isSessionExcluded(entry.sessionId)) entry.sessionId,
      };
    }
    return {
      for (final c in _sessions.values)
        if (_hasOpenRequest(c)) c.session.id,
    };
  }

  int _reportedWaiting(TaskSummary summary) =>
      summary.group(TaskKind.pendingApproval).count +
      summary.group(TaskKind.pendingAnswer).count;

  bool _hasOpenRequest(ConversationController c) {
    bool open(Object requestId) =>
        !_done.containsKey((c.session.id, requestId));
    final live = c.live;
    return live != null &&
        (live.approvals.any(
              (v) => !c.approvalResolved(v) && open(v.requestId),
            ) ||
            live.questions.any(
              (v) => !c.questionResolved(v) && open(v.requestId),
            ));
  }

  /// Whether there is anything to show under "Needs you".
  bool get hasItems =>
      _done.isNotEmpty ||
      (host.taskSummary != null && _reportedWaiting(host.taskSummary!) > 0) ||
      overflow > 0 ||
      _sessions.values.any(
        (c) => c.live == null
            // A conversation that was only being checked is not waiting.
            ? c.error != null && !checking(c)
            : _hasOpenRequest(c),
      );

  /// A followed conversation is still loading its live state.
  /// 目录还是缓存副本时也算加载中：哪些事项在等人要等新读到的目录。
  bool get loading =>
      host.catalogIsCached && !host.canDisplayConnectedContent ||
      _sessions.values.any(
        (c) => c.loading || c.live == null && c.error == null,
      );

  /// An empty request list is not a successful check while the catalog or any
  /// followed conversation is unavailable, suspended, or awaiting a fresh read.
  /// Unreadable conversations without a pending report remain unknown too.
  /// This does not turn an unreadable conversation into a pending approval.
  bool get statusUnconfirmed =>
      !_catalogCurrent ||
      _catalogPaused ||
      !_foreground ||
      _uncheckable ||
      _sessions.values.any((c) => c.error != null || c.suspended || c.loading);

  /// Decisions accepted in the last few seconds, keyed by their request.
  Map<Object, InboxDone> get done => Map.unmodifiable(_done);

  /// Approvals and questions. A conversation counts
  /// once until its live state has loaded, and so does each one beyond
  /// [limit]. A decision the computer has accepted no longer counts, even
  /// before its live state drops the request.
  int get count {
    final summary = host.taskSummary;
    if (summary != null) {
      return _reportedWaiting(summary);
    }
    return _sessions.values.fold<int>(0, (sum, c) {
          final live = c.live;
          if (live == null) {
            return sum + (c.valid && c.error == null && !checking(c) ? 1 : 0);
          }
          bool open(Object requestId) =>
              !_done.containsKey((c.session.id, requestId));
          return sum +
              live.approvals
                  .where(
                    (v) =>
                        !c.approvalResolved(v) &&
                        !c.approvalChecking(v) &&
                        open(v.requestId),
                  )
                  .length +
              live.questions
                  .where(
                    (v) =>
                        !c.questionResolved(v) &&
                        !c.questionChecking(v) &&
                        open(v.requestId),
                  )
                  .length;
        }) +
        overflow;
  }

  bool get _catalogCurrent =>
      host.access?.approved == true &&
      !host.catalogIsStale &&
      !host.catalogIsCached &&
      host.client != null;

  void _sync() {
    if (_disposed) return;
    // 缓存目录不带实时标记，不据它关注任何会话：在等人的事项来自替换它的新目录。
    final current = _catalogCurrent;
    if (_generation != host.generation ||
        _bootId != host.access?.bootId ||
        _deviceId != host.access?.device?.id ||
        !current && !host.canDisplayConnectedContent) {
      _generation = host.generation;
      _bootId = host.access?.bootId;
      _deviceId = host.access?.device?.id;
      _clear();
    }
    if (!current) {
      if (host.canDisplayConnectedContent) {
        // 同一身份短暂读失败或恢复线路时，旧内容仍可看，但不再代表可操作的现状。
        // 保留这一轮的冷却，恢复后也不绕过两轮至少五秒的限制。
        _catalogPaused = true;
        _resumePending.addAll(_sessions.keys);
        _rereadPending = false;
        _stopRetries();
        for (final controller in _sessions.values) {
          if (!controller.suspended) controller.suspend();
        }
      }
      _notify();
      return;
    }
    int newest(SessionSummary a, SessionSummary b) =>
        (b.updatedAt ?? DateTime(1970)).compareTo(
          a.updatedAt ?? DateTime(1970),
        );
    final visible = (host.catalog?.sessions ?? const <SessionSummary>[]).where(
      (v) => isSessionVisible(v) && !host.isSessionExcluded(v.id),
    );
    bool reported(SessionSummary v) =>
        v.reportsPendingInteraction || reportsWaiting(v);
    final summary = host.taskSummary;
    final directory = summary == null ? null : InboxTaskDirectory(host);
    final waiting = summary == null
        ? (visible.where(reportsWaiting).toList()..sort(newest))
        : pendingTasks(summary)
              .map((task) => directory!.session(task.$2))
              .whereType<SessionSummary>()
              .where((session) => session.readable)
              .toList();
    final unreported = summary == null
        ? visible.where((v) => !reported(v) && !v.archived).toList()
        : const <SessionSummary>[];
    final checkable = unreported.where((v) => v.readable).toList()
      ..sort(newest);
    _waiting = waiting.length;
    _unreported = unreported.isNotEmpty;
    // Metadata without a pending report is unknown even though it cannot be
    // read live. It must not make the inbox look like a successful empty check.
    _uncheckable = unreported.any((v) => !v.readable);
    final seen = <String>{};
    final keep = {
      for (final v in [
        ...waiting,
        ...checkable,
      ].where((v) => seen.add(v.id)).take(limit))
        v.id: v,
    };
    if (summary != null) {
      // The stream can remove a waiting task before its submitted decision
      // returns. Keep the controller alive to receive that result.
      for (final controller in _sessions.values) {
        if (controller.acting && controller.valid) {
          keep.putIfAbsent(controller.session.id, () => controller.session);
        }
      }
    }
    _checking
      ..clear()
      ..addAll([
        for (final v in keep.values)
          if (summary == null && !reported(v)) v.id,
      ]);
    // 电脑报告了变化：已关注的会话重读实时状态，新关注的照常加载。
    final changed =
        _changes != null &&
        (_changes != host.catalogChanges ||
            _summaryVersion != summary?.version);
    _changes = host.catalogChanges;
    final controlChanged =
        host.inboxVisible && _controlChanges != host.inboxControlChanges;
    if (host.inboxVisible) _controlChanges = host.inboxControlChanges;
    _summaryVersion = summary?.version;
    for (final id in _sessions.keys.toList()) {
      if (!keep.containsKey(id) || !_sessions[id]!.valid) {
        _forget(id);
        _sessions.remove(id)!
          ..removeListener(_notify)
          ..dispose();
      }
    }
    final next = <String, ConversationController>{};
    for (final entry in keep.entries) {
      var controller = _sessions[entry.key];
      if (controller == null) {
        controller = ConversationController(
          host,
          entry.value,
          loadHistory: false,
          watch: false,
        )..addListener(_notify);
        if (_foreground) _track(controller, controller.initialize());
      }
      next[entry.key] = controller;
    }
    _sessions
      ..clear()
      ..addAll(next);
    if (controlChanged && summary != null && _reportedWaiting(summary) > 0) {
      _rereadTaskSummary = true;
    }
    if (changed ||
        controlChanged ||
        _catalogPaused ||
        host.inboxVisible && _rereadTaskSummary) {
      _reread();
    }
    _notify();
  }

  /// 电脑报告了变化：重读所有关注的会话，两轮至少隔 [rereadInterval]。
  void _reread() {
    if (_disposed || !_foreground || !_catalogCurrent) return;
    if (_rereadCooldown != null) {
      _rereadPending = true;
      return;
    }
    _round(_sessions.values.toList());
  }

  /// 重读重试已经到期的会话，同样守两轮之间的间隔：还在间隔内时它们留在
  /// [_retryDue] 里，间隔结束时一起重读。
  void _retry() {
    if (_disposed ||
        !_foreground ||
        !_catalogCurrent ||
        _rereadCooldown != null) {
      return;
    }
    final due = [for (final id in _retryDue) ?_sessions[id]];
    if (due.isNotEmpty) _round(due);
  }

  /// 开始一轮重读，之后 [rereadInterval] 内不开下一轮；一轮全量重读也包括了
  /// 重试已经到期的会话。
  void _round(List<ConversationController> controllers) {
    _catalogPaused = false;
    _rereadPending = false;
    _retryDue.clear();
    _rereadCooldown = Timer(rereadInterval, () {
      _rereadCooldown = null;
      if (_rereadPending) {
        _reread();
      } else if (_retryDue.isNotEmpty) {
        _retry();
      }
    });
    if (host.inboxVisible && _rereadTaskSummary) {
      _rereadTaskSummary = false;
      unawaited(host.refreshTaskSummary(afterControlChange: true));
    }
    unawaited(_read(controllers));
  }

  /// 待确认控制的回执按整台设备核对，每轮只核对一次，各会话再读本地记录和
  /// 实时状态。核对只查回执，绝不重发；核对失败时待确认项保留到下一轮。
  Future<void> _read(List<ConversationController> controllers) async {
    final client = host.client, generation = host.generation;
    if (client == null || !_catalogCurrent) return;
    // lifecycle resume 已拥有这一轮初始化；在等回执前先排除它，避免慢读取返回时
    // resume 已完成、又把同一会话初始化一次。普通加载仍交给 refreshLive 合并补读。
    bool available(ConversationController c) =>
        !c.resuming && !(c.loading && _resumePending.contains(c.session.id));
    final ready = controllers.where(available).toList();
    if (ready.isEmpty) return;
    try {
      if ((await client.pendingControls()).isNotEmpty) {
        await client.reconcilePending();
        // 更新电脑级回执，供仍需核验的操作使用。
        unawaited(host.refreshPending().catchError((Object _) {}));
      }
    } catch (_) {
      // 不妨碍读实时状态。
    }
    if (_disposed ||
        !_foreground ||
        !_catalogCurrent ||
        generation != host.generation) {
      return;
    }
    for (final controller in ready) {
      if (controller.valid && available(controller)) {
        _track(
          controller,
          controller.suspended || _resumePending.contains(controller.session.id)
              ? controller.initialize(preserveLive: true)
              : controller.refreshLive(),
        );
      }
    }
  }

  /// [read] 结束后记下 [controller] 读得怎样：读失败的按退避重试（见
  /// [rereadInterval]），读成功的移出重试。
  void _track(ConversationController controller, Future<void> read) {
    unawaited(
      read.catchError((Object _) {}).whenComplete(() => _settled(controller)),
    );
  }

  void _settled(ConversationController controller) {
    final id = controller.session.id;
    if (_disposed ||
        !_foreground ||
        !_catalogCurrent ||
        !controller.valid ||
        controller.suspended ||
        !identical(_sessions[id], controller)) {
      return;
    }
    // 还在加载的会话结果未定，等那次读结束再记；已在重试的照旧重试。
    if (controller.loading) return;
    if (controller.error == null) {
      _forget(id);
      return;
    }
    // 已有计时器的照旧等它；次数在到期时才加，所以期间的全量重读失败不会
    // 把间隔拉长。
    final retry = _failed.putIfAbsent(id, _Retry.new);
    retry.timer ??= Timer(rereadInterval * (1 << min(retry.count, 3)), () {
      retry
        ..timer = null
        ..count += 1;
      _retryDue.add(id);
      _retry();
    });
  }

  /// [id] 读成功了或不再关注：不再重试，次数归零。
  void _forget(String id) {
    _resumePending.remove(id);
    _failed.remove(id)?.timer?.cancel();
    _retryDue.remove(id);
  }

  void _stopRetries() {
    for (final retry in _failed.values) {
      retry.timer?.cancel();
    }
    _failed.clear();
    _retryDue.clear();
  }

  void _stopRereads() {
    _rereadCooldown?.cancel();
    _rereadCooldown = null;
    _rereadPending = false;
    _rereadTaskSummary = false;
    _stopRetries();
  }

  void _clear() {
    _catalogPaused = false;
    _summaryVersion = null;
    _controlChanges = host.inboxControlChanges;
    _resumePending.clear();
    for (final controller in _sessions.values) {
      controller
        ..removeListener(_notify)
        ..dispose();
    }
    _sessions.clear();
    for (final timer in _doneTimers.values) {
      timer.cancel();
    }
    _doneTimers.clear();
    _done.clear();
    _stopRereads();
    _waiting = 0;
    _checking.clear();
    _unreported = false;
    _uncheckable = false;
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  /// 和会话页一样：App 隐藏时这些会话不再算作当前状态，回到前台后逐个经
  /// [ConversationController.resume] 恢复，它先等电脑恢复线路再重读实时状态。
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached ||
        state == AppLifecycleState.hidden) {
      _foreground = false;
      // 回到前台时每个会话都会重新加载，不必补这期间的重读。
      _stopRereads();
      _resumePending.addAll(_sessions.keys);
      for (final controller in _sessions.values) {
        controller.suspend();
      }
    } else if (state == AppLifecycleState.resumed && !_foreground) {
      _foreground = true;
      for (final controller in _sessions.values.toList()) {
        if (controller.valid) {
          _track(controller, controller.resume(preserveLive: true));
        }
      }
    }
  }

  Future<void> _reload() async {
    for (final controller in _sessions.values.toList()) {
      if (controller.valid) _track(controller, controller.initialize());
    }
  }

  /// Reloads the catalog, then every followed conversation.
  Future<void> refresh() async {
    await host.refresh();
    await host.refreshTaskSummary();
    if (_disposed) return;
    await _reload();
  }

  /// Sends [choice] for [approval] through [controller]. Callers confirm a
  /// grant expansion first; [ApprovalChoice.broad] marks it confirmed.
  Future<ControlResult> approve(
    ConversationController controller,
    Approval approval,
    ApprovalChoice choice,
  ) => _control(
    controller,
    approval.requestId,
    switch (choice.role) {
      ApprovalDecisionRole.deny => InboxOutcome.denied,
      ApprovalDecisionRole.native => InboxOutcome.decided,
      _ => InboxOutcome.allowed,
    },
    choice.scope,
    () => controller.approve(
      approval,
      decision: choice.decision,
      nativeDecision: choice.nativeDecision,
      interactionDecision: choice.interactionDecision,
      confirmExtendedScope: choice.broad,
    ),
  );

  Future<ControlResult> answer(
    ConversationController controller,
    UserQuestionRequest question,
    Map<String, List<String>> answers, {
    Map<String, String>? answerNotes,
    InteractionDecision? interactionDecision,
  }) => _control(
    controller,
    question.requestId,
    InboxOutcome.answered,
    null,
    () => answerNotes != null
        ? controller.answer(
            question,
            answers,
            answerNotes: answerNotes,
            interactionDecision: interactionDecision,
          )
        : controller.answer(
            question,
            answers,
            interactionDecision: interactionDecision,
          ),
  );

  Future<ControlResult> _control(
    ConversationController controller,
    Object requestId,
    InboxOutcome outcome,
    String? scope,
    Future<ControlResult> Function() action,
  ) async {
    final generation = host.generation;
    try {
      final result = await action();
      if (!_disposed &&
          generation == host.generation &&
          controller.valid &&
          result.accepted) {
        final key = (controller.session.id, requestId);
        _doneTimers.remove(key)?.cancel();
        _done[key] = InboxDone(controller.session, outcome, scope);
        _doneTimers[key] = Timer(doneDuration, () {
          _doneTimers.remove(key);
          if (_done.remove(key) != null) _notify();
        });
        _notify();
      }
      return result;
    } finally {
      // An unknown outcome is recorded by the client for receipt checks.
      if (!_disposed && generation == host.generation) {
        if (host.taskSummary != null) _sync();
        unawaited(host.refreshPending().catchError((Object _) {}));
        // 没有事件流，结果要靠重读才能落到卡片上；只读不重发。
        if (controller.valid) _track(controller, controller.refreshLive());
      }
    }
  }

  /// Checks the receipts of operations whose outcome is unknown, then
  /// reloads the followed conversations. Nothing is sent again.
  Future<void> verify() async {
    await host.reconcile();
    if (!_disposed) await _reload();
  }

  @override
  void dispose() {
    if (_disposed) return;
    _clear();
    _disposed = true;
    host.removeListener(_sync);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }
}

/// 一个读失败的会话的退避：[count] 是这个会话已经连着重试了几次，用来翻倍
/// 间隔；[timer] 在它的下一次重试到期时触发，到期后为 null。
class _Retry {
  int count = 0;
  Timer? timer;
}

final inboxProvider = ChangeNotifierProvider<InboxController>((ref) {
  final controller = InboxController(ref.watch(hostProvider.notifier));
  return controller;
});
