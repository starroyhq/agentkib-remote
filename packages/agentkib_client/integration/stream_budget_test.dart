// AgentKib 0.36.1 的真实 WebAccessService 每台设备允许四条事件流。
// 达到限额时优先替换详情流。同一会话重连时可以替换半开的旧详情流。
// App 的常规目录与当前会话仍只用两条流。429 退避另在 stream_limit_test.dart 覆盖。
//
// 运行：cd packages/agentkib_client &&
//   AGENTKIB_SOURCE=/path/to/agentkib dart test integration/stream_budget_test.dart
import 'dart:async';
import 'dart:convert';
import 'dart:io';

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

  /// 模拟同一设备的另一个目录订阅，保持连接直到用例结束。
  Future<void> openCatalogStream(
    MemoryCredentialStore credentials,
    HostConnection connection,
  ) async {
    final stored = (await credentials.read(connection.storageKey))!;
    final raw = HttpClient(context: context);
    addTearDown(() => raw.close(force: true));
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
    final response = await request.close().timeout(const Duration(seconds: 10));
    expect(response.statusCode, 200);
    final subscription = response.listen(null);
    addTearDown(subscription.cancel);
  }
}

class _Link {
  _Link(this.client, this.upstream);
  final Socket client, upstream;
  bool frozen = false;
}

/// 测试宿主前面的一层本机 TCP 转发，用来模拟网络中断：[freeze] 之后此刻已有
/// 的连接不再转发、也不关闭，宿主那头就成了半开连接，继续占着流名额；新连接
/// 照常转发。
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

  Future<void> _close() async {
    for (final link in _links) {
      link.upstream.destroy();
      link.client.destroy();
    }
    _links.clear();
    await _server.close();
  }
}

class _ObservedStream {
  _ObservedStream(AgentKibClient client, String sessionId) {
    _subscription = client.watchSession(sessionId).listen((update) {
      _events.add(update.event);
      for (final notify in _waiters) {
        notify();
      }
    });
    addTearDown(cancel);
  }

  final _events = <HostEvent>[];
  final _waiters = <void Function()>{};
  late final StreamSubscription<ConversationUpdate> _subscription;

  Iterable<Object?> get disconnects => _events
      .where((event) => event.type == 'disconnected')
      .map((event) => event.data['reason']);

  bool saw(String type) => _events.any((event) => event.type == type);

  Future<void> cancel() => _subscription.cancel();

  Future<void> waitFor(String type, {int count = 1}) async {
    bool received() =>
        _events.where((event) => event.type == type).length >= count;
    if (received()) return;

    final done = Completer<void>();
    void notify() {
      if (received() && !done.isCompleted) done.complete();
    }

    _waiters.add(notify);
    try {
      await done.future.timeout(
        const Duration(seconds: 20),
        onTimeout: () => fail('Did not receive $type ($count): $this'),
      );
    } finally {
      _waiters.remove(notify);
    }
  }

  @override
  String toString() => _events
      .map((event) {
        final reason = event.data['reason'];
        return reason == null ? event.type : '${event.type}($reason)';
      })
      .join(' | ');
}

void main() {
  test(
    'catalog and the selected conversation use two streams when switching',
    () async {
      final fixture = await _Fixture.start();
      final (client, _, sessionId) = await fixture.pair();
      final catalog = _ObservedStream(client, '');
      final conversation = _ObservedStream(client, sessionId);
      await catalog.waitFor('session-ready');
      await conversation.waitFor('session-ready');
      expect(await fixture.streams(), 2);

      // 和 App 一样，关闭旧订阅并读取实时状态后再打开详情流。
      await conversation.cancel();
      await client.live(sessionId);
      final next = _ObservedStream(client, sessionId);
      await next.waitFor('session-ready');
      expect(await fixture.streams(), 2);
      expect(conversation.disconnects, isEmpty, reason: '$conversation');
      expect(next.disconnects, isEmpty, reason: '$next');
      expect(catalog.disconnects, isEmpty, reason: '$catalog');
    },
    timeout: const Timeout(Duration(seconds: 60)),
  );

  test(
    'a device retains four streams then replaces a detail before a catalog',
    () async {
      final fixture = await _Fixture.start();
      final (client, credentials, sessionId) = await fixture.pair();
      final catalog = _ObservedStream(client, '');
      await catalog.waitFor('session-ready');
      final detail = _ObservedStream(client, sessionId);
      await detail.waitFor('session-ready');

      for (final expectedCount in [3, 4]) {
        await fixture.openCatalogStream(credentials, client.connection);
        expect(await fixture.streams(), expectedCount);
        expect(detail.disconnects, isEmpty, reason: '$detail');
        expect(catalog.disconnects, isEmpty, reason: '$catalog');
      }

      await fixture.openCatalogStream(credentials, client.connection);
      await detail.waitFor('disconnected');
      // 关掉已被逐出的详情订阅，避免它自动重连并占用下一条名额。
      await detail.cancel();
      expect(detail.saw('unavailable'), isTrue, reason: '$detail');
      expect(detail.disconnects, ['stream_closed'], reason: '$detail');
      expect(catalog.disconnects, isEmpty, reason: '$catalog');
      expect(await fixture.streams(), 4);
    },
    timeout: const Timeout(Duration(seconds: 60)),
  );

  test(
    'after a network interruption, both streams reconnect with ghosts present',
    () async {
      final fixture = await _Fixture.start();
      final proxy = await _FreezingProxy.start(fixture.origin.port);
      final context = fixture.context;
      final (client, _, sessionId) = await fixture.pair(
        http: HttpClient(context: context)
          // 冻结后的新连接不复用已空闲的 TCP 连接。
          ..idleTimeout = const Duration(seconds: 1)
          ..connectionFactory = (_, _, _) => SecureSocket.startConnect(
            InternetAddress.loopbackIPv4.address,
            proxy.port,
            context: context,
          ),
        // 宿主每 15 秒发一次心跳，5 秒收不到字节时触发客户端的空闲超时。
        streamIdleTimeout: const Duration(seconds: 5),
      );
      final catalog = _ObservedStream(client, '');
      final detail = _ObservedStream(client, sessionId);
      final streams = [catalog, detail];
      await Future.wait(
        streams.map((stream) => stream.waitFor('session-ready')),
      );
      expect(await fixture.streams(), 2);

      proxy.freeze();
      expect(await fixture.streams(), 2);
      await Future.wait(
        streams.map((stream) => stream.waitFor('session-ready', count: 2)),
      );
      for (final stream in streams) {
        expect(stream.disconnects, ['stream_idle_timeout'], reason: '$stream');
      }

      // 同一会话的旧详情流已经被替换。旧目录仍占一个名额，所以新目录和
      // 新详情就绪后总计三条。冻结连接在夹具清理时关闭。
      expect(await fixture.streams(), 3);
    },
    timeout: const Timeout(Duration(seconds: 60)),
  );
}
