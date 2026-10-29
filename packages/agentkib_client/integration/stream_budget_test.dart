// 真实宿主服务（WebAccessService）的事件流名额：每台设备最多 2 条，多出的回
// HTTP 429 stream_limit。App 只用目录流和正在看的会话流两条，切换会话先关旧流；
// 超出名额时客户端退避重试（宿主给 Retry-After 时照它等），不再每 2 秒重撞。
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

  /// 宿主此刻登记的事件流条数；旧版测试宿主不报告时为 null。
  Future<int?> streams() async {
    _process.stdin.writeln(jsonEncode({'operation': 'stats'}));
    expect(await _output.moveNext().timeout(const Duration(seconds: 5)), true);
    return jsonObject(jsonDecode(_output.current))['streams'] as int?;
  }

  /// 配对一台合成设备，返回客户端、它的凭证存储和唯一的合成会话。
  Future<(AgentKibClient, MemoryCredentialStore, String)> pair() async {
    final credentials = MemoryCredentialStore();
    final client = AgentKibClient(
      connection: HostConnection.https(origin),
      httpClient: IOClient(HttpClient(context: context)),
      credentialStore: credentials,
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

  /// 绕过客户端直接再要一条流，看宿主怎样拒绝：状态码和 Retry-After 秒数。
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

/// 每条订阅收到的更新，带上距开始的时间。
class _Timeline {
  final _clock = Stopwatch()..start();
  final _events = <String, List<(Duration, ConversationUpdate)>>{};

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

  List<Duration> refusals(String label) => [
    for (final (at, update) in _events[label]!)
      if (update.event.type == 'disconnected' &&
          update.event.data['reason'] == 'stream_limit')
        at,
  ];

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

Future<void> _until(bool Function() condition, String reason) async {
  final deadline = DateTime.now().add(const Duration(seconds: 10));
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) fail(reason);
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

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
      final streams = await fixture.streams();
      if (streams != null) expect(streams, 2);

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
      final after = await fixture.streams();
      if (after != null) expect(after, 2);
    },
    timeout: const Timeout(Duration(seconds: 60)),
  );

  test(
    'a stream beyond the budget backs off instead of retrying every 2 seconds',
    () async {
      final fixture = await _Fixture.start();
      final (client, credentials, sessionId) = await fixture.pair();
      final timeline = _Timeline();
      final catalog = client
          .watchSession('')
          .listen(timeline.listener('catalog'));
      addTearDown(catalog.cancel);
      final conversation = client
          .watchSession(sessionId)
          .listen(timeline.listener('conversation'));
      addTearDown(conversation.cancel);
      await _until(
        () =>
            timeline.saw('catalog', 'session-ready') &&
            timeline.ready('conversation'),
        'Streams did not become ready\n$timeline',
      );
      final (status, retryAfter) = await fixture.probe(
        credentials,
        client.connection,
      );
      if (status != 429) {
        markTestSkipped('The host accepted a third stream ($status)');
        return;
      }

      // 以前收件箱为每个关注的会话各开一条，这就是第三条。
      final extra = client
          .watchSession(sessionId)
          .listen(timeline.listener('extra'));
      await Future<void>.delayed(const Duration(seconds: 9));
      await extra.cancel();

      final refusals = timeline.refusals('extra');
      expect(refusals, isNotEmpty, reason: '$timeline');
      for (var i = 1; i < refusals.length; i++) {
        // 没有 Retry-After：2s、4s、8s… 翻倍；有就照它等，但不短于 2s。
        final wait = retryAfter == null
            ? Duration(seconds: 2 << (i - 1))
            : Duration(seconds: max(retryAfter, 2));
        expect(
          refusals[i] - refusals[i - 1],
          greaterThanOrEqualTo(wait - const Duration(milliseconds: 20)),
          reason: 'refusal $i\n$timeline',
        );
      }
      // 固定 2 秒重试在 9 秒里会被拒 5 次。
      if (retryAfter == null) {
        expect(refusals.length, lessThanOrEqualTo(3), reason: '$timeline');
      }
      expect(timeline.drops('catalog'), 0, reason: '$timeline');
      expect(timeline.drops('conversation'), 0, reason: '$timeline');
      final streams = await fixture.streams();
      if (streams != null) expect(streams, 2);
    },
    timeout: const Timeout(Duration(seconds: 60)),
  );
}
