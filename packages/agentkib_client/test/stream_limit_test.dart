// 宿主用 HTTP 429 拒绝事件流（每台设备的流名额已满）时，客户端退避重试，
// 不再按固定 2 秒重撞；有 Retry-After 时照它等。其他失败保持原来的快速重连。
import 'dart:async';
import 'dart:convert';
import 'dart:io' show HttpDate;

import 'package:agentkib_client/agentkib_client.dart';
import 'package:http/http.dart' as http;
import 'package:test/test.dart';

import 'support.dart';

typedef _Refusal = ({int status, Map<String, String> headers, String error});

/// 前几次 /stream 按 [refusals] 拒绝，之后接受并保持流打开。
class _HostTransport extends http.BaseClient {
  final clock = Stopwatch()..start();
  final requests = <String, int>{};
  final requested = <Duration>[];
  final refusals = <_Refusal>[];
  final streams = <StreamController<List<int>>>[];
  _Refusal? catalogRefusal;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final path = endpoint(request);
    requests.update(path, (count) => count + 1, ifAbsent: () => 1);
    if (path != 'stream') {
      if (catalogRefusal case final refusal? when path == 'catalog') {
        catalogRefusal = null;
        return _refused(refusal);
      }
      return http.StreamedResponse(
        Stream.value(utf8.encode(jsonEncode(fixture(path)))),
        200,
        headers: {'content-type': 'application/json'},
      );
    }
    requested.add(clock.elapsed);
    if (refusals.isNotEmpty) {
      return _refused(refusals.removeAt(0));
    }
    final stream = StreamController<List<int>>();
    streams.add(stream);
    if (request is http.Abortable) {
      unawaited(
        request.abortTrigger?.then((_) {
          if (!stream.isClosed) unawaited(stream.close());
        }),
      );
    }
    return http.StreamedResponse(
      stream.stream,
      200,
      headers: {'content-type': 'text/event-stream'},
    );
  }

  http.StreamedResponse _refused(_Refusal refusal) => http.StreamedResponse(
    Stream.value(utf8.encode(jsonEncode({'error': refusal.error}))),
    refusal.status,
    headers: {'content-type': 'application/json', ...refusal.headers},
  );

  /// 相邻两次 /stream 请求之间的间隔。
  List<Duration> get gaps => [
    for (var i = 1; i < requested.length; i++) requested[i] - requested[i - 1],
  ];

  @override
  void close() {
    for (final stream in streams) {
      if (!stream.isClosed) unawaited(stream.close());
    }
  }
}

/// 流名额已满。
_Refusal _limit([Map<String, String> headers = const {}]) =>
    (status: 429, headers: headers, error: 'stream_limit');

/// 这台设备每分钟的请求额度用完：同样是 429，响应体不同。
_Refusal _rateLimited() =>
    (status: 429, headers: const {}, error: 'rate_limited');

/// 在记录计时器的 zone 里运行 [body]：每个计时器的时长记进 [timers]，计时器
/// 照常运行。用来精确核对退避等了多久，不受机器快慢影响。
Future<T> _recordingTimers<T>(
  List<Duration> timers,
  Future<T> Function() body,
) => runZoned(
  body,
  zoneSpecification: ZoneSpecification(
    createTimer: (self, parent, zone, duration, callback) {
      timers.add(duration);
      return parent.createTimer(zone, duration, callback);
    },
  ),
);

Future<void> _until(
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 5),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) fail('condition timed out');
    await Future<void>.delayed(const Duration(milliseconds: 2));
  }
}

/// 计时器不会早于设定时间触发；留 2ms 余量给两次读表之间的误差。
Matcher _atLeast(int milliseconds) =>
    greaterThanOrEqualTo(Duration(milliseconds: milliseconds - 2));

void main() {
  late _HostTransport transport;
  late List<ConversationUpdate> updates;

  Future<AgentKibClient> start({
    Duration reconnectDelay = const Duration(milliseconds: 1),
    required Duration streamLimitDelay,
    required Duration streamLimitMaxDelay,
    Duration streamRetryAfterMaxDelay = const Duration(minutes: 5),
    Duration hostRateLimitDelay = const Duration(minutes: 1),
    double jitter = 0,
    DateTime Function()? now,
  }) async {
    final client = AgentKibClient(
      connection: HostConnection.https(
        Uri.parse('https://host.example.invalid'),
      ),
      httpClient: transport,
      reconnectDelay: reconnectDelay,
      streamLimitDelay: streamLimitDelay,
      streamLimitMaxDelay: streamLimitMaxDelay,
      streamRetryAfterMaxDelay: streamRetryAfterMaxDelay,
      hostRateLimitDelay: hostRateLimitDelay,
      random: () => jitter,
      now: now,
    );
    addTearDown(client.close);
    await client.connect();
    final subscription = client.watchSession('s1').listen(updates.add);
    addTearDown(subscription.cancel);
    return client;
  }

  List<Object?> reasons() => [
    for (final update in updates)
      if (update.event.type == 'disconnected') update.event.data['reason'],
  ];

  setUp(() {
    transport = _HostTransport();
    updates = [];
  });

  test('defaults: 2s doubling to 30s for refusals, 2s for ordinary drops', () {
    final client = AgentKibClient(
      connection: HostConnection.https(
        Uri.parse('https://host.example.invalid'),
      ),
      httpClient: transport,
    );
    addTearDown(client.close);
    expect(client.reconnectDelay, const Duration(seconds: 2));
    expect(client.streamLimitDelay, const Duration(seconds: 2));
    expect(client.streamLimitMaxDelay, const Duration(seconds: 30));
    expect(client.streamRetryAfterMaxDelay, const Duration(minutes: 5));
  });

  test('429 doubles the wait up to the cap instead of a fixed loop', () async {
    transport.refusals.addAll(List.generate(6, (_) => _limit()));
    await start(
      streamLimitDelay: const Duration(milliseconds: 20),
      streamLimitMaxDelay: const Duration(milliseconds: 80),
    );
    await _until(() => updates.any((u) => u.event.type == 'connected'));
    expect(transport.requested, hasLength(7));
    final gaps = transport.gaps;
    for (final (index, wait) in [20, 40, 80, 80, 80, 80].indexed) {
      expect(gaps[index], _atLeast(wait), reason: 'refusal ${index + 1}');
    }
    // 不封顶的话第 6 次要等 640ms。
    expect(gaps.last, lessThan(const Duration(milliseconds: 400)));
    expect(reasons(), List.filled(6, 'stream_limit'));
    final details = [
      for (final update in updates) ?update.event.streamDisconnect,
    ];
    expect(details.map((detail) => detail.httpStatus), everyElement(429));
    expect(
      details.map((detail) => detail.phase),
      everyElement(StreamDisconnectPhase.headers),
    );
    expect(details.map((detail) => detail.retryDelayMs), [
      20,
      40,
      80,
      80,
      80,
      80,
    ]);
    expect(
      updates
          .where((u) => u.event.type == 'disconnected')
          .map((u) => u.connected),
      everyElement(isFalse),
    );
  });

  test('jitter adds at most a quarter of the wait', () async {
    final timers = <Duration>[];
    // 第一次 40ms，第二次翻倍到 80ms 又封顶在 60ms：抖动加在封顶之后。
    transport.refusals.addAll([_limit(), _limit()]);
    await _recordingTimers(
      timers,
      () => start(
        streamLimitDelay: const Duration(milliseconds: 40),
        streamLimitMaxDelay: const Duration(milliseconds: 60),
        jitter: 0.99,
      ),
    );
    await _until(() => transport.streams.length == 1);
    // 抖动取到 0.99 时多等 0.99/4：40ms → 49.9ms，60ms → 74.85ms。其余计时器
    // 是请求超时和流空闲超时，都以秒计。
    final waits = timers.where(
      (t) =>
          t > const Duration(milliseconds: 1) && t < const Duration(seconds: 1),
    );
    expect(waits, [
      const Duration(microseconds: 49900),
      const Duration(microseconds: 74850),
    ]);
    expect(transport.gaps, [_atLeast(50), _atLeast(75)]);
  });

  test(
    'an accepted stream resets the backoff; ordinary drops reconnect fast',
    () async {
      transport.refusals.addAll(List.generate(3, (_) => _limit()));
      await start(
        streamLimitDelay: const Duration(milliseconds: 50),
        streamLimitMaxDelay: const Duration(seconds: 5),
      );
      await _until(() => transport.streams.length == 1);
      expect(transport.gaps, [_atLeast(50), _atLeast(100), _atLeast(200)]);

      // 宿主结束这条流：普通断流，按 reconnectDelay 重连；这次又被拒一次。
      transport.refusals.add(_limit());
      final dropped = transport.clock.elapsed;
      unawaited(transport.streams.single.close());
      await _until(() => transport.streams.length == 2);
      expect(transport.requested, hasLength(6));
      expect(
        transport.requested[4] - dropped,
        lessThan(const Duration(milliseconds: 300)),
      );
      // 计数已清零：从 50ms 重新开始，而不是接着翻倍到 400ms。
      expect(transport.gaps.last, _atLeast(50));
      expect(transport.gaps.last, lessThan(const Duration(milliseconds: 300)));
      expect(reasons(), [
        'stream_limit',
        'stream_limit',
        'stream_limit',
        'stream_closed',
        'stream_limit',
      ]);
    },
  );

  test('Retry-After in seconds sets the wait', () async {
    transport.refusals.add(_limit({'retry-after': '1'}));
    await start(
      streamLimitDelay: const Duration(milliseconds: 10),
      streamLimitMaxDelay: const Duration(seconds: 5),
    );
    await _until(() => transport.streams.length == 1);
    expect(transport.gaps.single, _atLeast(1000));
    expect(reasons(), ['stream_limit']);
  });

  test(
    'Retry-After longer than the backoff cap is still honored, as a date too',
    () async {
      final now = DateTime.utc(2026, 10, 29, 12);
      transport.refusals.addAll([
        _limit({'retry-after': '1'}),
        _limit({
          'retry-after': HttpDate.format(now.add(const Duration(seconds: 1))),
        }),
      ]);
      await start(
        streamLimitDelay: const Duration(milliseconds: 10),
        streamLimitMaxDelay: const Duration(milliseconds: 50),
        now: () => now,
      );
      await _until(
        () => transport.streams.length == 1,
        timeout: const Duration(seconds: 10),
      );
      // 不看 Retry-After 的话最多等 50ms 多一点。
      expect(transport.gaps, [_atLeast(1000), _atLeast(1000)]);
      expect(reasons(), ['stream_limit', 'stream_limit']);
    },
  );

  test('an absurd Retry-After is bounded', () async {
    final now = DateTime.utc(2026, 10, 29, 12);
    transport.refusals.addAll([
      _limit({
        'retry-after': HttpDate.format(now.add(const Duration(hours: 1))),
      }),
      _limit({'retry-after': '3600'}),
    ]);
    await start(
      streamLimitDelay: const Duration(milliseconds: 10),
      streamLimitMaxDelay: const Duration(milliseconds: 50),
      streamRetryAfterMaxDelay: const Duration(milliseconds: 300),
      now: () => now,
    );
    await _until(() => transport.streams.length == 1);
    expect(transport.gaps, [_atLeast(300), _atLeast(300)]);
    expect(
      transport.requested.last - transport.requested.first,
      lessThan(const Duration(seconds: 3)),
    );
  });

  test('a host out of request budget waits for the old fixed window, '
      'recorded as stream_rate_limited', () async {
    transport.refusals.addAll([_rateLimited(), _rateLimited(), _limit()]);
    await start(
      streamLimitDelay: const Duration(milliseconds: 20),
      streamLimitMaxDelay: const Duration(seconds: 5),
      hostRateLimitDelay: const Duration(milliseconds: 90),
    );
    await _until(() => transport.streams.length == 1);
    expect(transport.gaps, [_atLeast(90), _atLeast(90), _atLeast(20)]);
    expect(reasons(), [
      'stream_rate_limited',
      'stream_rate_limited',
      'stream_limit',
    ]);
  });

  test(
    'HTTP Retry-After blocks both streams and repeated API requests',
    () async {
      final backoff = HostRequestBackoff();
      final connection = HostConnection.https(
        Uri.parse('https://host.example.invalid'),
      );
      final client = AgentKibClient(
        connection: connection,
        httpClient: transport,
        requestBackoff: backoff,
      );
      final replacement = AgentKibClient(
        connection: connection,
        httpClient: transport,
        requestBackoff: backoff,
      );
      addTearDown(client.close);
      addTearDown(replacement.close);
      await client.connect();
      final limited = isA<ApiException>()
          .having((e) => e.code, 'code', 'rate_limited')
          .having((e) => e.statusCode, 'HTTP status', 429);
      final paused = isA<ApiException>()
          .having((e) => e.code, 'code', 'request_budget_paused')
          .having((e) => e.statusCode, 'HTTP status', isNull);
      transport.catalogRefusal = (
        status: 429,
        headers: {'retry-after': '1'},
        error: 'rate_limited',
      );
      final refusedAt = transport.clock.elapsed;
      await expectLater(client.catalog(), throwsA(limited));
      final before = Map.of(transport.requests);
      final catalog = client.watchSession('').listen(updates.add);
      final session = client.watchSession('s1').listen(updates.add);
      addTearDown(catalog.cancel);
      addTearDown(session.cancel);
      await expectLater(client.catalog(), throwsA(paused));
      await expectLater(client.live('s1'), throwsA(paused));
      await expectLater(replacement.connect(), throwsA(paused));
      await expectLater(client.readRateDiagnostics(), throwsA(paused));
      expect(transport.requests, before);
      await _until(() => transport.requested.length == 2);
      expect(transport.requested.first - refusedAt, _atLeast(1000));
      await client.catalog();
      await client.readRateDiagnostics();
      expect(transport.requests['catalog'], 2);
      expect(transport.requests['access'], 2);
      expect(transport.requests['stream'], 2);
    },
  );

  test('short stream closures share a bounded start budget', () async {
    transport.refusals.addAll(
      List.generate(
        28,
        (_) => (
          status: 503,
          headers: const <String, String>{},
          error: 'runtime_unavailable',
        ),
      ),
    );
    final client = await start(
      streamLimitDelay: const Duration(milliseconds: 2),
      streamLimitMaxDelay: const Duration(milliseconds: 10),
    );
    final catalog = client.watchSession('').listen(updates.add);
    addTearDown(catalog.cancel);
    await _until(() => transport.requested.length == 24);
    await Future<void>.delayed(const Duration(milliseconds: 40));
    expect(transport.requests['stream'], 24);
    // A local SSE quota does not prevent ordinary reads.
    await client.catalog();
    expect(transport.requests['catalog'], 1);
  });

  test('Retry-After never retries faster than an ordinary reconnect', () async {
    transport.refusals.add(_limit({'retry-after': '0'}));
    await start(
      reconnectDelay: const Duration(milliseconds: 150),
      streamLimitDelay: const Duration(milliseconds: 10),
      streamLimitMaxDelay: const Duration(seconds: 5),
    );
    await _until(() => transport.streams.length == 1);
    expect(transport.gaps.single, _atLeast(150));
  });

  test('other refusals keep stream_unavailable and the fixed delay', () async {
    transport.refusals.addAll(
      List.generate(
        3,
        (_) => (
          status: 503,
          headers: const <String, String>{},
          error: 'runtime_unavailable',
        ),
      ),
    );
    await start(
      streamLimitDelay: const Duration(seconds: 1),
      streamLimitMaxDelay: const Duration(seconds: 5),
    );
    await _until(() => transport.streams.length == 1);
    expect(transport.requested, hasLength(4));
    // 按 429 退避至少要 1+2+4 秒；这里沿用 1ms 的普通重连。
    expect(
      transport.requested.last - transport.requested.first,
      lessThan(const Duration(milliseconds: 800)),
    );
    expect(reasons(), List.filled(3, 'stream_unavailable'));
  });

  test('cancelling during a long backoff stops retrying', () async {
    transport.refusals.add(_limit({'retry-after': '30'}));
    final client = await start(
      streamLimitDelay: const Duration(milliseconds: 10),
      streamLimitMaxDelay: const Duration(seconds: 30),
    );
    await _until(() => reasons().isNotEmpty);
    client.close();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(transport.requested, hasLength(1));
    expect(transport.streams, isEmpty);
  });
}
