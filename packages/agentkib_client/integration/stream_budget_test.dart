// 真实宿主服务（WebAccessService）的事件流名额：每台设备最多 2 条。v0.23.0 对多出
// 的回 HTTP 429 stream_limit；之后的宿主修复（PR #169）改为结束这台设备最早的流
// （event: unavailable）再接纳新流，只在全机 16 条已满时回 429。App 只用目录流和
// 正在看的会话流两条，切换会话先关旧流；被 429 拒绝时客户端退避重试（宿主给
// Retry-After 时照它等），不再每 2 秒重撞。
//
// 运行：cd packages/agentkib_client &&
//   AGENTKIB_SOURCE=/path/to/agentkib dart test integration/stream_budget_test.dart
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:http/io_client.dart';
import 'package:test/test.dart';

class _Fixture {
  _Fixture._(this._process, this._output, this.config);

  final Process _process;
  final StreamIterator<String> _output;
  final JsonMap config;

  Uri get origin => Uri.parse(config['origin'] as String);

  SecurityContext get context =>
      SecurityContext(withTrustedRoots: false)
        ..setTrustedCertificates(config['certificate'] as String);

  static Future<_Fixture> start() async {
    final source = Platform.environment['AGENTKIB_SOURCE'];
    if (source == null || source.isEmpty) {
      fail('Set AGENTKIB_SOURCE to the AgentKib source checkout');
    }
    final harness = File('../../tool/integration_host/start.mjs').absolute.path;
    final process = await Process.start('node', [harness, source]);
    final output = StreamIterator(
      process.stdout.transform(utf8.decoder).transform(const LineSplitter()),
    );
    final errors = StringBuffer();
    final stderr = process.stderr.transform(utf8.decoder).listen(errors.write);
    addTearDown(() async {
      await process.stdin.close();
      try {
        await process.exitCode.timeout(const Duration(seconds: 5));
      } on TimeoutException {
        process.kill();
      }
      await output.cancel();
      await stderr.cancel();
    });
    if (!await output.moveNext().timeout(const Duration(seconds: 30))) {
      fail('Fixture exited before ready: $errors');
    }
    final config = jsonObject(jsonDecode(output.current));
    expect(config['event'], 'ready');
    return _Fixture._(process, output, config);
  }

  /// 宿主此刻登记的事件流条数（本仓库的测试宿主在 stats 里报告）。
  Future<int> streams() async {
    _process.stdin.writeln(jsonEncode({'operation': 'stats'}));
    expect(await _output.moveNext().timeout(const Duration(seconds: 5)), true);
    final streams = jsonObject(jsonDecode(_output.current))['streams'];
    if (streams is! int) fail('The fixture did not report its streams');
    return streams;
  }

  /// 配对一台合成设备，返回客户端、它的凭证存储和唯一的合成会话。
  Future<(AgentKibClient, MemoryCredentialStore, String)> pair({
    HttpClient? http,
    Duration streamIdleTimeout = const Duration(seconds: 45),
  }) async {
    final credentials = MemoryCredentialStore();
    final client = AgentKibClient(
      connection: HostConnection.https(origin),
      httpClient: IOClient(http ?? HttpClient(context: context)),
      credentialStore: credentials,
      streamIdleTimeout: streamIdleTimeout,
    );
    addTearDown(client.close);
    await client.connect();
    final paired = await client.pair(
      code: config['code'] as String,
      deviceName: 'Synthetic stream budget',
    );
    expect(paired.approved, isTrue);
    return (client, credentials, (await client.catalog()).sessions.single.id);
  }

  /// 绕过客户端直接再要一条流，看宿主拒绝还是接纳：状态码和 Retry-After 秒数。
  /// 被接纳的流随即关掉。
  Future<(int, int?)> probe(
    MemoryCredentialStore credentials,
    HostConnection connection,
  ) async {
    final stored = (await credentials.read(connection.storageKey))!;
    final raw = HttpClient(context: context);
    try {
      final request = await raw.getUrl(
        connection.endpoint('stream', {'protocolVersion': '2'}),
      );
      request.headers
        ..set('Origin', origin.origin)
        ..set('Accept', 'text/event-stream')
        ..set(
          'Cookie',
          stored.cookies.map((c) => '${c.name}=${c.value}').join('; '),
        );
      final response = await request.close();
      final retryAfter = response.headers.value('retry-after');
      // 真被接受的话这是一条不会结束的流，下面的 force 关闭会断开它。
      if (response.statusCode != 200) await response.drain<void>();
      return (
        response.statusCode,
        retryAfter == null ? null : int.tryParse(retryAfter.trim()),
      );
    } finally {
      raw.close(force: true);
    }
  }
}

class _Link {
  _Link(this.client, this.upstream);
  final Socket client, upstream;
  bool frozen = false;
}

/// 测试宿主前面的一层本机 TCP 转发，用来模拟网络中断：[freeze] 之后此刻已有
/// 的连接不再转发、也不关闭，宿主那头就成了半开连接，继续占着流名额；新连接
/// 照常转发。[release] 断开冻结的连接，宿主随之释放它们占着的名额。
class _FreezingProxy {
  _FreezingProxy._(this._server);

  final ServerSocket _server;
  final _links = <_Link>[];

  int get port => _server.port;

  static Future<_FreezingProxy> start(int target) async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final proxy = _FreezingProxy._(server);
    addTearDown(proxy._close);
    server.listen((client) async {
      final Socket upstream;
      try {
        upstream = await Socket.connect(InternetAddress.loopbackIPv4, target);
      } catch (_) {
        client.destroy();
        return;
      }
      final link = _Link(client, upstream);
      proxy._links.add(link);
      for (final (from, to) in [(client, upstream), (upstream, client)]) {
        unawaited(from.done.then((_) {}, onError: (Object _) {}));
        from.listen(
          (data) {
            if (link.frozen) return;
            try {
              to.add(data);
            } catch (_) {
              // 另一头已经关了。
            }
          },
          onDone: () {
            if (!link.frozen) to.destroy();
          },
          onError: (Object _) {},
          cancelOnError: true,
        );
      }
    });
    return proxy;
  }

  void freeze() {
    for (final link in _links) {
      link.frozen = true;
    }
  }

  void release() {
    for (final link in _links.where((link) => link.frozen).toList()) {
      link.upstream.destroy();
      link.client.destroy();
      _links.remove(link);
    }
  }

  Future<void> _close() async {
    for (final link in _links) {
      link.upstream.destroy();
      link.client.destroy();
    }
    _links.clear();
    await _server.close();
  }
}

/// 每条订阅收到的更新，带上距开始的时间。
class _Timeline {
  final _clock = Stopwatch()..start();
  final _events = <String, List<(Duration, ConversationUpdate)>>{};

  Duration get now => _clock.elapsed;

  void Function(ConversationUpdate) listener(String label) {
    final events = _events[label] = [];
    return (update) => events.add((_clock.elapsed, update));
  }

  bool ready(String label) =>
      _events[label]!.isNotEmpty && _events[label]!.last.$2.state.ready;

  bool saw(String label, String type) =>
      _events[label]!.any((event) => event.$2.event.type == type);

  int drops(String label) => _events[label]!
      .where((event) => event.$2.event.type == 'disconnected')
      .length;

  /// 以 [reason] 断开的时间。
  List<Duration> disconnects(String label, String reason) => [
    for (final (at, update) in _events[label]!)
      if (update.event.type == 'disconnected' &&
          update.event.data['reason'] == reason)
        at,
  ];

  List<Duration> refusals(String label) => disconnects(label, 'stream_limit');

  /// [after] 之后第一次收到 session-ready 的时间。
  Duration? readyAfter(String label, Duration after) {
    for (final (at, update) in _events[label]!) {
      if (at > after && update.event.type == 'session-ready') return at;
    }
    return null;
  }

  @override
  String toString() {
    final lines = <String>[];
    for (final MapEntry(:key, :value) in _events.entries) {
      final events = [
        for (final (at, update) in value)
          '${(at.inMilliseconds / 1000).toStringAsFixed(1)}s '
              '${update.event.type}'
              '${update.event.data['reason'] == null ? '' : '(${update.event.data['reason']})'}',
      ];
      lines.add('$key: ${events.join(' | ')}');
    }
    return lines.join('\n');
  }
}

Future<void> _until(
  bool Function() condition,
  String reason, {
  Duration timeout = const Duration(seconds: 10),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) fail(reason);
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

/// 允许的计时误差。
const _slack = Duration(milliseconds: 20);

void main() {
  test(
    'catalog and one conversation stay connected; switching closes the old stream first',
    () async {
      final fixture = await _Fixture.start();
      final (client, _, sessionId) = await fixture.pair();
      final timeline = _Timeline();
      final catalog = client
          .watchSession('')
          .listen(timeline.listener('catalog'));
      addTearDown(catalog.cancel);
      var conversation = client
          .watchSession(sessionId)
          .listen(timeline.listener('conversation'));
      await _until(
        () =>
            timeline.saw('catalog', 'session-ready') &&
            timeline.ready('conversation'),
        'Streams did not become ready\n$timeline',
      );
      expect(await fixture.streams(), 2);

      // 原来的复现里多出的流每 2 秒断一次；两条以内一次都不应断。
      await Future<void>.delayed(const Duration(seconds: 5));
      expect(timeline.drops('catalog'), 0, reason: '$timeline');
      expect(timeline.drops('conversation'), 0, reason: '$timeline');

      // 和 App 切换会话一样：先关掉旧会话的流，读一次实时状态，再开新的。
      await conversation.cancel();
      await client.live(sessionId);
      conversation = client
          .watchSession(sessionId)
          .listen(timeline.listener('next'));
      addTearDown(conversation.cancel);
      await _until(
        () => timeline.ready('next'),
        'Next conversation stream did not become ready\n$timeline',
      );
      expect(timeline.drops('next'), 0, reason: '$timeline');
      expect(timeline.drops('catalog'), 0, reason: '$timeline');
      expect(await fixture.streams(), 2);
    },
    timeout: const Timeout(Duration(seconds: 60)),
  );

  test(
    'a stream beyond the budget backs off instead of retrying every 2 seconds, '
    'or replaces the oldest stream',
    () async {
      final fixture = await _Fixture.start();
      final (client, credentials, sessionId) = await fixture.pair();
      final timeline = _Timeline();
      // 目录流登记好了再开会话流，宿主那边最早的流就是目录流。
      final catalog = client
          .watchSession('')
          .listen(timeline.listener('catalog'));
      addTearDown(catalog.cancel);
      await _until(
        () => timeline.saw('catalog', 'session-ready'),
        'Catalog stream did not become ready\n$timeline',
      );
      final conversation = client
          .watchSession(sessionId)
          .listen(timeline.listener('conversation'));
      addTearDown(conversation.cancel);
      await _until(
        () => timeline.ready('conversation'),
        'Conversation stream did not become ready\n$timeline',
      );
      final (status, retryAfter) = await fixture.probe(
        credentials,
        client.connection,
      );

      if (status == 200) {
        // 宿主用新流替换了这台设备最早的流（宿主修复 PR #169）：目录流收到
        // unavailable 后按普通断流等 2 秒重连，不被拒绝；会话流不受影响。探测的
        // 流已经关掉。这里不再开常驻的第三条流，三条常驻的流会轮流把最早的挤掉。
        await _until(
          () => timeline.disconnects('catalog', 'stream_closed').isNotEmpty,
          'The oldest stream was not replaced\n$timeline',
        );
        expect(
          timeline.saw('catalog', 'unavailable'),
          isTrue,
          reason: '$timeline',
        );
        final closedAt = timeline
            .disconnects('catalog', 'stream_closed')
            .single;
        await _until(
          () => timeline.readyAfter('catalog', closedAt) != null,
          'The replaced stream did not reconnect\n$timeline',
        );
        final delay = timeline.readyAfter('catalog', closedAt)! - closedAt;
        expect(
          delay,
          greaterThanOrEqualTo(client.reconnectDelay - _slack),
          reason: '$timeline',
        );
        expect(
          delay,
          lessThan(client.reconnectDelay + const Duration(seconds: 2)),
          reason: '$timeline',
        );
        expect(await fixture.streams(), 2);
        expect(timeline.refusals('catalog'), isEmpty, reason: '$timeline');
        expect(timeline.drops('catalog'), 1, reason: '$timeline');
        expect(
          timeline.saw('conversation', 'unavailable'),
          isFalse,
          reason: '$timeline',
        );
        expect(timeline.drops('conversation'), 0, reason: '$timeline');
        return;
      }

      // 宿主拒绝第三条流（v0.23.0 起每台设备 2 条）。
      expect(
        status,
        429,
        reason:
            'The host must refuse a third stream from one device, '
            'or replace its oldest stream',
      );

      // 以前收件箱为每个关注的会话各开一条，这就是第三条。
      final extra = client
          .watchSession(sessionId)
          .listen(timeline.listener('extra'));
      await Future<void>.delayed(const Duration(seconds: 9));
      await extra.cancel();

      final refusals = timeline.refusals('extra');
      expect(refusals.length, greaterThanOrEqualTo(2), reason: '$timeline');
      for (var i = 1; i < refusals.length; i++) {
        // 没有 Retry-After：2s、4s、8s… 翻倍；有就照它等，但不短于 2s。
        final wait = retryAfter == null
            ? Duration(seconds: 2 << (i - 1))
            : Duration(seconds: max(retryAfter, 2));
        expect(
          refusals[i] - refusals[i - 1],
          greaterThanOrEqualTo(wait - _slack),
          reason: 'refusal $i\n$timeline',
        );
      }
      // 固定 2 秒重试在 9 秒里会被拒 5 次。
      if (retryAfter == null) {
        expect(refusals.length, lessThanOrEqualTo(3), reason: '$timeline');
      }
      expect(timeline.drops('catalog'), 0, reason: '$timeline');
      expect(timeline.drops('conversation'), 0, reason: '$timeline');
      expect(await fixture.streams(), 2);
    },
    timeout: const Timeout(Duration(seconds: 60)),
  );

  test('after a network interruption, half-open old streams cause backoff, '
      'and the streams come back once the host frees them', () async {
    final fixture = await _Fixture.start();
    final proxy = await _FreezingProxy.start(fixture.origin.port);
    final context = fixture.context;
    final (client, _, sessionId) = await fixture.pair(
      http: HttpClient(context: context)
        // 冻结时池里空闲的长连接也冻住了；1 秒不用就关掉，重连不会挑中它们。
        ..idleTimeout = const Duration(seconds: 1)
        ..connectionFactory = (_, _, _) => SecureSocket.startConnect(
          InternetAddress.loopbackIPv4.address,
          proxy.port,
          context: context,
        ),
      // 宿主每 15 秒发一次心跳；这里 5 秒收不到字节就算断流，不必等 45 秒。
      streamIdleTimeout: const Duration(seconds: 5),
    );
    const labels = ['catalog', 'conversation'];
    final timeline = _Timeline();
    for (final label in labels) {
      final subscription = client
          .watchSession(label == 'catalog' ? '' : sessionId)
          .listen(timeline.listener(label));
      addTearDown(subscription.cancel);
    }
    await _until(
      () =>
          timeline.saw('catalog', 'session-ready') &&
          timeline.ready('conversation'),
      'Streams did not become ready\n$timeline',
    );
    expect(await fixture.streams(), 2);

    // 网络中断：两条流的旧连接在宿主那头成了半开连接。
    proxy.freeze();
    final frozenAt = timeline.now;
    await _until(
      () => labels.every(
        (label) =>
            timeline.refusals(label).isNotEmpty ||
            timeline.readyAfter(label, frozenAt) != null,
      ),
      'Streams did not reconnect after the interruption\n$timeline',
      timeout: const Duration(seconds: 20),
    );
    for (final label in labels) {
      expect(
        timeline.disconnects(label, 'stream_idle_timeout'),
        isNotEmpty,
        reason: '$label\n$timeline',
      );
    }

    if (labels.every((label) => timeline.refusals(label).isEmpty)) {
      // 宿主用新流替换了这台设备占着名额的旧流（并行的宿主修复）：空闲超时后
      // 第一次重连就成功，不被拒绝。
      for (final label in labels) {
        expect(
          timeline.readyAfter(label, frozenAt)! - frozenAt,
          lessThan(const Duration(seconds: 10)),
          reason: '$label\n$timeline',
        );
      }
      expect(await fixture.streams(), 2);
      return;
    }

    // 宿主还让半开旧连接占着名额（v0.23.0）：重连被 429 拒绝，客户端按 2、4、
    // 8 秒退避，而不是每 2 秒重撞。
    await _until(
      () => labels.every((label) => timeline.refusals(label).length >= 3),
      'Refusals did not continue with backoff\n$timeline',
      timeout: const Duration(seconds: 30),
    );
    // 宿主释放旧连接（这里断开冻结的连接；真实网络里要等宿主发现连接已死）。
    proxy.release();
    final releasedAt = timeline.now;
    await _until(
      () => labels.every(
        (label) => timeline.readyAfter(label, releasedAt) != null,
      ),
      'Streams did not come back after the host freed them\n$timeline',
      timeout: const Duration(seconds: 20),
    );
    for (final label in labels) {
      final refusals = timeline.refusals(label);
      // 第 4 次重连在放开之后，直接连上。
      expect(refusals, hasLength(3), reason: '$label\n$timeline');
      expect(
        refusals[1] - refusals[0],
        greaterThanOrEqualTo(const Duration(seconds: 2) - _slack),
        reason: '$label\n$timeline',
      );
      expect(
        refusals[2] - refusals[1],
        greaterThanOrEqualTo(const Duration(seconds: 4) - _slack),
        reason: '$label\n$timeline',
      );
      // 下一次在 8 秒起、至多 10 秒的退避之后。
      expect(
        timeline.readyAfter(label, releasedAt)! - refusals[2],
        lessThan(const Duration(seconds: 12)),
        reason: '$label\n$timeline',
      );
    }
    expect(await fixture.streams(), 2);
  }, timeout: const Timeout(Duration(seconds: 90)));
}
