// UI inspection only. Never used by lib/main.dart or production builds.
import 'dart:async';
import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/account/account_repository.dart';
import 'package:agentkib_remote/core/config.dart';
import 'package:agentkib_remote/core/preferences.dart';
import 'package:agentkib_remote/core/providers.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:agentkib_remote/main.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import '../test/support/fakes.dart';

Future<void> main() async {
  if (!kDebugMode) throw StateError('Preview is debug-only');
  WidgetsFlutterBinding.ensureInitialized();
  final secrets = MemorySecrets();
  final host = HostRepository(
    secrets,
    clientFactory: (connection, _, _) => _PreviewClient(connection),
  );
  // Exercise the actual signed-out, unpaired pages without credentials or a
  // connection. This compile-time fixture flag is confined to this Debug host.
  if (!const bool.fromEnvironment('GLASS_ACCEPTANCE_EMPTY')) {
    await host.connect('https://preview.example.test', name: 'MacBook · 合成工作区');
  }
  final account = AccountRepository(
    config: AppConfig.environment(),
    store: secrets,
    client: MockClient(
      (_) async => http.Response('{"error":"native_auth_unavailable"}', 503),
    ),
  );
  final preferences = Preferences()
    ..theme = ThemeMode.dark
    ..locale = const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hans');
  runApp(
    ProviderScope(
      overrides: [
        secretStoreProvider.overrideWithValue(secrets),
        accountProvider.overrideWith((ref) => account),
        hostProvider.overrideWith((ref) => host),
        preferencesProvider.overrideWith((ref) => preferences),
      ],
      child: const AgentKibApp(),
    ),
  );
}

class _PreviewClient extends FakeHostClient {
  _PreviewClient(super.connection) {
    page = ConversationEventPage.fromJson({
      'events': [
        {
          'id': 'preview-user',
          'kind': 'user-message',
          'content': '帮我检查移动端的导航和输入体验。',
        },
        {
          'id': 'preview-agent',
          'kind': 'agent-message',
          'content':
              '已经完成导航调整。底部保留待处理、会话和我的三个入口，当前电脑会显示在页面标题下方。\n\n接下来验证：\n\n- 切换页面时保留选中状态\n- 输入框随键盘移动\n- 返回会话后继续阅读\n\n这些内容全部来自合成工作区，不会运行真实模型任务。',
        },
        {
          'id': 'preview-tool',
          'kind': 'tool-call',
          'tool_name': 'exec_command',
          'tool_status': 'completed',
          'content': 'flutter analyze\nNo issues found.',
        },
        {
          'id': 'preview-last',
          'kind': 'agent-message',
          'content': '可以在这里继续补充要求。发送仅用于验证本地界面，不会运行真实模型任务。',
        },
      ],
    });
  }
  // Match the real attachment chooser's capability gate. Acceptance only opens
  // and cancels that chooser; it does not select or upload a real device file.
  @override
  Future<SessionCapabilities> sessionCapabilities(
    String sessionId, {
    String agent = 'codex',
  }) async => SessionCapabilities.fromJson({
    'sessionId': sessionId,
    'features': {
      'attachments': {
        'available': sessionId == 'session-test' && agent == 'codex',
      },
    },
  });

  @override
  Stream<ConversationUpdate> watchSession(String sessionId) async* {
    if (sessionId.isNotEmpty) {
      yield ConversationUpdate(
        state: ConversationState(
          sessionId: sessionId,
          live: state,
          ready: true,
        ),
        event: const HostEvent(type: 'session-ready'),
      );
    }
    yield* updates.stream;
  }

  @override
  Future<ConversationCatalog> catalog() async => ConversationCatalog.fromJson({
    'workspaces': [
      {'id': 'workspace-test', 'name': 'AgentKib'},
    ],
    'sessions': [
      {
        ...testSession().json,
        'title': '检查移动端导航与输入',
        'updated_at': '2026-10-10T00:00:00Z',
      },
    ],
  });
}
