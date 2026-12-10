import 'dart:async';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/account/account_repository.dart';
import 'package:agentkib_remote/conversations/conversation_connection_gate.dart';
import 'package:agentkib_remote/conversations/conversation_controller.dart';
import 'package:agentkib_remote/conversations/conversation_header.dart';
import 'package:agentkib_remote/conversations/conversation_screen.dart';
import 'package:agentkib_remote/conversations/delegation.dart';
import 'package:agentkib_remote/conversations/project_agent_review_panel.dart';
import 'package:agentkib_remote/conversations/project_agent_screen.dart';
import 'package:agentkib_remote/conversations/worker_assignment_sheet.dart';
import 'package:agentkib_remote/conversations/worker_display_name.dart';
import 'package:agentkib_remote/conversations/worker_report_card.dart';
import 'package:agentkib_remote/core/config.dart';
import 'package:agentkib_remote/core/preferences.dart';
import 'package:agentkib_remote/core/providers.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:agentkib_remote/l10n/app_localizations.dart';
import 'package:agentkib_remote/ui/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fakes.dart';

class _Host extends Mock implements HostRepository {
  final List<VoidCallback> _listeners = [];

  @override
  void addListener(VoidCallback listener) => _listeners.add(listener);

  @override
  void removeListener(VoidCallback listener) => _listeners.remove(listener);

  @override
  void notifyListeners() {
    for (final listener in List<VoidCallback>.of(_listeners)) {
      listener();
    }
  }
}

class _Client extends Mock implements AgentKibClient {}

class _Controller extends Mock implements ConversationController {}

ConversationCatalog _catalog(List<Map<String, Object?>> sessions) =>
    ConversationCatalog.fromJson({
      'sessions': [
        for (final session in sessions)
          {
            'workspace_id': 'w1',
            'agent': 'codex',
            'availability': 'readable',
            'archived': false,
            'sidechain': false,
            ...session,
          },
      ],
      'workspaces': [
        {'id': 'w1', 'name': 'AgentKib', 'path': '/fixture/agentkib'},
      ],
    });

Widget _app(Widget child, {Locale locale = const Locale('zh')}) => MaterialApp(
  locale: locale,
  supportedLocales: AppLocalizations.supportedLocales,
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  theme: buildAppTheme(Brightness.light),
  builder: (_, child) => LiquidGlassTheme(
    data: const LiquidGlassThemeData(
      reduceTransparency: true,
      reduceMotion: true,
    ),
    child: child!,
  ),
  home: Scaffold(body: child),
);

ConversationItem _reportItem(List<Map<String, Object?>> parts) =>
    ConversationItem.fromJson({
      'id': 'item-report',
      'kind': 'user-message',
      'timestamp': '2026-12-08T01:00:00Z',
      'content': '[AgentKib report]',
      'attachment_count': 0,
      'truncated': false,
      'worker_reports': {
        'reportId': 'report-u310',
        'parts': parts,
      },
    });

void main() {
  group('U310 / P30 Worker display name — delegation mark', () {
    testWidgets('omits worker slot name and shows Worker · 委派自 X in 4 locales', (
      tester,
    ) async {
      final cases = <(Locale, String, String, String, String)>[
        (
          const Locale('zh'),
          '发布主控',
          'Worker · 委派自 发布主控',
          'Worker · 委派自 未命名会话',
          'Worker · 委派自 项目 Agent',
        ),
        (
          const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'),
          '發布主控',
          'Worker · 委派自 發布主控',
          'Worker · 委派自 未命名對話',
          'Worker · 委派自 專案 Agent',
        ),
        (
          const Locale('ja'),
          'リリース',
          'ワーカー · 委任元 リリース',
          'ワーカー · 委任元 無題の会話',
          'ワーカー · 委任元 プロジェクト Agent',
        ),
        (
          const Locale('en'),
          'Release',
          'Worker · Delegated by Release',
          'Worker · Delegated by Untitled session',
          'Worker · Delegated by Project Agent',
        ),
      ];

      for (final (locale, leadTitle, expectedNamed, expectedUntitled, expectedFallback)
          in cases) {
        final s = lookupAppLocalizations(locale);
        final role = SessionOrchestration.fromJson({
          'role': 'worker',
          'leadId': 'lead-1',
          'name': 'worker-3',
        });

        final namedCatalog = _catalog([
          {'id': 'lead-1', 'agent': 'claude-code', 'title': leadTitle},
        ]);
        final named = delegationMark(role, s, catalog: namedCatalog)!;
        expect(named.text, expectedNamed, reason: '$locale named text');
        expect(named.label, expectedNamed, reason: '$locale named label');
        expect(named.text, isNot(contains('worker-3')));

        final untitledCatalog = _catalog([
          {'id': 'lead-1', 'agent': 'claude-code', 'title': '   '},
        ]);
        final untitled = delegationMark(role, s, catalog: untitledCatalog)!;
        expect(untitled.text, expectedUntitled, reason: '$locale untitled');
        expect(untitled.label, expectedUntitled, reason: '$locale untitled label');

        final missing = delegationMark(role, s, catalog: _catalog(const []))!;
        expect(missing.text, expectedFallback, reason: '$locale missing lead');
        expect(missing.label, expectedFallback, reason: '$locale missing label');
      }
    });

    testWidgets(
      'ConversationHeader replaces worker slot name with Worker · 委派自 X',
      (tester) async {
        final catalog = _catalog([
          {'id': 'lead-1', 'agent': 'claude-code', 'title': '发布主控'},
        ]);
        final workerSession = SessionSummary.fromJson({
          'id': 'w-1',
          'workspace_id': 'w1',
          'agent': 'codex',
          'title': '登录鉴权改造',
          'availability': 'readable',
          'orchestration': {
            'role': 'worker',
            'leadId': 'lead-1',
            'name': 'worker-3',
          },
        });
        await tester.pumpWidget(
          _app(
            ConversationHeader(
              title: '登录鉴权改造',
              session: workerSession,
              catalog: catalog,
              workspace: 'AgentKib',
              computer: 'Work Mac',
              actions: (_) => const [],
            ),
          ),
        );
        expect(find.text('Worker · 委派自 发布主控 · AgentKib'), findsOneWidget);
        expect(find.textContaining('worker-3'), findsNothing);
      },
    );

    test('resolveWorkerDisplayGroup disambiguates same-name same-role and deduped-role collisions only', () {
      final s = lookupAppLocalizations(const Locale('zh'));
      final catalog = _catalog([
        {'id': 'sess-rev-1a2b', 'title': '代码审查'},
        {'id': 'sess-rev-3c4d', 'title': '代码审查'},
        {'id': 'sess-arch-5e6f', 'title': '架构'},
        {'id': 'sess-arch-7a8b', 'title': '架构'},
      ]);
      final resolved = resolveWorkerDisplayGroup(
        [
          (sessionId: 'sess-rev-1a2b', fallbackName: 'worker-1', roleLabel: '主审'),
          (sessionId: 'sess-rev-3c4d', fallbackName: 'worker-2', roleLabel: ' 主审 '),
          // Role matches title ('架构') -> hidden role pill -> collides with no-role '架构'.
          (sessionId: 'sess-arch-5e6f', fallbackName: 'worker-3', roleLabel: '架构'),
          (sessionId: 'sess-arch-7a8b', fallbackName: 'worker-4', roleLabel: null),
        ],
        strings: s,
        catalog: catalog,
      );
      expect(resolved[0].displayName, '代码审查 · 1a2b');
      expect(resolved[0].visibleRoleLabel, '主审');
      expect(resolved[1].displayName, '代码审查 · 3c4d');
      expect(resolved[1].visibleRoleLabel, '主审');
      expect(resolved[2].displayName, '架构 · 5e6f');
      expect(resolved[2].visibleRoleLabel, isNull);
      expect(resolved[3].displayName, '架构 · 7a8b');
      expect(resolved[3].visibleRoleLabel, isNull);
    });

    test(
      'deduplicateWorkerRoleLabel omits role when contained in trimmed case-insensitive displayName',
      () {
        expect(deduplicateWorkerRoleLabel('前端', '前端工程师'), isNull);
        expect(deduplicateWorkerRoleLabel(' qa ', '  Mobile QA Review  '), isNull);
        expect(deduplicateWorkerRoleLabel('架构', '架构'), isNull);
        expect(deduplicateWorkerRoleLabel('   ', '前端工程师'), isNull);
        expect(deduplicateWorkerRoleLabel(null, '前端工程师'), isNull);
        expect(deduplicateWorkerRoleLabel(' 测试 ', '前端工程师'), '测试');
        expect(deduplicateWorkerRoleLabel('前端', '   '), '前端');
      },
    );

    test(
      'resolveWorkerDisplayGroup compares deduplicated visible roles and appends 4-char short ID when containment-deduped peers collide',
      () {
        final s = lookupAppLocalizations(const Locale('zh'));
        final catalog = _catalog([
          {'id': 'sess-fe-1111', 'title': '前端架构评审'},
          {'id': 'sess-fe-2222', 'title': '前端架构评审'},
          {'id': 'sess-fe-3333', 'title': '前端架构评审'},
          {'id': 'sess-qa-4444', 'title': 'Mobile QA Review'},
          {'id': 'sess-qa-5555', 'title': 'Mobile QA Review'},
        ]);
        final resolved = resolveWorkerDisplayGroup(
          [
            // Both roles ('前端', '架构') are contained in '前端架构评审' ->
            // both deduplicate to null visible role -> collide & get 4-char IDs.
            (
              sessionId: 'sess-fe-1111',
              fallbackName: 'worker-1',
              roleLabel: '前端',
            ),
            (
              sessionId: 'sess-fe-2222',
              fallbackName: 'worker-2',
              roleLabel: '架构',
            ),
            // Same title, distinct visible role ('测试' not in '前端架构评审') ->
            // no collision, keeps visible role and no short ID.
            (
              sessionId: 'sess-fe-3333',
              fallbackName: 'worker-3',
              roleLabel: ' 测试 ',
            ),
            // Case-insensitive + trimmed containment collision with no-role peer.
            (
              sessionId: 'sess-qa-4444',
              fallbackName: 'worker-4',
              roleLabel: ' qa ',
            ),
            (
              sessionId: 'sess-qa-5555',
              fallbackName: 'worker-5',
              roleLabel: null,
            ),
          ],
          strings: s,
          catalog: catalog,
        );

        expect(resolved[0].displayName, '前端架构评审 · 1111');
        expect(resolved[0].disambiguator, '1111');
        expect(resolved[0].visibleRoleLabel, isNull);

        expect(resolved[1].displayName, '前端架构评审 · 2222');
        expect(resolved[1].disambiguator, '2222');
        expect(resolved[1].visibleRoleLabel, isNull);

        expect(resolved[2].displayName, '前端架构评审');
        expect(resolved[2].disambiguator, isNull);
        expect(resolved[2].visibleRoleLabel, '测试');

        expect(resolved[3].displayName, 'Mobile QA Review · 4444');
        expect(resolved[3].disambiguator, '4444');
        expect(resolved[3].visibleRoleLabel, isNull);

        expect(resolved[4].displayName, 'Mobile QA Review · 5555');
        expect(resolved[4].disambiguator, '5555');
        expect(resolved[4].visibleRoleLabel, isNull);
      },
    );

    test(
      'deduplicateWorkerRoleLabel and resolveWorkerDisplayGroup match JS Unicode normalization for Final_Sigma, dotted İ, and grouping',
      () {
        final s = lookupAppLocalizations(const Locale('zh'));

        // 1) Greek Final_Sigma: 'ΟΣΑ Review' lowers to 'οσα review', while
        //    'ΟΣ' lowers to 'ος' (final sigma U+03C2) -> NOT contained!
        expect(deduplicateWorkerRoleLabel('ΟΣ', 'ΟΣΑ Review'), 'ΟΣ');
        //    When 'ΟΣ' is word-final in the title, both end in 'ος' -> omitted.
        expect(deduplicateWorkerRoleLabel('ΟΣ', 'Review ΟΣ'), isNull);
        //    Contextual Case_Ignorable characters around Σ:
        expect(deduplicateWorkerRoleLabel('Σ', 'Α\u2019Σ'), 'Σ'); // 'σ' not in 'α\u2019ς'
        expect(deduplicateWorkerRoleLabel('Α\u2019Σ', 'α\u2019ς task'), isNull);
        expect(deduplicateWorkerRoleLabel('ΑΣ\u2019Β', 'ασ\u2019β task'), isNull);
        expect(deduplicateWorkerRoleLabel('ΣΣ', 'σς task'), isNull);

        // 2) Turkish dotted İ (U+0130): lowers to 'i\u0307' (U+0069 U+0307),
        //    so 'Inceleme raporu' does NOT contain 'İnceleme'.
        expect(
          deduplicateWorkerRoleLabel('İnceleme', 'Inceleme raporu'),
          'İnceleme',
        );
        expect(
          deduplicateWorkerRoleLabel('İnceleme', 'İnceleme raporu'),
          isNull,
        );
        expect(
          deduplicateWorkerRoleLabel('İnceleme', 'i\u0307nceleme raporu'),
          isNull,
        );

        // 3) Extended Unicode & supplementary-plane casing + ECMA trim (U+0085 not trimmed).
        expect(deduplicateWorkerRoleLabel('ԥ', 'Ԥ Task'), isNull);
        expect(deduplicateWorkerRoleLabel('ꭰ', 'Ꭰ Task'), isNull);
        expect(deduplicateWorkerRoleLabel('𐐨', '𐐀 Flow'), isNull);
        expect(deduplicateWorkerRoleLabel('\u0085QA\u0085', 'QA'), '\u0085QA\u0085');

        // 4) Collision grouping on real catalog rows:
        //    - 'ΟΣΑ Review' + 'ΟΣ' keeps role and does NOT collide with no-role 'ΟΣΑ Review'.
        //    - 'Inceleme raporu' + 'İnceleme' keeps role and does NOT collide with no-role 'Inceleme raporu'.
        //    - 'İnceleme' vs 'Inceleme' (distinct JS lowercase keys) do NOT collide.
        //    - 'ΟΣ' vs 'οσ' do NOT collide, while 'ΟΣ' vs 'ος' DO collide.
        //    - 'Review ΟΣ' + 'ΟΣ' is deduped and collides with no-role 'Review ΟΣ'.
        //    - 'İnceleme raporu' + 'İnceleme' is deduped and collides with no-role 'İnceleme raporu'.
        final catalog = _catalog([
          {'id': 'sess-gr-1111', 'title': 'ΟΣΑ Review'},
          {'id': 'sess-gr-2222', 'title': 'ΟΣΑ Review'},
          {'id': 'sess-tr-3333', 'title': 'Inceleme raporu'},
          {'id': 'sess-tr-4444', 'title': 'Inceleme raporu'},
          {'id': 'sess-tr-5555', 'title': 'İnceleme'},
          {'id': 'sess-tr-6666', 'title': 'Inceleme'},
          {'id': 'sess-gr-7777', 'title': 'ΟΣ'},
          {'id': 'sess-gr-8888', 'title': 'οσ'},
          {'id': 'sess-gr-9999', 'title': 'ος'},
          {'id': 'sess-gr-aaaa', 'title': 'Review ΟΣ'},
          {'id': 'sess-gr-bbbb', 'title': 'Review ΟΣ'},
          {'id': 'sess-tr-cccc', 'title': 'İnceleme raporu'},
          {'id': 'sess-tr-dddd', 'title': 'İnceleme raporu'},
        ]);
        final resolved = resolveWorkerDisplayGroup(
          [
            (sessionId: 'sess-gr-1111', fallbackName: 'worker-1', roleLabel: 'ΟΣ'),
            (sessionId: 'sess-gr-2222', fallbackName: 'worker-2', roleLabel: null),
            (sessionId: 'sess-tr-3333', fallbackName: 'worker-3', roleLabel: 'İnceleme'),
            (sessionId: 'sess-tr-4444', fallbackName: 'worker-4', roleLabel: null),
            (sessionId: 'sess-tr-5555', fallbackName: 'worker-5', roleLabel: null),
            (sessionId: 'sess-tr-6666', fallbackName: 'worker-6', roleLabel: null),
            (sessionId: 'sess-gr-7777', fallbackName: 'worker-7', roleLabel: null),
            (sessionId: 'sess-gr-8888', fallbackName: 'worker-8', roleLabel: null),
            (sessionId: 'sess-gr-9999', fallbackName: 'worker-9', roleLabel: null),
            (sessionId: 'sess-gr-aaaa', fallbackName: 'worker-10', roleLabel: 'ΟΣ'),
            (sessionId: 'sess-gr-bbbb', fallbackName: 'worker-11', roleLabel: null),
            (sessionId: 'sess-tr-cccc', fallbackName: 'worker-12', roleLabel: 'İnceleme'),
            (sessionId: 'sess-tr-dddd', fallbackName: 'worker-13', roleLabel: null),
          ],
          strings: s,
          catalog: catalog,
        );

        // 'ΟΣΑ Review' + 'ΟΣ' keeps role; neither gets a short ID.
        expect(resolved[0].displayName, 'ΟΣΑ Review');
        expect(resolved[0].disambiguator, isNull);
        expect(resolved[0].visibleRoleLabel, 'ΟΣ');
        expect(resolved[1].displayName, 'ΟΣΑ Review');
        expect(resolved[1].disambiguator, isNull);
        expect(resolved[1].visibleRoleLabel, isNull);

        // 'Inceleme raporu' + 'İnceleme' keeps role; neither gets a short ID.
        expect(resolved[2].displayName, 'Inceleme raporu');
        expect(resolved[2].disambiguator, isNull);
        expect(resolved[2].visibleRoleLabel, 'İnceleme');
        expect(resolved[3].displayName, 'Inceleme raporu');
        expect(resolved[3].disambiguator, isNull);
        expect(resolved[3].visibleRoleLabel, isNull);

        // 'İnceleme' vs 'Inceleme' do NOT collide under JS normalization.
        expect(resolved[4].displayName, 'İnceleme');
        expect(resolved[4].disambiguator, isNull);
        expect(resolved[5].displayName, 'Inceleme');
        expect(resolved[5].disambiguator, isNull);

        // 'ΟΣ' ('ος') collides with 'ος', NOT with 'οσ'.
        expect(resolved[6].displayName, 'ΟΣ · 7777');
        expect(resolved[6].disambiguator, '7777');
        expect(resolved[7].displayName, 'οσ');
        expect(resolved[7].disambiguator, isNull);
        expect(resolved[8].displayName, 'ος · 9999');
        expect(resolved[8].disambiguator, '9999');

        // 'Review ΟΣ' + 'ΟΣ' dedupes to null and collides with no-role 'Review ΟΣ'.
        expect(resolved[9].displayName, 'Review ΟΣ · aaaa');
        expect(resolved[9].visibleRoleLabel, isNull);
        expect(resolved[10].displayName, 'Review ΟΣ · bbbb');
        expect(resolved[10].visibleRoleLabel, isNull);

        // 'İnceleme raporu' + 'İnceleme' dedupes to null and collides with no-role 'İnceleme raporu'.
        expect(resolved[11].displayName, 'İnceleme raporu · cccc');
        expect(resolved[11].visibleRoleLabel, isNull);
        expect(resolved[12].displayName, 'İnceleme raporu · dddd');
        expect(resolved[12].visibleRoleLabel, isNull);
      },
    );
  });

  group('U310 / P30 Worker display name — WorkerReportCard', () {
    late _Host host;
    late _Client client;
    late _Controller controller;

    setUp(() {
      host = _Host();
      client = _Client();
      controller = _Controller();
      when(() => host.access).thenReturn(
        Access.fromJson({
          'status': 'approved',
          'protocolVersion': 2,
          'csrfToken': 'csrf',
          'bootId': 'boot',
          'device': {
            'id': 'phone',
            'name': 'Phone',
            'accessMode': 'full',
            'send': true,
            'approve': true,
            'manage': true,
            'advancedControl': true,
            'settings': true,
          },
        }),
      );
      when(() => host.isSessionExcluded(any())).thenReturn(false);
      when(() => controller.host).thenReturn(host);
      when(() => controller.client).thenReturn(client);
      when(() => controller.items).thenReturn(const []);
      when(() => controller.session).thenReturn(
        SessionSummary.fromJson({
          'id': 'lead-1',
          'agent': 'claude-code',
          'title': '发布主控',
          'workspace_id': 'w1',
        }),
      );
    });

    testWidgets(
      'resolves single report card to conversation title, deduplicates identical role tag, and updates live on rename',
      (tester) async {
        var currentCatalog = _catalog([
          {'id': 'sess-auth-8f2a', 'title': '架构'},
        ]);
        when(() => host.catalog).thenAnswer((_) => currentCatalog);

        final item = _reportItem([
          {
            'kind': 'turn-ended',
            'outcome': 'completed',
            'workerSessionId': 'sess-auth-8f2a',
            'workerName': 'worker-1',
            'workerRoleLabel': '架构',
            'agent': 'codex',
            'reply': '已完成鉴权模块重构。',
          },
        ]);

        await tester.pumpWidget(
          _app(
            SingleChildScrollView(
              child: WorkerReportCard(
                item: item,
                report: item.workerReports!,
                controller: controller,
              ),
            ),
          ),
        );

        expect(find.text('架构'), findsOneWidget);
        expect(find.text('worker-1'), findsNothing);
        // Same conversation title and role label -> role chip suppressed.
        expect(
          find.byKey(const ValueKey('worker-report-role:sess-auth-8f2a')),
          findsNothing,
        );

        // Live rename updates the report card immediately and re-shows role chip
        // once conversation title differs from role label.
        currentCatalog = _catalog([
          {'id': 'sess-auth-8f2a', 'title': '登录鉴权改造'},
        ]);
        host.notifyListeners();
        await tester.pump();

        expect(find.text('登录鉴权改造'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('worker-report-role:sess-auth-8f2a')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'batch report card handles untitled 4-locale, same-name/same-role 4-char suffix, different-role no suffix, duplicate same session no suffix, and quiet fallback without 已删除',
      (tester) async {
        when(() => host.catalog).thenReturn(
          _catalog([
            {'id': 'sess-empty-1111', 'title': ''},
            {'id': 'sess-empty-2222', 'title': '   '},
            {'id': 'sess-rev-3333', 'title': '代码审查'},
            {'id': 'sess-rev-4444', 'title': '代码审查'},
            {'id': 'sess-repeat-5555', 'title': '独立修复'},
          ]),
        );

        final item = _reportItem([
          {
            'kind': 'turn-ended',
            'outcome': 'completed',
            'workerSessionId': 'sess-empty-1111',
            'workerName': 'worker-1',
            'agent': 'codex',
            'reply': '完成 1',
          },
          {
            'kind': 'turn-ended',
            'outcome': 'completed',
            'workerSessionId': 'sess-empty-2222',
            'workerName': 'worker-2',
            'agent': 'codex',
            'reply': '完成 2',
          },
          {
            'kind': 'turn-ended',
            'outcome': 'completed',
            'workerSessionId': 'sess-rev-3333',
            'workerName': 'worker-3',
            'workerRoleLabel': '主审',
            'agent': 'codex',
            'reply': '主审意见',
          },
          {
            'kind': 'turn-ended',
            'outcome': 'completed',
            'workerSessionId': 'sess-rev-4444',
            'workerName': 'worker-4',
            'workerRoleLabel': '复审',
            'agent': 'codex',
            'reply': '复审意见',
          },
          {
            'kind': 'turn-ended',
            'outcome': 'completed',
            'workerSessionId': 'sess-repeat-5555',
            'workerName': 'worker-5',
            'agent': 'codex',
            'reply': '第一条汇报',
          },
          {
            'kind': 'turn-ended',
            'outcome': 'completed',
            'workerSessionId': 'sess-repeat-5555',
            'workerName': 'worker-5',
            'agent': 'codex',
            'reply': '第二条汇报',
          },
          {
            'kind': 'waiting-approval',
            'requiresUser': true,
            'workerSessionId': 'sess-missing-9999',
            'workerName': 'worker-6',
            'agent': 'codex',
            'reply': '等待确认',
          },
        ]);

        await tester.pumpWidget(
          _app(
            SingleChildScrollView(
              child: WorkerReportCard(
                item: item,
                report: item.workerReports!,
                controller: controller,
              ),
            ),
          ),
        );

        // Expand hidden normal rows so all 6 normal rows are rendered.
        await tester.tap(
          find.byKey(const ValueKey('worker-report-batch-toggle')),
        );
        await tester.pump();

        // Two untitled sessions (same empty role) -> disambiguated with last 4 chars.
        expect(
          find.byWidgetPredicate(
            (w) => w is WorkerDisplayNameText && w.info.displayName == '未命名会话 · 1111',
          ),
          findsOneWidget,
        );
        expect(
          find.byWidgetPredicate(
            (w) => w is WorkerDisplayNameText && w.info.displayName == '未命名会话 · 2222',
          ),
          findsOneWidget,
        );
        expect(find.text(' · 1111'), findsOneWidget);
        expect(find.text(' · 2222'), findsOneWidget);
        expect(find.text('worker-1'), findsNothing);
        expect(find.text('worker-2'), findsNothing);

        // Two sessions titled 代码审查 with DIFFERENT roles -> NO 4-char suffix.
        expect(find.text('代码审查'), findsNWidgets(2));
        expect(find.textContaining('3333'), findsNothing);
        expect(find.textContaining('4444'), findsNothing);

        // Same session appearing twice -> NO self-collision suffix.
        expect(find.text('独立修复'), findsNWidgets(2));
        expect(find.textContaining('5555'), findsNothing);

        // Session missing from catalog -> quiet fallback to worker-6, no 已删除.
        expect(find.text('worker-6'), findsOneWidget);
        expect(find.textContaining('已删除'), findsNothing);
        expect(find.textContaining('Deleted'), findsNothing);
      },
    );

    testWidgets(
      'untitled worker shows 4-locale 未命名会话 instead of worker-N and truncates cleanly on narrow phone width',
      (tester) async {
        tester.view.physicalSize = const Size(320, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final untitledCases = <(Locale, String)>[
          (const Locale('zh'), '未命名会话'),
          (const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'), '未命名對話'),
          (const Locale('ja'), '無題の会話'),
          (const Locale('en'), 'Untitled session'),
        ];
        when(() => host.catalog).thenReturn(
          _catalog([
            {'id': 'sess-blank-4242', 'title': ''},
            {
              'id': 'sess-long-9001',
              'title': '这是一条非常非常长的对话标题用于在窄屏手机上验证单行截断且不挤乱右侧职责标签与状态胶囊',
            },
          ]),
        );

        final blankItem = _reportItem([
          {
            'kind': 'turn-ended',
            'outcome': 'completed',
            'workerSessionId': 'sess-blank-4242',
            'workerName': 'worker-9',
            'agent': 'codex',
            'reply': 'ok',
          },
        ]);
        for (final (locale, expected) in untitledCases) {
          await tester.pumpWidget(
            _app(
              SingleChildScrollView(
                child: WorkerReportCard(
                  item: blankItem,
                  report: blankItem.workerReports!,
                  controller: controller,
                ),
              ),
              locale: locale,
            ),
          );
          expect(find.text(expected), findsOneWidget, reason: '$locale');
          expect(find.text('worker-9'), findsNothing, reason: '$locale');
          expect(tester.takeException(), isNull, reason: '$locale');
        }

        final longBatch = _reportItem([
          {
            'kind': 'turn-ended',
            'outcome': 'completed',
            'workerSessionId': 'sess-long-9001',
            'workerName': 'worker-1',
            'workerRoleLabel': '前端工程师',
            'agent': 'codex',
            'reply': '已完成窄屏布局检查。',
          },
          {
            'kind': 'waiting-approval',
            'requiresUser': true,
            'workerSessionId': 'sess-long-9001',
            'workerName': 'worker-1',
            'workerRoleLabel': '前端工程师',
            'agent': 'codex',
            'waitingItems': [
              {'kind': 'command', 'summary': 'flutter test'},
            ],
          },
        ]);
        await tester.pumpWidget(
          _app(
            SingleChildScrollView(
              child: WorkerReportCard(
                item: longBatch,
                report: longBatch.workerReports!,
                controller: controller,
              ),
            ),
          ),
        );
        expect(tester.takeException(), isNull);
        expect(find.textContaining('这是一条非常非常长的对话标题'), findsNWidgets(2));
        expect(find.text('前端工程师'), findsNWidgets(2));
      },
    );
  });

  group('U310 / P30 Worker display name — ProjectAgentScreen & reviews', () {
    late _Host host;
    late _Client client;
    late _Controller controller;

    setUp(() {
      host = _Host();
      client = _Client();
      controller = _Controller();
      when(() => host.current).thenReturn(
        const SavedHost(
          address: 'https://synthetic.example.test',
          name: 'Mac',
        ),
      );
      when(() => client.connection).thenReturn(
        HostConnection.https(Uri.parse('https://synthetic.example.test')),
      );
      when(() => host.access).thenReturn(
        Access.fromJson({
          'status': 'approved',
          'protocolVersion': 2,
          'csrfToken': 'csrf',
          'bootId': 'boot',
          'device': {
            'id': 'phone',
            'name': 'Phone',
            'accessMode': 'full',
            'send': true,
            'approve': true,
            'manage': true,
            'advancedControl': true,
            'settings': true,
          },
        }),
      );
      when(() => host.isSessionExcluded(any())).thenReturn(false);
      when(() => controller.host).thenReturn(host);
      when(() => controller.client).thenReturn(client);
      when(() => controller.items).thenReturn(const []);
      when(() => controller.session).thenReturn(
        SessionSummary.fromJson({
          'id': 'lead-1',
          'agent': 'claude-code',
          'title': '主控发布',
          'workspace_id': 'w1',
        }),
      );
    });

    testWidgets(
      'uses conversation display names across member rows, remove confirm, role editor title, role change log, and review participants',
      (tester) async {
        tester.view.physicalSize = const Size(430, 1200);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        when(() => host.catalog).thenReturn(
          _catalog([
            {'id': 'lead-1', 'agent': 'claude-code', 'title': '主控发布'},
            {'id': 'w-auth-a1b2', 'title': '登录鉴权改造'},
            {'id': 'w-dup-c3d4', 'title': ''},
            {'id': 'w-dup-e5f6', 'title': ''},
            {'id': 'w-same-role-7777', 'title': '架构'},
            {'id': 'w-removed-8888', 'title': '历史已移出对话'},
          ]),
        );

        when(() => client.projectAgent('lead-1')).thenAnswer(
          (_) async => ProjectAgentStatus.fromJson({
            'capable': true,
            'lead': {
              'sessionId': 'lead-1',
              'paused': false,
              'scope': {
                'workspaceIds': ['w1'],
                'policies': ['workspace-write-on-request'],
                'maxLanes': 4,
                'maxAutoTurns': 25,
                'approvals': ['command'],
                'answers': false,
              },
              'pendingReports': 0,
              'workers': [
                {
                  'name': 'worker-1',
                  'sessionId': 'w-auth-a1b2',
                  'status': 'running',
                  'title': '最近任务：修复 JWT',
                  'lastReportAt': null,
                  'role': {
                    'label': '后端',
                    'description': '负责后端接口',
                    'updatedBy': 'user',
                    'updatedAt': '2026-12-08T01:00:00Z',
                  },
                },
                {
                  'name': 'worker-2',
                  'sessionId': 'w-dup-c3d4',
                  'status': 'idle',
                  'title': null,
                  'lastReportAt': null,
                },
                {
                  'name': 'worker-3',
                  'sessionId': 'w-dup-e5f6',
                  'status': 'idle',
                  'title': null,
                  'lastReportAt': null,
                },
                {
                  'name': 'worker-4',
                  'sessionId': 'w-same-role-7777',
                  'status': 'idle',
                  'title': null,
                  'lastReportAt': null,
                  'role': {
                    'label': '架构',
                    'description': '系统架构',
                    'updatedBy': 'user',
                    'updatedAt': '2026-12-08T01:00:00Z',
                  },
                },
                {
                  'name': 'worker-5',
                  'sessionId': 'w-missing-0000',
                  'status': 'idle',
                  'title': null,
                  'lastReportAt': null,
                },
              ],
              'reviews': [
                {
                  'exchange': 'rev-1',
                  'subject': '审查鉴权改动',
                  'author': 'worker-1',
                  'reviewer': 'worker-2',
                  'authorSessionId': 'w-auth-a1b2',
                  'reviewerSessionId': 'w-dup-c3d4',
                  'round': 1,
                  'maxRounds': 3,
                  'waitingFor': 'worker-2',
                  'status': 'reviewing',
                  'createdAt': '2026-12-08T01:05:00Z',
                },
                {
                  // Legacy host review omitting participant sessionIds ->
                  // reverse-lookup via lead.workers by name.
                  'exchange': 'rev-legacy',
                  'subject': '旧宿主闭环',
                  'author': 'worker-4',
                  'reviewer': 'worker-5',
                  'round': 1,
                  'maxRounds': 2,
                  'waitingFor': 'worker-5',
                  'status': 'reviewing',
                  'createdAt': '2026-12-08T01:06:00Z',
                },
              ],
              'roleChanges': [
                {
                  'workerSessionId': 'w-auth-a1b2',
                  'roleLabel': '后端',
                  'updatedBy': 'user',
                  'updatedAt': '2026-12-08T01:00:00Z',
                },
                {
                  'workerSessionId': 'w-removed-8888',
                  'roleLabel': null,
                  'updatedBy': 'project-agent',
                  'updatedAt': '2026-12-08T01:01:00Z',
                },
                {
                  'workerSessionId': 'w-missing-0000',
                  'roleLabel': '测试',
                  'updatedBy': 'user',
                  'updatedAt': '2026-12-08T01:02:00Z',
                },
              ],
            },
          }),
        );

        await tester.pumpWidget(_app(ProjectAgentScreen(controller: controller)));
        await tester.pumpAndSettle();

        // 1. Member primary titles + kept secondary task title + role dedupe + disambiguation + quiet fallback.
        expect(find.text('登录鉴权改造'), findsWidgets);
        expect(find.text('最近任务：修复 JWT'), findsOneWidget);
        expect(
          find.byWidgetPredicate(
            (w) => w is WorkerDisplayNameText && w.info.displayName == '未命名会话 · c3d4',
          ),
          findsWidgets,
        );
        expect(
          find.byWidgetPredicate(
            (w) => w is WorkerDisplayNameText && w.info.displayName == '未命名会话 · e5f6',
          ),
          findsOneWidget,
        );
        expect(find.text(' · c3d4'), findsWidgets);
        expect(find.text(' · e5f6'), findsOneWidget);
        expect(find.text('架构'), findsWidgets);
        // Same name & role label ('架构') -> worker role badge hidden.
        expect(
          find.byKey(const ValueKey('worker-role-badge-w-same-role-7777')),
          findsNothing,
        );
        // Distinct name ('登录鉴权改造') & role label ('后端') -> badge kept.
        expect(
          find.byKey(const ValueKey('worker-role-badge-w-auth-a1b2')),
          findsOneWidget,
        );
        // Missing from catalog -> quiet fallback to worker-5, no 已删除.
        expect(find.text('worker-5'), findsWidgets);
        expect(find.textContaining('已删除'), findsNothing);
        // Slot names for catalog-present workers must not leak into UI.
        expect(find.text('worker-1'), findsNothing);
        expect(find.text('worker-2'), findsNothing);
        expect(find.text('worker-3'), findsNothing);
        expect(find.text('worker-4'), findsNothing);

        // 2. Role change log uses conversation display names (active, removed-still-in-catalog, and missing fallback).
        expect(find.text('你将 登录鉴权改造 的职责设为「后端」'), findsOneWidget);
        expect(find.text('项目 Agent 清除了 历史已移出对话 的职责'), findsOneWidget);
        expect(find.text('你将 worker-5 的职责设为「测试」'), findsOneWidget);

        // 3. Remove confirmation dialog uses conversation display name.
        await tester.tap(find.byKey(const ValueKey('worker-actions-w-auth-a1b2')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('移出'));
        await tester.pumpAndSettle();
        expect(
          find.textContaining('移出 登录鉴权改造？'),
          findsOneWidget,
        );
        await tester.tap(find.text('取消'));
        await tester.pumpAndSettle();

        // 4. Role editor title uses conversation display name.
        final editButton = find.byKey(
          const ValueKey('worker-role-edit-w-dup-c3d4'),
        );
        await tester.ensureVisible(editButton);
        await tester.tap(editButton);
        await tester.pumpAndSettle();
        expect(find.text('未命名会话 · c3d4 · 职责'), findsOneWidget);
      },
    );

    testWidgets(
      'ProjectAgentScreen updates member title, role change log, and review participant live on catalog rename',
      (tester) async {
        tester.view.physicalSize = const Size(430, 1200);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        var currentCatalog = _catalog([
          {'id': 'lead-1', 'agent': 'claude-code', 'title': '主控发布'},
          {'id': 'w-live-1111', 'title': '旧鉴权对话'},
          {'id': 'w-live-2222', 'title': '审查对话'},
        ]);
        when(() => host.catalog).thenAnswer((_) => currentCatalog);
        when(() => client.projectAgent('lead-1')).thenAnswer(
          (_) async => ProjectAgentStatus.fromJson({
            'capable': true,
            'lead': {
              'sessionId': 'lead-1',
              'paused': false,
              'scope': {
                'workspaceIds': ['w1'],
                'policies': ['workspace-write-on-request'],
                'maxLanes': 4,
                'maxAutoTurns': 25,
                'approvals': <String>[],
                'answers': false,
              },
              'pendingReports': 0,
              'workers': [
                {
                  'name': 'worker-1',
                  'sessionId': 'w-live-1111',
                  'status': 'idle',
                  'title': null,
                  'lastReportAt': null,
                },
                {
                  'name': 'worker-2',
                  'sessionId': 'w-live-2222',
                  'status': 'idle',
                  'title': null,
                  'lastReportAt': null,
                },
              ],
              'reviews': [
                {
                  'exchange': 'rev-live',
                  'subject': '实时改名审查',
                  'author': 'worker-1',
                  'reviewer': 'worker-2',
                  'authorSessionId': 'w-live-1111',
                  'reviewerSessionId': 'w-live-2222',
                  'round': 1,
                  'maxRounds': 3,
                  'waitingFor': 'worker-2',
                  'status': 'reviewing',
                  'createdAt': '2026-12-08T01:05:00Z',
                },
              ],
              'roleChanges': [
                {
                  'workerSessionId': 'w-live-1111',
                  'roleLabel': '后端',
                  'updatedBy': 'user',
                  'updatedAt': '2026-12-08T01:00:00Z',
                },
              ],
            },
          }),
        );

        await tester.pumpWidget(_app(ProjectAgentScreen(controller: controller)));
        await tester.pumpAndSettle();

        expect(find.text('旧鉴权对话'), findsNWidgets(2));
        expect(find.text('你将 旧鉴权对话 的职责设为「后端」'), findsOneWidget);

        currentCatalog = _catalog([
          {'id': 'lead-1', 'agent': 'claude-code', 'title': '主控发布'},
          {'id': 'w-live-1111', 'title': '新 OAuth 改造'},
          {'id': 'w-live-2222', 'title': '审查对话'},
        ]);
        host.notifyListeners();
        await tester.pump();

        expect(find.text('旧鉴权对话'), findsNothing);
        expect(find.text('新 OAuth 改造'), findsNWidgets(2));
        expect(find.text('你将 新 OAuth 改造 的职责设为「后端」'), findsOneWidget);
      },
    );

    test('ProjectAgentReviewProjection resolves participants with and without explicit session IDs', () {
      final s = lookupAppLocalizations(const Locale('en'));
      final catalog = _catalog([
        {'id': 's-author-1111', 'title': 'Auth Refactor'},
        {'id': 's-review-2222', 'title': ''},
      ]);
      final lead = ProjectAgent.fromJson({
        'sessionId': 'lead-1',
        'workers': [
          {'name': 'worker-1', 'sessionId': 's-author-1111', 'status': 'idle'},
          {'name': 'worker-2', 'sessionId': 's-review-2222', 'status': 'idle'},
        ],
        'reviews': [
          {
            'exchange': 'ex-1',
            'subject': 'Review PR',
            'author': 'worker-1',
            'reviewer': 'worker-2',
            'round': 1,
            'maxRounds': 3,
            'waitingFor': 'worker-2',
            'status': 'reviewing',
            'createdAt': '2026-12-08T01:00:00Z',
          },
        ],
      });
      final projection = ProjectAgentReviewProjection(
        lead,
        strings: s,
        catalog: catalog,
      );
      expect(projection.rows, hasLength(1));
      expect(projection.rows.single.authorDisplayName, 'Auth Refactor');
      expect(projection.rows.single.reviewerDisplayName, 'Untitled session');
    });

    testWidgets(
      'visibility filter: disabling provider before next catalog GET quietly falls back to worker-N on WorkerReportCard and ProjectAgentScreen',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        tester.view.physicalSize = const Size(430, 1200);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final initialCatalog = _catalog([
          {'id': 'lead-1', 'agent': 'claude-code', 'title': '主控发布'},
          {'id': 'w-codex-1111', 'agent': 'codex', 'title': '登录鉴权改造'},
          {
            'id': 'w-aux-2222',
            'agent': 'codex',
            'title': '隐藏辅助会话标题',
            'origin': 'auxiliary',
          },
        ]);
        late _CatalogFakeClient fakeClient;
        final realHost = HostRepository(
          MemorySecrets(),
          clientFactory: (conn, _, _) {
            fakeClient = _CatalogFakeClient(
              conn,
              catalogResponse: initialCatalog,
              leadResponse: ProjectAgentStatus.fromJson({
                'capable': true,
                'lead': {
                  'sessionId': 'lead-1',
                  'paused': false,
                  'scope': {
                    'workspaceIds': ['w1'],
                    'policies': ['workspace-write-on-request'],
                    'maxLanes': 4,
                    'maxAutoTurns': 25,
                    'approvals': <String>[],
                    'answers': false,
                  },
                  'pendingReports': 0,
                  'workers': [
                    {
                      'name': 'worker-1',
                      'sessionId': 'w-codex-1111',
                      'status': 'idle',
                      'title': null,
                      'lastReportAt': null,
                    },
                    {
                      'name': 'worker-2',
                      'sessionId': 'w-aux-2222',
                      'status': 'idle',
                      'title': null,
                      'lastReportAt': null,
                    },
                  ],
                  'reviews': [
                    {
                      'exchange': 'rev-vis',
                      'subject': '权限收紧审查',
                      'author': 'worker-1',
                      'reviewer': 'worker-2',
                      'authorSessionId': 'w-codex-1111',
                      'reviewerSessionId': 'w-aux-2222',
                      'round': 1,
                      'maxRounds': 3,
                      'waitingFor': 'worker-1',
                      'status': 'reviewing',
                      'createdAt': '2026-12-08T01:05:00Z',
                    },
                  ],
                  'roleChanges': [
                    {
                      'workerSessionId': 'w-codex-1111',
                      'roleLabel': '后端',
                      'updatedBy': 'user',
                      'updatedAt': '2026-12-08T01:00:00Z',
                    },
                  ],
                },
              }),
            );
            return fakeClient;
          },
        );
        addTearDown(realHost.dispose);
        await realHost.connect('https://vis.example.test', name: 'Mac');
        expect(realHost.catalog?.sessions, hasLength(3));

        final realController = _Controller();
        when(() => realController.host).thenReturn(realHost);
        when(() => realController.client).thenReturn(fakeClient);
        when(() => realController.items).thenReturn(const []);
        when(() => realController.session).thenReturn(
          SessionSummary.fromJson({
            'id': 'lead-1',
            'agent': 'claude-code',
            'title': '主控发布',
            'workspace_id': 'w1',
          }),
        );

        final reportItem = _reportItem([
          {
            'kind': 'turn-ended',
            'outcome': 'completed',
            'workerSessionId': 'w-codex-1111',
            'workerName': 'worker-1',
            'agent': 'codex',
            'reply': '已完成鉴权检查。',
          },
          {
            'kind': 'turn-ended',
            'outcome': 'completed',
            'workerSessionId': 'w-aux-2222',
            'workerName': 'worker-2',
            'agent': 'codex',
            'reply': '辅助会话完成。',
          },
        ]);

        await tester.pumpWidget(
          _app(
            Column(
              children: [
                WorkerReportCard(
                  item: reportItem,
                  report: reportItem.workerReports!,
                  controller: realController,
                ),
                Expanded(child: ProjectAgentScreen(controller: realController)),
              ],
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Visible session shows title; auxiliary session already quietly falls back.
        expect(find.text('登录鉴权改造'), findsWidgets);
        expect(find.text('隐藏辅助会话标题'), findsNothing);
        expect(find.text('worker-2'), findsWidgets);

        // Provider 'codex' is disabled via access update BEFORE any new catalog GET.
        final accessCaps =
            AgentKibRemoteContract.remoteCapabilities['access']
                as Map<String, String>;
        fakeClient.identity = Access.fromJson({
          ...approvedAccess().json,
          accessCaps['disabledSessionProviders']!: {
            'codex':
                AgentKibRemoteContract.remoteErrorCodes['sessionUnavailable']!,
          },
        });
        realHost.synchronizeAccess();
        await tester.pump();

        expect(realHost.isSessionExcluded('w-codex-1111'), isTrue);
        // Old catalog is still held in memory, yet both report card & ProjectAgentScreen
        // MUST immediately hide the disabled session's title and quietly fall back to worker-1.
        expect(realHost.catalog?.sessions, hasLength(3));
        expect(find.text('登录鉴权改造'), findsNothing);
        expect(find.text('worker-1'), findsWidgets);
        expect(find.text('你将 worker-1 的职责设为「后端」'), findsOneWidget);
        expect(find.textContaining('已删除'), findsNothing);
        // Open-worker action is also hidden once the session is excluded.
        expect(find.text('打开 Worker'), findsNothing);

        // Excluding the Lead session before catalog refresh also falls back
        // delegationMark cleanly from '主控发布' to '项目 Agent'.
        final workerRole = SessionOrchestration.fromJson({
          'role': 'worker',
          'leadId': 'lead-1',
          'name': 'worker-1',
        });
        final zh = lookupAppLocalizations(const Locale('zh'));
        expect(
          delegationMark(
            workerRole,
            zh,
            catalog: realHost.catalog,
            host: realHost,
          )?.text,
          'Worker · 委派自 主控发布',
        );
        realHost.dropDeletedSession('lead-1');
        expect(
          delegationMark(
            workerRole,
            zh,
            catalog: realHost.catalog,
            host: realHost,
          )?.text,
          'Worker · 委派自 项目 Agent',
        );
      },
    );

    testWidgets(
      'separate single-part WorkerReportCards disambiguate same-team same-name same-role workers across transcript and catalog',
      (tester) async {
        when(() => host.catalog).thenReturn(
          _catalog([
            {'id': 'lead-1', 'agent': 'claude-code', 'title': '主控发布'},
            {
              'id': 'w-sep-1a2b',
              'title': '代码审查',
              'orchestration': {'role': 'worker', 'leadId': 'lead-1', 'name': 'worker-1'},
            },
            {
              'id': 'w-sep-3c4d',
              'title': '代码审查',
              'orchestration': {'role': 'worker', 'leadId': 'lead-1', 'name': 'worker-2'},
            },
            {
              'id': 'w-cat-5e6f',
              'title': '接口联调',
              'orchestration': {'role': 'worker', 'leadId': 'lead-1', 'name': 'worker-3'},
            },
            {
              'id': 'w-cat-7a8b',
              'title': '接口联调',
              'orchestration': {'role': 'worker', 'leadId': 'lead-1', 'name': 'worker-4'},
            },
            {
              'id': 'w-diff-9001',
              'title': '专项核验',
              'orchestration': {'role': 'worker', 'leadId': 'lead-1', 'name': 'worker-5'},
            },
            {
              'id': 'w-diff-9002',
              'title': '专项核验',
              'orchestration': {'role': 'worker', 'leadId': 'lead-1', 'name': 'worker-6'},
            },
          ]),
        );

        final itemA = ConversationItem.fromJson({
          ..._reportItem([
            {
              'kind': 'turn-ended',
              'outcome': 'completed',
              'workerSessionId': 'w-sep-1a2b',
              'workerName': 'worker-1',
              'workerRoleLabel': '主审',
              'agent': 'codex',
              'reply': '单卡 1',
            },
          ]).json,
          'id': 'item-sep-a',
        });
        final itemB = ConversationItem.fromJson({
          ..._reportItem([
            {
              'kind': 'turn-ended',
              'outcome': 'completed',
              'workerSessionId': 'w-sep-3c4d',
              'workerName': 'worker-2',
              'workerRoleLabel': '主审',
              'agent': 'codex',
              'reply': '单卡 2',
            },
          ]).json,
          'id': 'item-sep-b',
        });
        // w-cat-5e6f has a same-name teammate w-cat-7a8b in catalog who has NOT
        // reported yet and panel data is NOT loaded -> role unknown, must NOT collide.
        final itemCat = ConversationItem.fromJson({
          ..._reportItem([
            {
              'kind': 'turn-ended',
              'outcome': 'completed',
              'workerSessionId': 'w-cat-5e6f',
              'workerName': 'worker-3',
              'agent': 'codex',
              'reply': '单卡 3',
            },
          ]).json,
          'id': 'item-cat-a',
        });
        // Same title but DIFFERENT roles across separate single-part cards -> NO suffix.
        final itemDiffA = ConversationItem.fromJson({
          ..._reportItem([
            {
              'kind': 'turn-ended',
              'outcome': 'completed',
              'workerSessionId': 'w-diff-9001',
              'workerName': 'worker-5',
              'workerRoleLabel': '主审',
              'agent': 'codex',
              'reply': '不同职责 1',
            },
          ]).json,
          'id': 'item-diff-a',
        });
        final itemDiffB = ConversationItem.fromJson({
          ..._reportItem([
            {
              'kind': 'turn-ended',
              'outcome': 'completed',
              'workerSessionId': 'w-diff-9002',
              'workerName': 'worker-6',
              'workerRoleLabel': '复审',
              'agent': 'codex',
              'reply': '不同职责 2',
            },
          ]).json,
          'id': 'item-diff-b',
        });

        when(() => controller.items).thenReturn([
          itemA,
          itemB,
          itemCat,
          itemDiffA,
          itemDiffB,
        ]);

        await tester.pumpWidget(
          _app(
            SingleChildScrollView(
              child: Column(
                children: [
                  WorkerReportCard(
                    item: itemA,
                    report: itemA.workerReports!,
                    controller: controller,
                  ),
                  WorkerReportCard(
                    item: itemB,
                    report: itemB.workerReports!,
                    controller: controller,
                  ),
                  WorkerReportCard(
                    item: itemCat,
                    report: itemCat.workerReports!,
                    controller: controller,
                  ),
                  WorkerReportCard(
                    item: itemDiffA,
                    report: itemDiffA.workerReports!,
                    controller: controller,
                  ),
                  WorkerReportCard(
                    item: itemDiffB,
                    report: itemDiffB.workerReports!,
                    controller: controller,
                  ),
                ],
              ),
            ),
          ),
        );

        expect(find.bySemanticsLabel('代码审查 · 1a2b'), findsOneWidget);
        expect(find.bySemanticsLabel('代码审查 · 3c4d'), findsOneWidget);
        expect(find.text(' · 1a2b'), findsOneWidget);
        expect(find.text(' · 3c4d'), findsOneWidget);
        // Without panel data or a report from w-cat-7a8b, its role is unknown so
        // w-cat-5e6f must NOT get a spurious suffix.
        expect(find.text('接口联调'), findsOneWidget);
        expect(find.text(' · 5e6f'), findsNothing);
        // Different visible roles across separate cards keep no suffix.
        expect(find.text(' · 9001'), findsNothing);
        expect(find.text(' · 9002'), findsNothing);

        // Once panel data confirms w-cat-7a8b also has no role, w-cat-5e6f DOES
        // disambiguate with its canonical tail.
        await tester.pumpWidget(
          _app(
            SingleChildScrollView(
              child: WorkerReportCard(
                item: itemCat,
                report: itemCat.workerReports!,
                controller: controller,
                teamMembers: const [
                  (sessionId: 'w-cat-5e6f', fallbackName: 'worker-3', roleLabel: null),
                  (sessionId: 'w-cat-7a8b', fallbackName: 'worker-4', roleLabel: null),
                ],
              ),
            ),
          ),
        );
        expect(find.bySemanticsLabel('接口联调 · 5e6f'), findsOneWidget);
        expect(find.text(' · 5e6f'), findsOneWidget);
      },
    );

    testWidgets(
      'ProjectAgentReviews uses visible roles to distinguish same-name different-role participants without suffixes, and adds suffixes only when role also matches',
      (tester) async {
        final s = lookupAppLocalizations(const Locale('zh'));
        final catalog = _catalog([
          {'id': 'w-rev-a111', 'title': '代码审查'},
          {'id': 'w-rev-b222', 'title': '代码审查'},
        ]);
        final differentRolesLead = ProjectAgent.fromJson({
          'sessionId': 'lead-1',
          'workers': [
            {
              'name': 'worker-1',
              'sessionId': 'w-rev-a111',
              'status': 'idle',
              'role': {
                'label': '主审',
                'description': '主审',
                'updatedBy': 'user',
                'updatedAt': '2026-12-08T01:00:00Z',
              },
            },
            {
              'name': 'worker-2',
              'sessionId': 'w-rev-b222',
              'status': 'idle',
              'role': {
                'label': '复审',
                'description': '复审',
                'updatedBy': 'user',
                'updatedAt': '2026-12-08T01:00:00Z',
              },
            },
          ],
          'reviews': [
            {
              'exchange': 'ex-same-name-diff-role',
              'subject': '审查同名不同职责',
              'author': 'worker-1',
              'reviewer': 'worker-2',
              'authorSessionId': 'w-rev-a111',
              'reviewerSessionId': 'w-rev-b222',
              'round': 1,
              'maxRounds': 3,
              'waitingFor': 'worker-2',
              'status': 'reviewing',
              'createdAt': '2026-12-08T01:00:00Z',
            },
          ],
        });

        final memberDisplay = resolveProjectAgentWorkerDisplayMap(
          differentRolesLead,
          strings: s,
          catalog: catalog,
        );
        expect(memberDisplay['w-rev-a111']!.displayName, '代码审查');
        expect(memberDisplay['w-rev-b222']!.displayName, '代码审查');

        // Different roles -> distinguished by visible roles ('主审' vs '复审'), NO short IDs.
        final diffProjection = ProjectAgentReviewProjection(
          differentRolesLead,
          strings: s,
          catalog: catalog,
          workerDisplay: memberDisplay,
        );
        expect(diffProjection.rows.single.authorDisplayName, '代码审查');
        expect(diffProjection.rows.single.reviewerDisplayName, '代码审查');

        await tester.pumpWidget(
          _app(ProjectAgentReviews(rows: diffProjection.rows, open: (_) {})),
        );
        expect(find.text('主审'), findsOneWidget);
        expect(find.text('复审'), findsOneWidget);
        expect(find.text(' · a111'), findsNothing);
        expect(find.text(' · b222'), findsNothing);
        expect(find.bySemanticsLabel('代码审查\n主审'), findsOneWidget);
        expect(find.bySemanticsLabel('代码审查\n复审'), findsOneWidget);

        // Same name AND same role -> MUST add canonical 4-char suffixes while keeping role visible.
        final sameRoleLead = ProjectAgent.fromJson({
          'sessionId': 'lead-1',
          'workers': [
            {
              'name': 'worker-1',
              'sessionId': 'w-rev-a111',
              'status': 'idle',
              'role': {
                'label': '主审',
                'description': '主审',
                'updatedBy': 'user',
                'updatedAt': '2026-12-08T01:00:00Z',
              },
            },
            {
              'name': 'worker-2',
              'sessionId': 'w-rev-b222',
              'status': 'idle',
              'role': {
                'label': '主审',
                'description': '主审',
                'updatedBy': 'user',
                'updatedAt': '2026-12-08T01:00:00Z',
              },
            },
          ],
          'reviews': [
            {
              'exchange': 'ex-same-name-same-role',
              'subject': '审查同名同职责',
              'author': 'worker-1',
              'reviewer': 'worker-2',
              'authorSessionId': 'w-rev-a111',
              'reviewerSessionId': 'w-rev-b222',
              'round': 1,
              'maxRounds': 3,
              'waitingFor': 'worker-2',
              'status': 'reviewing',
              'createdAt': '2026-12-08T01:00:00Z',
            },
          ],
        });
        final sameRoleProjection = ProjectAgentReviewProjection(
          sameRoleLead,
          strings: s,
          catalog: catalog,
        );
        expect(sameRoleProjection.rows.single.authorDisplayName, '代码审查 · a111');
        expect(sameRoleProjection.rows.single.reviewerDisplayName, '代码审查 · b222');

        await tester.pumpWidget(
          _app(ProjectAgentReviews(rows: sameRoleProjection.rows, open: (_) {})),
        );
        expect(find.text(' · a111'), findsOneWidget);
        expect(find.text(' · b222'), findsOneWidget);
        expect(find.bySemanticsLabel('代码审查 · a111\n主审'), findsOneWidget);
        expect(find.bySemanticsLabel('代码审查 · b222\n主审'), findsOneWidget);
        expect(find.text('主审'), findsNWidgets(2));

        // On a narrow 320px screen with long identical names:
        // (1) Different roles keep both visible roles without suffixes or overflow;
        // (2) Same role keeps both 4-char suffixes visible without overflow.
        tester.view.physicalSize = const Size(320, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final longCatalog = _catalog([
          {'id': 'w-rev-a111', 'title': '非常长的跨端架构代码审查主对话标题'},
          {'id': 'w-rev-b222', 'title': '非常长的跨端架构代码审查主对话标题'},
        ]);
        final narrowDiff = ProjectAgentReviewProjection(
          differentRolesLead,
          strings: s,
          catalog: longCatalog,
        );
        await tester.pumpWidget(
          _app(ProjectAgentReviews(rows: narrowDiff.rows, open: (_) {})),
        );
        expect(tester.takeException(), isNull);
        expect(find.text('主审'), findsOneWidget);
        expect(find.text('复审'), findsOneWidget);
        expect(find.text(' · a111'), findsNothing);
        expect(find.text(' · b222'), findsNothing);

        final narrowSame = ProjectAgentReviewProjection(
          sameRoleLead,
          strings: s,
          catalog: longCatalog,
        );
        await tester.pumpWidget(
          _app(ProjectAgentReviews(rows: narrowSame.rows, open: (_) {})),
        );
        expect(tester.takeException(), isNull);
        expect(
          tester
              .renderObject<RenderParagraph>(find.text(' · a111'))
              .didExceedMaxLines,
          isFalse,
        );
        expect(
          tester
              .renderObject<RenderParagraph>(find.text(' · b222'))
              .didExceedMaxLines,
          isFalse,
        );
      },
    );

    testWidgets(
      'WorkerDisplayNameText reserves independent width for 4-char suffix on narrow widths while ellipsizing base title',
      (tester) async {
        const longTitle = '这是一条非常非常长的对话标题用于在窄屏上验证短尾号不会被一起截断';
        const infoA = (
          displayName: '$longTitle · 1a2b',
          baseName: longTitle,
          disambiguator: '1a2b',
          visibleRoleLabel: null,
        );
        const infoB = (
          displayName: '$longTitle · 3c4d',
          baseName: longTitle,
          disambiguator: '3c4d',
          visibleRoleLabel: null,
        );

        await tester.pumpWidget(
          _app(
            const SizedBox(
              width: 140,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  WorkerDisplayNameText(
                    info: infoA,
                    style: TextStyle(fontSize: 15, fontWeight: FontWeight.w500),
                  ),
                  SizedBox(height: 8),
                  WorkerDisplayNameText(
                    info: infoB,
                    style: TextStyle(fontSize: 15, fontWeight: FontWeight.w500),
                  ),
                ],
              ),
            ),
          ),
        );

        expect(tester.takeException(), isNull);
        final suffixAFinder = find.text(' · 1a2b');
        final suffixBFinder = find.text(' · 3c4d');
        expect(suffixAFinder, findsOneWidget);
        expect(suffixBFinder, findsOneWidget);

        final suffixARender = tester.renderObject<RenderParagraph>(suffixAFinder);
        final suffixBRender = tester.renderObject<RenderParagraph>(suffixBFinder);
        expect(suffixARender.didExceedMaxLines, isFalse);
        expect(suffixBRender.didExceedMaxLines, isFalse);
        expect(tester.getRect(suffixAFinder).right, lessThanOrEqualTo(140.5));
        expect(tester.getRect(suffixBFinder).right, lessThanOrEqualTo(140.5));
        expect(find.bySemanticsLabel('$longTitle · 1a2b'), findsOneWidget);
        expect(find.bySemanticsLabel('$longTitle · 3c4d'), findsOneWidget);
      },
    );

    testWidgets(
      '§5.1 legacy alias lookup: matches singular/plural aliases, ignores readable filter, rejects canonical-ID or multi-owner aliases, canonicalizes leadId, and uses canonical tail',
      (tester) async {
        tester.view.physicalSize = const Size(430, 1200);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        var currentCatalog = _catalog([
          {
            'id': 'lead-canon-0001',
            'agent': 'claude-code',
            'title': '发布主控',
            'indexedSessionId': 'lead-legacy-alias',
          },
          {
            // Singular indexedSessionId (Claude) + metadata-only (readable == false).
            'id': 'canon-claude-a1b2',
            'agent': 'claude-code',
            'availability': 'metadata-only',
            'title': '代码审查',
            'indexedSessionId': 'legacy-claude-1111',
            'orchestration': {
              'role': 'worker',
              'leadId': 'lead-legacy-alias',
              'name': 'worker-1',
            },
          },
          {
            // Plural indexedSessionIds (Codex).
            'id': 'canon-codex-c3d4',
            'agent': 'codex',
            'title': '代码审查',
            'indexedSessionIds': ['legacy-codex-2222', 'shared-ambig-alias'],
            'orchestration': {
              'role': 'worker',
              'leadId': 'lead-canon-0001',
              'name': 'worker-2',
            },
          },
          {
            // Claims 'shared-ambig-alias' too (multi-owner -> invalid) and
            // claims 'canon-owner-7777' which is another row's canonical id (-> invalid).
            'id': 'canon-claimer-5555',
            'agent': 'codex',
            'title': '误认领会话',
            'indexedSessionIds': ['shared-ambig-alias', 'canon-owner-7777'],
          },
          {
            'id': 'canon-owner-7777',
            'agent': 'codex',
            'title': '规范 ID 真身',
          },
        ]);
        when(() => host.catalog).thenAnswer((_) => currentCatalog);
        when(() => controller.session).thenReturn(
          SessionSummary.fromJson({
            'id': 'lead-canon-0001',
            'agent': 'claude-code',
            'title': '发布主控',
            'workspace_id': 'w1',
          }),
        );

        // 1. Delegation mark resolves legacy leadId alias to canonical lead title.
        final s = lookupAppLocalizations(const Locale('zh'));
        final workerRole = SessionOrchestration.fromJson({
          'role': 'worker',
          'leadId': 'lead-legacy-alias',
          'name': 'worker-1',
        });
        expect(
          delegationMark(workerRole, s, catalog: currentCatalog, host: host)?.text,
          'Worker · 委派自 发布主控',
        );

        // 2. Old legacy-ID single card & new canonical-ID single card for the
        // SAME colliding session both show canonical tail 'a1b2', NOT '1111';
        // metadata-only session still shows title and open-session button;
        // multi-owner alias quietly falls back to worker-9;
        // alias matching another row's canonical ID resolves to the canonical row.
        final oldCardItem = ConversationItem.fromJson({
          ..._reportItem([
            {
              'kind': 'turn-ended',
              'outcome': 'completed',
              'workerSessionId': 'legacy-claude-1111',
              'workerName': 'worker-1',
              'workerRoleLabel': '主审',
              'agent': 'claude-code',
              'reply': '旧 ID 汇报',
            },
          ]).json,
          'id': 'item-old-legacy',
        });
        final newCardItem = ConversationItem.fromJson({
          ..._reportItem([
            {
              'kind': 'turn-ended',
              'outcome': 'completed',
              'workerSessionId': 'canon-claude-a1b2',
              'workerName': 'worker-1',
              'workerRoleLabel': '主审',
              'agent': 'claude-code',
              'reply': '新 ID 汇报',
            },
          ]).json,
          'id': 'item-new-canon',
        });
        final peerCardItem = ConversationItem.fromJson({
          ..._reportItem([
            {
              'kind': 'turn-ended',
              'outcome': 'completed',
              'workerSessionId': 'legacy-codex-2222',
              'workerName': 'worker-2',
              'workerRoleLabel': '主审',
              'agent': 'codex',
              'reply': '同队复数别名汇报',
            },
          ]).json,
          'id': 'item-peer-plural',
        });
        final invalidAliasBatch = ConversationItem.fromJson({
          ..._reportItem([
            {
              'kind': 'turn-ended',
              'outcome': 'completed',
              'workerSessionId': 'shared-ambig-alias',
              'workerName': 'worker-9',
              'agent': 'codex',
              'reply': '冲突别名',
            },
            {
              'kind': 'turn-ended',
              'outcome': 'completed',
              'workerSessionId': 'canon-owner-7777',
              'workerName': 'worker-8',
              'agent': 'codex',
              'reply': '规范 ID 优先',
            },
          ]).json,
          'id': 'item-invalid-alias',
        });
        // Same session twice in one batch (once by legacy alias, once by canonical ID)
        // must NOT self-collide.
        final sameSessionBatch = ConversationItem.fromJson({
          ..._reportItem([
            {
              'kind': 'turn-ended',
              'outcome': 'completed',
              'workerSessionId': 'legacy-claude-1111',
              'workerName': 'worker-1',
              'workerRoleLabel': '主审',
              'agent': 'claude-code',
              'reply': '同会话旧 ID',
            },
            {
              'kind': 'turn-ended',
              'outcome': 'completed',
              'workerSessionId': 'canon-claude-a1b2',
              'workerName': 'worker-1',
              'workerRoleLabel': '主审',
              'agent': 'claude-code',
              'reply': '同会话新 ID',
            },
          ]).json,
          'id': 'item-same-session-batch',
        });

        when(() => controller.items).thenReturn([
          oldCardItem,
          newCardItem,
          peerCardItem,
        ]);

        SessionSummary? opened;
        await tester.pumpWidget(
          _app(
            SingleChildScrollView(
              child: Column(
                children: [
                  WorkerReportCard(
                    item: oldCardItem,
                    report: oldCardItem.workerReports!,
                    controller: controller,
                    onOpenWorker: (session) => opened = session,
                  ),
                  WorkerReportCard(
                    item: newCardItem,
                    report: newCardItem.workerReports!,
                    controller: controller,
                  ),
                  WorkerReportCard(
                    item: peerCardItem,
                    report: peerCardItem.workerReports!,
                    controller: controller,
                  ),
                  WorkerReportCard(
                    item: invalidAliasBatch,
                    report: invalidAliasBatch.workerReports!,
                    controller: controller,
                  ),
                  WorkerReportCard(
                    item: sameSessionBatch,
                    report: sameSessionBatch.workerReports!,
                    controller: controller,
                  ),
                ],
              ),
            ),
          ),
        );

        // Both old legacy card and new canonical card resolve to '代码审查 · a1b2'.
        expect(
          find.byWidgetPredicate(
            (w) => w is WorkerDisplayNameText && w.info.displayName == '代码审查 · a1b2',
          ),
          findsNWidgets(2),
        );
        expect(find.text(' · a1b2'), findsNWidgets(2));
        expect(find.text(' · 1111'), findsNothing);
        // Plural alias peer resolves to canonical '代码审查 · c3d4', NOT '2222'.
        expect(
          find.byWidgetPredicate(
            (w) => w is WorkerDisplayNameText && w.info.displayName == '代码审查 · c3d4',
          ),
          findsOneWidget,
        );
        expect(find.text(' · c3d4'), findsOneWidget);
        expect(find.text(' · 2222'), findsNothing);
        // Same-session batch (legacy + canonical) does NOT self-collide.
        expect(
          find.byWidgetPredicate(
            (w) =>
                w is WorkerDisplayNameText &&
                w.info.displayName == '代码审查' &&
                w.info.disambiguator == null,
          ),
          findsNWidgets(2),
        );
        // Multi-owner alias falls back quietly to worker-9; canonical ID beats alias.
        expect(find.text('worker-9'), findsOneWidget);
        expect(find.text('规范 ID 真身'), findsOneWidget);
        expect(find.text('误认领会话'), findsNothing);
        // Metadata-only visible row (canon-claude-a1b2) resolves its title but
        // disables "查看会话", while readable peer (canon-codex-c3d4) still offers it.
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('worker-report:item-old-legacy')),
            matching: find.text('查看会话'),
          ),
          findsNothing,
        );
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('worker-report:item-new-canon')),
            matching: find.text('查看会话'),
          ),
          findsNothing,
        );
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('worker-report:item-peer-plural')),
            matching: find.text('查看会话'),
          ),
          findsOneWidget,
        );
        expect(opened, isNull);

        // Renaming the canonical row updates the legacy-ID card live too.
        currentCatalog = _catalog([
          {
            'id': 'lead-canon-0001',
            'agent': 'claude-code',
            'title': '发布主控',
            'indexedSessionId': 'lead-legacy-alias',
          },
          {
            'id': 'canon-claude-a1b2',
            'agent': 'claude-code',
            'availability': 'metadata-only',
            'title': '新鉴权审查',
            'indexedSessionId': 'legacy-claude-1111',
            'orchestration': {
              'role': 'worker',
              'leadId': 'lead-legacy-alias',
              'name': 'worker-1',
            },
          },
          {
            'id': 'canon-codex-c3d4',
            'agent': 'codex',
            'title': '代码审查',
            'indexedSessionIds': ['legacy-codex-2222'],
            'orchestration': {
              'role': 'worker',
              'leadId': 'lead-canon-0001',
              'name': 'worker-2',
            },
          },
        ]);
        host.notifyListeners();
        await tester.pump();
        expect(find.text('新鉴权审查'), findsWidgets);
        expect(find.text(' · a1b2'), findsNothing);
      },
    );

    testWidgets(
      '§5.2 role change fallback order: current member title -> worker-N -> catalog title -> 4-locale generic Worker, never exposing raw sessionId',
      (tester) async {
        tester.view.physicalSize = const Size(430, 1200);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        when(() => host.catalog).thenReturn(
          _catalog([
            {'id': 'lead-1', 'agent': 'claude-code', 'title': '主控发布'},
            {
              'id': 'canon-active-1111',
              'title': '现役别名成员',
              'indexedSessionId': 'legacy-active-1111',
            },
            {
              'id': 'canon-removed-2222',
              'title': '已移出仍在目录',
              'indexedSessionIds': ['legacy-removed-2222'],
            },
          ]),
        );

        when(() => client.projectAgent('lead-1')).thenAnswer(
          (_) async => ProjectAgentStatus.fromJson({
            'capable': true,
            'lead': {
              'sessionId': 'lead-1',
              'paused': false,
              'scope': {
                'workspaceIds': ['w1'],
                'policies': ['workspace-write-on-request'],
                'maxLanes': 4,
                'maxAutoTurns': 25,
                'approvals': <String>[],
                'answers': false,
              },
              'pendingReports': 0,
              'workers': [
                {
                  'name': 'worker-1',
                  'sessionId': 'legacy-active-1111',
                  'status': 'idle',
                  'title': null,
                  'lastReportAt': null,
                },
                {
                  'name': 'worker-2',
                  'sessionId': 'active-missing-3333',
                  'status': 'idle',
                  'title': null,
                  'lastReportAt': null,
                },
              ],
              'reviews': const [],
              'roleChanges': [
                {
                  // 1a. Current member matched via canonical/legacy ID -> conversation title.
                  'workerSessionId': 'canon-active-1111',
                  'roleLabel': '后端',
                  'updatedBy': 'user',
                  'updatedAt': '2026-12-08T01:00:00Z',
                },
                {
                  // 1b. Current member missing from catalog -> worker-2.
                  'workerSessionId': 'active-missing-3333',
                  'roleLabel': '测试',
                  'updatedBy': 'user',
                  'updatedAt': '2026-12-08T01:01:00Z',
                },
                {
                  // 2. Removed member still in visible catalog (via alias) -> conversation title.
                  'workerSessionId': 'legacy-removed-2222',
                  'roleLabel': null,
                  'updatedBy': 'user',
                  'updatedAt': '2026-12-08T01:02:00Z',
                },
                {
                  // 3. Removed member NOT in catalog -> generic 4-locale Worker, NEVER raw sessionId.
                  'workerSessionId': 'w-gone-secret-9999',
                  'roleLabel': null,
                  'updatedBy': 'project-agent',
                  'updatedAt': '2026-12-08T01:03:00Z',
                },
              ],
            },
          }),
        );

        final localeExpectations = <(Locale, String)>[
          (const Locale('zh'), '项目 Agent 清除了 Worker 的职责'),
          (
            const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'),
            '專案 Agent 清除了 Worker 的職責',
          ),
          (const Locale('ja'), 'プロジェクト Agentが ワーカー の役割をクリア'),
          (const Locale('en'), "Project Agent cleared Worker's role"),
        ];

        for (final (locale, expectedRemovedFallback) in localeExpectations) {
          await tester.pumpWidget(
            _app(ProjectAgentScreen(controller: controller), locale: locale),
          );
          await tester.pumpAndSettle();

          expect(find.textContaining('现役别名成员'), findsWidgets, reason: '$locale');
          expect(find.textContaining('worker-2'), findsWidgets, reason: '$locale');
          expect(find.textContaining('已移出仍在目录'), findsOneWidget, reason: '$locale');
          expect(find.text(expectedRemovedFallback), findsOneWidget, reason: '$locale');
          // Raw session IDs must NEVER leak into the UI.
          expect(find.textContaining('w-gone-secret-9999'), findsNothing, reason: '$locale');
          expect(find.textContaining('active-missing-3333'), findsNothing, reason: '$locale');
          expect(find.textContaining('9999'), findsNothing, reason: '$locale');
        }
      },
    );

    testWidgets(
      '§5.5 narrowed disambiguation: cross-batch historical records do not collide, unresolved fallbacks never get suffixes or collide, and same-batch resolved rows disambiguate normally',
      (tester) async {
        when(() => host.catalog).thenReturn(
          _catalog([
            {'id': 'lead-1', 'agent': 'claude-code', 'title': '主控发布'},
            // Two removed historical workers (NOT pointing to lead-1 in orchestration).
            {'id': 'old-hist-1111', 'title': '历史审查'},
            {'id': 'old-hist-2222', 'title': '历史审查'},
            // A visible session literally named 'worker-1' to prove an unresolved
            // fallback 'worker-1' does not trigger collision against it.
            {'id': 'literal-w1-3333', 'title': 'worker-1'},
          ]),
        );

        // 1. Cross-batch historical single-part cards for removed workers -> NO suffix.
        final histCardA = ConversationItem.fromJson({
          ..._reportItem([
            {
              'kind': 'turn-ended',
              'outcome': 'completed',
              'workerSessionId': 'old-hist-1111',
              'workerName': 'worker-1',
              'workerRoleLabel': '主审',
              'agent': 'codex',
              'reply': '异批旧记录 A',
            },
          ]).json,
          'id': 'item-hist-a',
        });
        final histCardB = ConversationItem.fromJson({
          ..._reportItem([
            {
              'kind': 'turn-ended',
              'outcome': 'completed',
              'workerSessionId': 'old-hist-2222',
              'workerName': 'worker-2',
              'workerRoleLabel': '主审',
              'agent': 'codex',
              'reply': '异批旧记录 B',
            },
          ]).json,
          'id': 'item-hist-b',
        });

        // 2. Unauthorized / missing sessions falling back to 'worker-1' in a batch
        // alongside a visible session literally named 'worker-1' -> NO suffixes at all!
        final unauthBatch = ConversationItem.fromJson({
          ..._reportItem([
            {
              'kind': 'turn-ended',
              'outcome': 'completed',
              'workerSessionId': 'unauth-12aa',
              'workerName': 'worker-1',
              'agent': 'codex',
              'reply': '无权限 1',
            },
            {
              'kind': 'turn-ended',
              'outcome': 'completed',
              'workerSessionId': 'unauth-34bb',
              'workerName': 'worker-1',
              'agent': 'codex',
              'reply': '无权限 2',
            },
            {
              'kind': 'turn-ended',
              'outcome': 'completed',
              'workerSessionId': 'literal-w1-3333',
              'workerName': 'worker-3',
              'agent': 'codex',
              'reply': '同名目录会话',
            },
          ]).json,
          'id': 'item-unauth-batch',
        });

        // 3. Same-batch normal disambiguation: two resolved sessions in the SAME
        // batch card with same name & same role DO disambiguate with canonical tails.
        final sameBatch = ConversationItem.fromJson({
          ..._reportItem([
            {
              'kind': 'turn-ended',
              'outcome': 'completed',
              'workerSessionId': 'old-hist-1111',
              'workerName': 'worker-1',
              'workerRoleLabel': '主审',
              'agent': 'codex',
              'reply': '同批 A',
            },
            {
              'kind': 'turn-ended',
              'outcome': 'completed',
              'workerSessionId': 'old-hist-2222',
              'workerName': 'worker-2',
              'workerRoleLabel': '主审',
              'agent': 'codex',
              'reply': '同批 B',
            },
          ]).json,
          'id': 'item-same-batch',
        });

        when(() => controller.items).thenReturn([
          histCardA,
          histCardB,
          unauthBatch,
          sameBatch,
        ]);

        await tester.pumpWidget(
          _app(
            SingleChildScrollView(
              child: Column(
                children: [
                  WorkerReportCard(
                    item: histCardA,
                    report: histCardA.workerReports!,
                    controller: controller,
                  ),
                  WorkerReportCard(
                    item: histCardB,
                    report: histCardB.workerReports!,
                    controller: controller,
                  ),
                  WorkerReportCard(
                    item: unauthBatch,
                    report: unauthBatch.workerReports!,
                    controller: controller,
                  ),
                  WorkerReportCard(
                    item: sameBatch,
                    report: sameBatch.workerReports!,
                    controller: controller,
                  ),
                ],
              ),
            ),
          ),
        );

        // Cross-batch historical single cards have NO suffixes (2 plain '历史审查' + 2 in sameBatch = 4 '历史审查' texts, only 1 each of ' · 1111' and ' · 2222' from sameBatch!).
        expect(
          find.byWidgetPredicate(
            (w) =>
                w is WorkerDisplayNameText &&
                w.info.displayName == '历史审查' &&
                w.info.disambiguator == null,
          ),
          findsNWidgets(2),
        );
        // Same-batch card disambiguates BOTH with canonical tails.
        expect(
          find.byWidgetPredicate(
            (w) => w is WorkerDisplayNameText && w.info.displayName == '历史审查 · 1111',
          ),
          findsOneWidget,
        );
        expect(
          find.byWidgetPredicate(
            (w) => w is WorkerDisplayNameText && w.info.displayName == '历史审查 · 2222',
          ),
          findsOneWidget,
        );
        expect(find.text(' · 1111'), findsOneWidget);
        expect(find.text(' · 2222'), findsOneWidget);

        // Unresolved fallbacks NEVER get suffixes and NEVER trigger suffix on literal 'worker-1'.
        expect(find.text(' · 12aa'), findsNothing);
        expect(find.text(' · 34bb'), findsNothing);
        expect(find.text(' · 3333'), findsNothing);
        expect(find.text('worker-1'), findsNWidgets(3));
      },
    );

    testWidgets(
      'metadata-only report card resolves title via alias without open button, while readable alias navigates via real GoRouter ConversationConnectionGate',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        tester.view.physicalSize = const Size(430, 1200);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final leadSession = SessionSummary.fromJson({
          'id': 'lead-route-1',
          'agent': 'claude-code',
          'title': '主控路由测试',
          'workspace_id': 'w1',
          'availability': 'readable',
          'archived': false,
          'sidechain': false,
        });
        final catalog = _catalog([
          leadSession.json,
          {
            'id': 'canon-meta-a1b2',
            'agent': 'claude-code',
            'availability': 'metadata-only',
            'title': '仅元数据成员',
            'indexedSessionId': 'legacy-meta-1111',
          },
          {
            'id': 'canon-open-c3d4',
            'agent': 'codex',
            'availability': 'readable',
            'title': '可打开成员',
            'indexedSessionIds': ['legacy-open-2222'],
          },
        ]);

        final metaSingle = ConversationItem.fromJson({
          ..._reportItem([
            {
              'kind': 'turn-ended',
              'outcome': 'completed',
              'workerSessionId': 'legacy-meta-1111',
              'workerName': 'worker-1',
              'agent': 'claude-code',
              'reply': '元数据单卡汇报',
            },
          ]).json,
          'id': 'item-route-meta-single',
        });
        final readableSingle = ConversationItem.fromJson({
          ..._reportItem([
            {
              'kind': 'turn-ended',
              'outcome': 'completed',
              'workerSessionId': 'legacy-open-2222',
              'workerName': 'worker-2',
              'agent': 'codex',
              'reply': '可读单卡汇报',
            },
          ]).json,
          'id': 'item-route-open-single',
        });
        final metaBatch = ConversationItem.fromJson({
          ..._reportItem([
            {
              'kind': 'waiting-approval',
              'requiresUser': true,
              'workerSessionId': 'legacy-meta-1111',
              'workerName': 'worker-1',
              'agent': 'claude-code',
              'reply': '元数据紧急项',
            },
            {
              'kind': 'turn-ended',
              'outcome': 'completed',
              'workerSessionId': 'canon-meta-a1b2',
              'workerName': 'worker-1',
              'agent': 'claude-code',
              'reply': '元数据普通项',
            },
          ]).json,
          'id': 'item-route-meta-batch',
        });

        late _ProductionFlowClient fakeClient;
        final realHost = HostRepository(
          MemorySecrets(),
          clientFactory: (connection, _, _) => fakeClient =
              _ProductionFlowClient(
                connection,
                catalogResponse: catalog,
                pagesBySession: {
                  'lead-route-1': ConversationEventPage.fromJson({
                    'events': [
                      metaSingle.json,
                      readableSingle.json,
                      metaBatch.json,
                    ],
                    'next_cursor': null,
                  }),
                  'canon-open-c3d4': ConversationEventPage.fromJson({
                    'events': const [],
                    'next_cursor': null,
                  }),
                },
                leadResponse: ProjectAgentStatus.fromJson({
                  'capable': true,
                  'lead': null,
                }),
              ),
        );
        await realHost.connect('https://route-test.example.test', name: 'Mac');
        final account = AccountRepository(
          config: AppConfig.environment(),
          store: MemorySecrets(),
        );
        final prefs = Preferences()..locale = const Locale('zh');

        final router = GoRouter(
          initialLocation: '/conversation/lead-route-1',
          routes: [
            GoRoute(
              path: '/conversation/:id',
              builder: (_, state) {
                final id = state.pathParameters['id']!;
                final extra = state.extra;
                return ConversationConnectionGate(
                  sessionId: id,
                  initialSession: extra is SessionSummary ? extra : null,
                );
              },
            ),
            GoRoute(path: '/sessions', builder: (_, _) => const Scaffold()),
            GoRoute(
              path: '/account/computers',
              builder: (_, _) => const Scaffold(),
            ),
          ],
        );
        addTearDown(router.dispose);

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              secretStoreProvider.overrideWithValue(MemorySecrets()),
              hostProvider.overrideWith((_) => realHost),
              accountProvider.overrideWith((_) => account),
              preferencesProvider.overrideWith((_) => prefs),
            ],
            child: MaterialApp.router(
              locale: const Locale('zh'),
              supportedLocales: AppLocalizations.supportedLocales,
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              theme: buildAppTheme(Brightness.light),
              builder: (_, child) => LiquidGlassTheme(
                data: const LiquidGlassThemeData(
                  reduceTransparency: true,
                  reduceMotion: true,
                ),
                child: child!,
              ),
              routerConfig: router,
            ),
          ),
        );
        await tester.pumpAndSettle();
        fakeClient.ready();
        await tester.pumpAndSettle();

        // Metadata-only worker resolves title, but has NO open/handle action button.
        expect(find.text('仅元数据成员'), findsWidgets);
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('worker-report:item-route-meta-single')),
            matching: find.text('查看会话'),
          ),
          findsNothing,
        );
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('worker-report:item-route-meta-batch')),
            matching: find.text('立即处理'),
          ),
          findsNothing,
        );
        // Expand compact normal batch row for the metadata-only session too: still no 查看会话.
        await tester.tap(find.text('元数据普通项'));
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('worker-report:item-route-meta-batch')),
            matching: find.text('查看会话'),
          ),
          findsNothing,
        );

        // Readable worker resolved via plural alias DOES show 查看会话 and opens
        // through real GoRouter -> ConversationConnectionGate -> ConversationScreen.
        final openBtn = find.descendant(
          of: find.byKey(const ValueKey('worker-report:item-route-open-single')),
          matching: find.text('查看会话'),
        );
        expect(openBtn, findsOneWidget);
        await tester.tap(openBtn);
        await tester.pumpAndSettle();
        fakeClient.ready();
        await tester.pumpAndSettle();

        expect(find.byType(ConversationScreen), findsOneWidget);
        expect(
          tester.widget<ConversationScreen>(find.byType(ConversationScreen)).session.id,
          'canon-open-c3d4',
        );
        expect(find.text('可打开成员'), findsWidgets);

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      'production ConversationScreen wires loaded ProjectAgentScreen team state into single report cards and compares both sides using the same role source',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        tester.view.physicalSize = const Size(430, 1200);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final leadSession = SessionSummary.fromJson({
          'id': 'lead-prod-1',
          'agent': 'claude-code',
          'title': '发布主控',
          'workspace_id': 'w1',
          'availability': 'readable',
          'archived': false,
          'sidechain': false,
          'projectAgent': {'lead': true, 'worker': true},
        });
        final catalog = _catalog([
          leadSession.json,
          {
            'id': 'w-prod-a111',
            'agent': 'codex',
            'title': '代码审查',
            'orchestration': {
              'role': 'worker',
              'leadId': 'lead-prod-1',
              'name': 'worker-1',
            },
          },
          {
            'id': 'w-prod-b222',
            'agent': 'codex',
            'title': '代码审查',
            'orchestration': {
              'role': 'worker',
              'leadId': 'lead-prod-1',
              'name': 'worker-2',
            },
          },
        ]);

        // Only A has reported on this page (B's report is not on this page).
        // A also has an older report with historical role '初审' and a newer
        // report with '主审'.
        final reportAOld = ConversationItem.fromJson({
          ..._reportItem([
            {
              'kind': 'turn-ended',
              'outcome': 'completed',
              'workerSessionId': 'w-prod-a111',
              'workerName': 'worker-1',
              'workerRoleLabel': '初审',
              'agent': 'codex',
              'reply': 'A 历史初审汇报',
            },
          ]).json,
          'id': 'item-prod-a-old',
        });
        final reportANew = ConversationItem.fromJson({
          ..._reportItem([
            {
              'kind': 'turn-ended',
              'outcome': 'completed',
              'workerSessionId': 'w-prod-a111',
              'workerName': 'worker-1',
              'workerRoleLabel': '主审',
              'agent': 'codex',
              'reply': 'A 当前主审汇报',
            },
          ]).json,
          'id': 'item-prod-a-new',
        });

        ProjectAgentStatus makeLeadStatus(String roleA, String roleB) =>
            ProjectAgentStatus.fromJson({
              'capable': true,
              'lead': {
                'sessionId': 'lead-prod-1',
                'paused': false,
                'scope': {
                  'workspaceIds': ['w1'],
                  'policies': ['workspace-write-on-request'],
                  'maxLanes': 4,
                  'maxAutoTurns': 25,
                  'approvals': <String>[],
                  'answers': false,
                },
                'pendingReports': 0,
                'workers': [
                  {
                    'name': 'worker-1',
                    'sessionId': 'w-prod-a111',
                    'status': 'idle',
                    'role': {
                      'label': roleA,
                      'description': roleA,
                      'updatedBy': 'user',
                      'updatedAt': '2026-12-08T01:00:00Z',
                    },
                  },
                  {
                    'name': 'worker-2',
                    'sessionId': 'w-prod-b222',
                    'status': 'idle',
                    'role': {
                      'label': roleB,
                      'description': roleB,
                      'updatedBy': 'user',
                      'updatedAt': '2026-12-08T01:00:00Z',
                    },
                  },
                ],
                'reviews': const [],
                'roleChanges': const [],
              },
            });

        late _ProductionFlowClient fakeClient;
        final realHost = HostRepository(
          MemorySecrets(),
          clientFactory: (connection, _, _) => fakeClient =
              _ProductionFlowClient(
                connection,
                catalogResponse: catalog,
                pagesBySession: {
                  'lead-prod-1': ConversationEventPage.fromJson({
                    'events': [reportAOld.json, reportANew.json],
                    'next_cursor': null,
                  }),
                },
                leadResponse: makeLeadStatus('主审', '主审'),
              ),
        );
        await realHost.connect('https://prod-team.example.test', name: 'Mac');
        final prefs = Preferences()..locale = const Locale('zh');

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              secretStoreProvider.overrideWithValue(MemorySecrets()),
              hostProvider.overrideWith((_) => realHost),
              preferencesProvider.overrideWith((_) => prefs),
            ],
            child: MaterialApp(
              locale: const Locale('zh'),
              supportedLocales: AppLocalizations.supportedLocales,
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              theme: buildAppTheme(Brightness.light),
              builder: (_, child) => LiquidGlassTheme(
                data: const LiquidGlassThemeData(
                  reduceTransparency: true,
                  reduceMotion: true,
                ),
                child: child!,
              ),
              home: ConversationScreen(session: leadSession),
            ),
          ),
        );
        await tester.pumpAndSettle();
        fakeClient.ready();
        await tester.pumpAndSettle();

        // 1. Before panel is opened: B has no report on this page -> role unknown -> NO tail on A.
        expect(find.text(' · a111'), findsNothing);

        // 2. Open ProjectAgentScreen via real conversation controls menu, load A('主审') & B('主审'), then pop back.
        await tester.tap(find.byKey(const ValueKey('conversation-controls')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('menu-project-agent')));
        await tester.pumpAndSettle();
        expect(find.byType(ProjectAgentScreen), findsOneWidget);
        expect(find.text(' · a111'), findsOneWidget);
        expect(find.text(' · b222'), findsOneWidget);

        Navigator.of(tester.element(find.byType(ProjectAgentScreen))).pop();
        await tester.pumpAndSettle();
        expect(find.byType(ConversationScreen), findsOneWidget);

        // Both A's current-role card ('主审') AND A's older historical-role card ('初审')
        // compare A's current panel role ('主审') against B's current panel role ('主审')
        // -> BOTH show ' · a111' (no missed suffix after role change)!
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('worker-report:item-prod-a-new')),
            matching: find.text(' · a111'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('worker-report:item-prod-a-old')),
            matching: find.text(' · a111'),
          ),
          findsOneWidget,
        );

        // 3. A's current role changes to '复审' (while B stays '主审'). Reopen panel to load update, then pop back.
        fakeClient.leadResponse = makeLeadStatus('复审', '主审');
        await tester.tap(find.byKey(const ValueKey('conversation-controls')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('menu-project-agent')));
        await tester.pumpAndSettle();
        Navigator.of(tester.element(find.byType(ProjectAgentScreen))).pop();
        await tester.pumpAndSettle();

        // Even though reportANew still carries historical workerRoleLabel '主审'
        // matching B's current '主审', BOTH sides now compare current panel roles
        // ('复审' vs '主审') -> NO false-positive ' · a111' suffix!
        expect(find.text(' · a111'), findsNothing);

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      'unloaded panel compares single report cards using same-source latest page roles and skips comparison when member has no role evidence on page',
      (tester) async {
        when(() => host.catalog).thenReturn(
          _catalog([
            {'id': 'lead-1', 'agent': 'claude-code', 'title': '主控发布'},
            {
              'id': 'w-same-a111',
              'title': '代码审查',
              'orchestration': {
                'role': 'worker',
                'leadId': 'lead-1',
                'name': 'worker-1',
              },
            },
            {
              'id': 'w-same-b222',
              'title': '代码审查',
              'orchestration': {
                'role': 'worker',
                'leadId': 'lead-1',
                'name': 'worker-2',
              },
            },
          ]),
        );

        // Case 1: A changed role on page from '主审' -> '复审', B's latest on page is '主审'.
        // A's older '主审' card must compare A's latest page role ('复审') vs B's ('主审') -> NO tail.
        final aOldLeadRole = ConversationItem.fromJson({
          ..._reportItem([
            {
              'kind': 'turn-ended',
              'outcome': 'completed',
              'workerSessionId': 'w-same-a111',
              'workerName': 'worker-1',
              'workerRoleLabel': '主审',
              'agent': 'codex',
              'reply': '旧主审汇报',
            },
          ]).json,
          'id': 'item-a-old-lead',
        });
        final aNewReviewRole = ConversationItem.fromJson({
          ..._reportItem([
            {
              'kind': 'turn-ended',
              'outcome': 'completed',
              'workerSessionId': 'w-same-a111',
              'workerName': 'worker-1',
              'workerRoleLabel': '复审',
              'agent': 'codex',
              'reply': '新复审汇报',
            },
          ]).json,
          'id': 'item-a-new-review',
        });
        final bLeadRole = ConversationItem.fromJson({
          ..._reportItem([
            {
              'kind': 'turn-ended',
              'outcome': 'completed',
              'workerSessionId': 'w-same-b222',
              'workerName': 'worker-2',
              'workerRoleLabel': '主审',
              'agent': 'codex',
              'reply': 'B 主审汇报',
            },
          ]).json,
          'id': 'item-b-lead',
        });

        when(() => controller.items).thenReturn([
          aOldLeadRole,
          aNewReviewRole,
          bLeadRole,
        ]);

        await tester.pumpWidget(
          _app(
            WorkerReportCard(
              item: aOldLeadRole,
              report: aOldLeadRole.workerReports!,
              controller: controller,
            ),
          ),
        );
        expect(find.text(' · a111'), findsNothing);

        // Case 2: A changed role on page from '初审' -> '主审', B's latest on page is '主审'.
        // A's older '初审' card must compare A's latest page role ('主审') vs B's ('主审') -> YES tail.
        final aOldInitRole = ConversationItem.fromJson({
          ..._reportItem([
            {
              'kind': 'turn-ended',
              'outcome': 'completed',
              'workerSessionId': 'w-same-a111',
              'workerName': 'worker-1',
              'workerRoleLabel': '初审',
              'agent': 'codex',
              'reply': '旧初审汇报',
            },
          ]).json,
          'id': 'item-a-old-init',
        });
        final aNewLeadRole = ConversationItem.fromJson({
          ..._reportItem([
            {
              'kind': 'turn-ended',
              'outcome': 'completed',
              'workerSessionId': 'w-same-a111',
              'workerName': 'worker-1',
              'workerRoleLabel': '主审',
              'agent': 'codex',
              'reply': '新主审汇报',
            },
          ]).json,
          'id': 'item-a-new-lead',
        });
        when(() => controller.items).thenReturn([
          aOldInitRole,
          aNewLeadRole,
          bLeadRole,
        ]);

        await tester.pumpWidget(
          _app(
            WorkerReportCard(
              item: aOldInitRole,
              report: aOldInitRole.workerReports!,
              controller: controller,
            ),
          ),
        );
        expect(find.text(' · a111'), findsOneWidget);

        // Case 3: Panel not loaded and this page has NO role evidence for A
        // (controller.items only contains B's report) -> do NOT compare.
        when(() => controller.items).thenReturn([bLeadRole]);
        await tester.pumpWidget(
          _app(
            WorkerReportCard(
              item: aOldLeadRole,
              report: aOldLeadRole.workerReports!,
              controller: controller,
            ),
          ),
        );
        expect(find.text(' · a111'), findsNothing);

        // Case 4: Out-of-order late-arriving older report (10:01 '主审') appended
        // AFTER newer report (10:02 '复审') must NOT overwrite A's newer role!
        final aNewerReview = ConversationItem.fromJson({
          ..._reportItem([
            {
              'kind': 'turn-ended',
              'outcome': 'completed',
              'workerSessionId': 'w-same-a111',
              'workerName': 'worker-1',
              'workerRoleLabel': '复审',
              'occurredAt': '2026-12-08T10:02:00Z',
              'agent': 'codex',
              'reply': '10:02 复审先到',
            },
          ]).json,
          'id': 'item-a-1002-review',
          'timestamp': '2026-12-08T10:02:00Z',
        });
        final aLateOlderLead = ConversationItem.fromJson({
          ..._reportItem([
            {
              'kind': 'turn-ended',
              'outcome': 'completed',
              'workerSessionId': 'w-same-a111',
              'workerName': 'worker-1',
              'workerRoleLabel': '主审',
              'occurredAt': '2026-12-08T10:01:00Z',
              'agent': 'codex',
              'reply': '10:01 主审补投',
            },
          ]).json,
          'id': 'item-a-1001-lead-late',
          'timestamp': '2026-12-08T10:03:00Z',
        });
        final bTimedLead = ConversationItem.fromJson({
          ..._reportItem([
            {
              'kind': 'turn-ended',
              'outcome': 'completed',
              'workerSessionId': 'w-same-b222',
              'workerName': 'worker-2',
              'workerRoleLabel': '主审',
              'occurredAt': '2026-12-08T10:02:00Z',
              'agent': 'codex',
              'reply': 'B 10:02 主审',
            },
          ]).json,
          'id': 'item-b-1002-lead',
          'timestamp': '2026-12-08T10:02:00Z',
        });
        when(() => controller.items).thenReturn([
          aNewerReview,
          aLateOlderLead,
          bTimedLead,
        ]);
        await tester.pumpWidget(
          _app(
            WorkerReportCard(
              item: aNewerReview,
              report: aNewerReview.workerReports!,
              controller: controller,
            ),
          ),
        );
        // A's latest by occurredAt is 10:02 '复审' != B's '主审' -> NO tail!
        expect(find.text(' · a111'), findsNothing);

        // Case 5: Newer 10:02 report with KNOWN NO ROLE (null) beats late 10:01
        // '主审', and collides with B's 10:02 known no role (null) -> YES tail.
        final aNewerNoRole = ConversationItem.fromJson({
          ..._reportItem([
            {
              'kind': 'turn-ended',
              'outcome': 'completed',
              'workerSessionId': 'w-same-a111',
              'workerName': 'worker-1',
              'occurredAt': '2026-12-08T10:02:00Z',
              'agent': 'codex',
              'reply': '10:02 已知无职责',
            },
          ]).json,
          'id': 'item-a-1002-norole',
          'timestamp': '2026-12-08T10:02:00Z',
        });
        final bTimedNoRole = ConversationItem.fromJson({
          ..._reportItem([
            {
              'kind': 'turn-ended',
              'outcome': 'completed',
              'workerSessionId': 'w-same-b222',
              'workerName': 'worker-2',
              'occurredAt': '2026-12-08T10:02:00Z',
              'agent': 'codex',
              'reply': 'B 10:02 已知无职责',
            },
          ]).json,
          'id': 'item-b-1002-norole',
          'timestamp': '2026-12-08T10:02:00Z',
        });
        when(() => controller.items).thenReturn([
          aNewerNoRole,
          aLateOlderLead,
          bTimedNoRole,
        ]);
        await tester.pumpWidget(
          _app(
            WorkerReportCard(
              item: aNewerNoRole,
              report: aNewerNoRole.workerReports!,
              controller: controller,
            ),
          ),
        );
        expect(find.text(' · a111'), findsOneWidget);
      },
    );

    testWidgets(
      'host bootId or device identity change invalidates cached Project Agent roster in HostRepository and ConversationController',
      (tester) async {
        final leadSession = SessionSummary.fromJson({
          'id': 'lead-boot-1',
          'agent': 'claude-code',
          'title': '主控重启校验',
          'workspace_id': 'w1',
          'availability': 'readable',
          'archived': false,
          'sidechain': false,
        });
        final catalog = _catalog([
          leadSession.json,
          {
            'id': 'w-boot-a111',
            'agent': 'codex',
            'title': '代码审查',
            'orchestration': {
              'role': 'worker',
              'leadId': 'lead-boot-1',
              'name': 'worker-1',
            },
          },
          {
            'id': 'w-boot-b222',
            'agent': 'codex',
            'title': '代码审查',
            'orchestration': {
              'role': 'worker',
              'leadId': 'lead-boot-1',
              'name': 'worker-2',
            },
          },
        ]);
        final status = ProjectAgentStatus.fromJson({
          'capable': true,
          'lead': {
            'sessionId': 'lead-boot-1',
            'paused': false,
            'scope': {
              'workspaceIds': ['w1'],
              'policies': ['workspace-write-on-request'],
              'maxLanes': 4,
              'maxAutoTurns': 25,
              'approvals': <String>[],
              'answers': false,
            },
            'pendingReports': 0,
            'workers': [
              {
                'name': 'worker-1',
                'sessionId': 'w-boot-a111',
                'status': 'idle',
                'role': {
                  'label': '主审',
                  'description': '主审',
                  'updatedBy': 'user',
                  'updatedAt': '2026-12-08T01:00:00Z',
                },
              },
              {
                'name': 'worker-2',
                'sessionId': 'w-boot-b222',
                'status': 'idle',
                'role': {
                  'label': '主审',
                  'description': '主审',
                  'updatedBy': 'user',
                  'updatedAt': '2026-12-08T01:00:00Z',
                },
              },
            ],
            'reviews': const [],
            'roleChanges': const [],
          },
        });

        late _ProductionFlowClient fakeClient;
        final realHost = HostRepository(
          MemorySecrets(),
          clientFactory: (connection, _, _) => fakeClient =
              _ProductionFlowClient(
                connection,
                catalogResponse: catalog,
                pagesBySession: const {},
                leadResponse: status,
              )..identity = Access.fromJson({
                ...approvedAccess('phone-1').json,
                'bootId': 'boot-1',
              }),
        );
        addTearDown(realHost.dispose);
        await realHost.connect('https://boot-cache.example.test', name: 'Mac');
        expect(realHost.access?.bootId, 'boot-1');

        final controller = ConversationController(
          realHost,
          leadSession,
          loadHistory: false,
          watch: false,
        );
        addTearDown(controller.dispose);
        controller.updateProjectAgentStatus(status);
        expect(realHost.cachedProjectAgentStatus('lead-boot-1'), isNotNull);
        expect(controller.projectAgentTeamMembers, hasLength(2));

        // 1. Same host address reboots with a NEW bootId -> cache MUST clear
        // in both HostRepository and existing/new ConversationControllers!
        fakeClient.identity = Access.fromJson({
          ...approvedAccess('phone-1').json,
          'bootId': 'boot-2',
        });
        await realHost.refresh();
        expect(realHost.access?.bootId, 'boot-2');
        expect(realHost.cachedProjectAgentStatus('lead-boot-1'), isNull);
        expect(controller.projectAgentTeamMembers, isNull);
        final afterRebootController = ConversationController(
          realHost,
          leadSession,
          loadHistory: false,
          watch: false,
        );
        addTearDown(afterRebootController.dispose);
        expect(afterRebootController.projectAgentTeamMembers, isNull);

        // 2. Re-cache under boot-2 / phone-1, then switch device identity -> MUST clear too!
        afterRebootController.updateProjectAgentStatus(status);
        expect(realHost.cachedProjectAgentStatus('lead-boot-1'), isNotNull);
        expect(afterRebootController.projectAgentTeamMembers, hasLength(2));
        fakeClient.identity = Access.fromJson({
          ...approvedAccess('phone-2').json,
          'bootId': 'boot-2',
        });
        await realHost.refresh();
        expect(realHost.access?.device?.id, 'phone-2');
        expect(realHost.cachedProjectAgentStatus('lead-boot-1'), isNull);
        expect(afterRebootController.projectAgentTeamMembers, isNull);
      },
    );

    testWidgets(
      'removing a worker and refreshing catalog invalidates cached panel roster on ConversationScreen while preserving loaded-empty semantics',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        tester.view.physicalSize = const Size(430, 1200);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final leadSession = SessionSummary.fromJson({
          'id': 'lead-remove-1',
          'agent': 'claude-code',
          'title': '移出成员验证主控',
          'workspace_id': 'w1',
          'availability': 'readable',
          'archived': false,
          'sidechain': false,
          'projectAgent': {'lead': true, 'worker': true},
        });
        final catalogWithBoth = _catalog([
          leadSession.json,
          {
            'id': 'w-rem-a111',
            'agent': 'codex',
            'title': '代码审查',
            'orchestration': {
              'role': 'worker',
              'leadId': 'lead-remove-1',
              'name': 'worker-1',
            },
          },
          {
            'id': 'w-rem-b222',
            'agent': 'codex',
            'title': '代码审查',
            'orchestration': {
              'role': 'worker',
              'leadId': 'lead-remove-1',
              'name': 'worker-2',
            },
          },
        ]);
        // B is removed from team: session stays readable in catalog, orchestration cleared!
        final catalogAfterBRemoved = _catalog([
          leadSession.json,
          {
            'id': 'w-rem-a111',
            'agent': 'codex',
            'title': '代码审查',
            'orchestration': {
              'role': 'worker',
              'leadId': 'lead-remove-1',
              'name': 'worker-1',
            },
          },
          {
            'id': 'w-rem-b222',
            'agent': 'codex',
            'title': '代码审查',
          },
        ]);
        final reportA1 = ConversationItem.fromJson({
          ..._reportItem([
            {
              'kind': 'turn-ended',
              'outcome': 'completed',
              'workerSessionId': 'w-rem-a111',
              'workerName': 'worker-1',
              'workerRoleLabel': '主审',
              'agent': 'codex',
              'reply': 'A 汇报 1',
            },
          ]).json,
          'id': 'item-rem-a1',
        });
        final reportA2 = ConversationItem.fromJson({
          ..._reportItem([
            {
              'kind': 'turn-ended',
              'outcome': 'completed',
              'workerSessionId': 'w-rem-a111',
              'workerName': 'worker-1',
              'workerRoleLabel': '主审',
              'agent': 'codex',
              'reply': 'A 汇报 2',
            },
          ]).json,
          'id': 'item-rem-a2',
        });
        final leadWithBoth = ProjectAgentStatus.fromJson({
          'capable': true,
          'lead': {
            'sessionId': 'lead-remove-1',
            'paused': false,
            'scope': {
              'workspaceIds': ['w1'],
              'policies': ['workspace-write-on-request'],
              'maxLanes': 4,
              'maxAutoTurns': 25,
              'approvals': <String>[],
              'answers': false,
            },
            'pendingReports': 0,
            'workers': [
              {
                'name': 'worker-1',
                'sessionId': 'w-rem-a111',
                'status': 'idle',
                'role': {
                  'label': '主审',
                  'description': '主审',
                  'updatedBy': 'user',
                  'updatedAt': '2026-12-08T01:00:00Z',
                },
              },
              {
                'name': 'worker-2',
                'sessionId': 'w-rem-b222',
                'status': 'idle',
                'role': {
                  'label': '主审',
                  'description': '主审',
                  'updatedBy': 'user',
                  'updatedAt': '2026-12-08T01:00:00Z',
                },
              },
            ],
            'reviews': const [],
            'roleChanges': const [],
          },
        });
        final leadEmpty = ProjectAgentStatus.fromJson({
          'capable': true,
          'lead': {
            'sessionId': 'lead-remove-1',
            'paused': false,
            'scope': {
              'workspaceIds': ['w1'],
              'policies': ['workspace-write-on-request'],
              'maxLanes': 4,
              'maxAutoTurns': 25,
              'approvals': <String>[],
              'answers': false,
            },
            'pendingReports': 0,
            'workers': const [],
            'reviews': const [],
            'roleChanges': const [],
          },
        });

        late _ProductionFlowClient fakeClient;
        final realHost = HostRepository(
          MemorySecrets(),
          clientFactory: (connection, _, _) => fakeClient =
              _ProductionFlowClient(
                connection,
                catalogResponse: catalogWithBoth,
                pagesBySession: {
                  'lead-remove-1': ConversationEventPage.fromJson({
                    'events': [reportA1.json, reportA2.json],
                    'next_cursor': null,
                  }),
                },
                leadResponse: leadWithBoth,
              ),
        );
        await realHost.connect('https://remove-worker.example.test', name: 'Mac');
        final prefs = Preferences()..locale = const Locale('zh');

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              secretStoreProvider.overrideWithValue(MemorySecrets()),
              hostProvider.overrideWith((_) => realHost),
              preferencesProvider.overrideWith((_) => prefs),
            ],
            child: MaterialApp(
              locale: const Locale('zh'),
              supportedLocales: AppLocalizations.supportedLocales,
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              theme: buildAppTheme(Brightness.light),
              builder: (_, child) => LiquidGlassTheme(
                data: const LiquidGlassThemeData(
                  reduceTransparency: true,
                  reduceMotion: true,
                ),
                child: child!,
              ),
              home: ConversationScreen(session: leadSession),
            ),
          ),
        );
        await tester.pumpAndSettle();
        fakeClient.ready();
        await tester.pumpAndSettle();

        // 1. Open ProjectAgentScreen and return -> A's two single cards show ' · a111'.
        await tester.tap(find.byKey(const ValueKey('conversation-controls')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('menu-project-agent')));
        await tester.pumpAndSettle();
        Navigator.of(tester.element(find.byType(ProjectAgentScreen))).pop();
        await tester.pumpAndSettle();
        expect(find.text(' · a111'), findsNWidgets(2));

        // 2. Host removes B (B remains readable in catalog without orchestration),
        // and HostRepository.refresh() reads the new catalog -> A's cards MUST drop ' · a111'!
        fakeClient.catalogResponse = catalogAfterBRemoved;
        await realHost.refresh();
        await tester.pumpAndSettle();
        expect(
          realHost.catalog!.sessions.any((s) => s.id == 'w-rem-b222' && s.readable),
          isTrue,
        );
        expect(find.text(' · a111'), findsNothing);

        // 3. Loaded empty roster stays non-null empty list across matching refreshes.
        fakeClient.catalogResponse = _catalog([
          leadSession.json,
          {'id': 'w-rem-a111', 'agent': 'codex', 'title': '代码审查'},
          {'id': 'w-rem-b222', 'agent': 'codex', 'title': '代码审查'},
        ]);
        fakeClient.leadResponse = leadEmpty;
        await realHost.refresh();
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('conversation-controls')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('menu-project-agent')));
        await tester.pumpAndSettle();
        Navigator.of(tester.element(find.byType(ProjectAgentScreen))).pop();
        await tester.pumpAndSettle();
        await realHost.refresh();
        await tester.pumpAndSettle();
        expect(realHost.cachedProjectAgentStatus('lead-remove-1'), isNotNull);
        expect(
          realHost.cachedProjectAgentStatus('lead-remove-1')!.lead!.workers,
          isEmpty,
        );
        expect(find.text(' · a111'), findsNothing);

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      'ProjectAgentReviews keeps full distinguishing text visible for long shared-prefix roles without truncation or short-ID suffixes',
      (tester) async {
        final s = lookupAppLocalizations(const Locale('zh'));
        const roleFirst = '跨端兼容性回归测试第一负责人';
        const roleSecond = '跨端兼容性回归测试第二负责人';
        final catalog = _catalog([
          {'id': 'w-long-a111', 'title': '发布检查'},
          {'id': 'w-long-b222', 'title': '发布检查'},
        ]);
        final lead = ProjectAgent.fromJson({
          'sessionId': 'lead-long-role',
          'workers': [
            {
              'name': 'worker-1',
              'sessionId': 'w-long-a111',
              'status': 'idle',
              'role': {
                'label': roleFirst,
                'description': roleFirst,
                'updatedBy': 'user',
                'updatedAt': '2026-12-08T01:00:00Z',
              },
            },
            {
              'name': 'worker-2',
              'sessionId': 'w-long-b222',
              'status': 'idle',
              'role': {
                'label': roleSecond,
                'description': roleSecond,
                'updatedBy': 'user',
                'updatedAt': '2026-12-08T01:00:00Z',
              },
            },
          ],
          'reviews': [
            {
              'exchange': 'ex-long-prefix-roles',
              'subject': '长前缀职责区分验收',
              'author': 'worker-1',
              'reviewer': 'worker-2',
              'authorSessionId': 'w-long-a111',
              'reviewerSessionId': 'w-long-b222',
              'round': 1,
              'maxRounds': 3,
              'waitingFor': 'worker-2',
              'status': 'reviewing',
              'createdAt': '2026-12-08T01:00:00Z',
            },
          ],
        });

        final projection = ProjectAgentReviewProjection(
          lead,
          strings: s,
          catalog: catalog,
        );
        expect(projection.rows.single.authorDisplayName, '发布检查');
        expect(projection.rows.single.reviewerDisplayName, '发布检查');

        for (final width in [390.0, 320.0]) {
          tester.view.physicalSize = Size(width, 800);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          await tester.pumpWidget(
            _app(ProjectAgentReviews(rows: projection.rows, open: (_) {})),
          );
          expect(tester.takeException(), isNull, reason: 'width=$width');
          expect(find.text(' · a111'), findsNothing, reason: 'width=$width');
          expect(find.text(' · b222'), findsNothing, reason: 'width=$width');

          final firstFinder = find.text(roleFirst);
          final secondFinder = find.text(roleSecond);
          expect(firstFinder, findsOneWidget, reason: 'width=$width');
          expect(secondFinder, findsOneWidget, reason: 'width=$width');

          final firstRender = tester.renderObject<RenderParagraph>(firstFinder);
          final secondRender = tester.renderObject<RenderParagraph>(secondFinder);
          expect(firstRender.didExceedMaxLines, isFalse, reason: 'width=$width');
          expect(secondRender.didExceedMaxLines, isFalse, reason: 'width=$width');
          expect(
            tester.widget<Text>(firstFinder).overflow,
            isNot(TextOverflow.ellipsis),
            reason: 'width=$width',
          );
          expect(
            tester.widget<Text>(secondFinder).overflow,
            isNot(TextOverflow.ellipsis),
            reason: 'width=$width',
          );
        }
      },
    );

    testWidgets(
      'malformed Project Agent member payload never enters cache or throws during cache read and catalog refresh, while confirmed empty roster keeps empty semantics',
      (tester) async {
        final leadSession = SessionSummary.fromJson({
          'id': 'lead-malformed-1',
          'agent': 'claude-code',
          'title': '异常字段校验主控',
          'workspace_id': 'w1',
          'availability': 'readable',
          'archived': false,
          'sidechain': false,
        });
        final catalog = _catalog([
          leadSession.json,
          {
            'id': 'w-mal-a111',
            'agent': 'codex',
            'title': '代码审查',
            'orchestration': {
              'role': 'worker',
              'leadId': 'lead-malformed-1',
              'name': 'worker-1',
            },
          },
        ]);
        final malformedStatus = ProjectAgentStatus.fromJson({
          'capable': true,
          'lead': {
            'sessionId': 'lead-malformed-1',
            'paused': false,
            'scope': {
              'workspaceIds': ['w1'],
              'policies': ['workspace-write-on-request'],
              'maxLanes': 4,
              'maxAutoTurns': 25,
              'approvals': <String>[],
              'answers': false,
            },
            'pendingReports': 0,
            'workers': [
              {
                'name': 'worker-1',
                // Wrong wire type: int instead of String triggers FormatException
                // when worker.sessionId is decoded lazily.
                'sessionId': 12345,
                'status': 'idle',
              },
            ],
            'reviews': const [],
            'roleChanges': const [],
          },
        });
        final confirmedEmpty = ProjectAgentStatus.fromJson({
          'capable': true,
          'lead': {
            'sessionId': 'lead-malformed-1',
            'paused': false,
            'scope': {
              'workspaceIds': ['w1'],
              'policies': ['workspace-write-on-request'],
              'maxLanes': 4,
              'maxAutoTurns': 25,
              'approvals': <String>[],
              'answers': false,
            },
            'pendingReports': 0,
            'workers': const [],
            'reviews': const [],
            'roleChanges': const [],
          },
        });

        final realHost = HostRepository(
          MemorySecrets(),
          clientFactory: (connection, _, _) => _ProductionFlowClient(
            connection,
            catalogResponse: catalog,
            pagesBySession: const {},
            leadResponse: malformedStatus,
          ),
        );
        addTearDown(realHost.dispose);
        await realHost.connect('https://malformed-cache.example.test', name: 'Mac');

        final controller = ConversationController(
          realHost,
          leadSession,
          loadHistory: false,
          watch: false,
        );
        addTearDown(controller.dispose);

        // 1. Direct rememberProjectAgentStatus and controller update with a
        // malformed member must NOT enter cache or throw on read/refresh.
        realHost.rememberProjectAgentStatus('lead-malformed-1', malformedStatus);
        expect(realHost.cachedProjectAgentStatus('lead-malformed-1'), isNull);
        await realHost.refresh();

        controller.updateProjectAgentStatus(malformedStatus);
        expect(realHost.cachedProjectAgentStatus('lead-malformed-1'), isNull);
        expect(controller.projectAgentTeamMembers, isNull);
        await realHost.refresh();

        // 2. Valid confirmed empty roster still returns non-null empty list [].
        controller.updateProjectAgentStatus(confirmedEmpty);
        expect(realHost.cachedProjectAgentStatus('lead-malformed-1'), isNotNull);
        expect(controller.projectAgentTeamMembers, isEmpty);
        expect(controller.projectAgentTeamMembers, isNotNull);
      },
    );

    testWidgets(
      'late ProjectAgentScreen GET returning removed worker after catalog refresh is rejected and does not restore suffix on ConversationScreen',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        tester.view.physicalSize = const Size(430, 1200);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final leadSession = SessionSummary.fromJson({
          'id': 'lead-race-1',
          'agent': 'claude-code',
          'title': '竞态回包验证主控',
          'workspace_id': 'w1',
          'availability': 'readable',
          'archived': false,
          'sidechain': false,
          'projectAgent': {'lead': true, 'worker': true},
        });
        final catalogWithBoth = _catalog([
          leadSession.json,
          {
            'id': 'w-race-a111',
            'agent': 'codex',
            'title': '代码审查',
            'orchestration': {
              'role': 'worker',
              'leadId': 'lead-race-1',
              'name': 'worker-1',
            },
          },
          {
            'id': 'w-race-b222',
            'agent': 'codex',
            'title': '代码审查',
            'orchestration': {
              'role': 'worker',
              'leadId': 'lead-race-1',
              'name': 'worker-2',
            },
          },
        ]);
        final catalogBRemoved = _catalog([
          leadSession.json,
          {
            'id': 'w-race-a111',
            'agent': 'codex',
            'title': '代码审查',
            'orchestration': {
              'role': 'worker',
              'leadId': 'lead-race-1',
              'name': 'worker-1',
            },
          },
          {
            'id': 'w-race-b222',
            'agent': 'codex',
            'title': '代码审查',
          },
        ]);
        final reportA1 = ConversationItem.fromJson({
          ..._reportItem([
            {
              'kind': 'turn-ended',
              'outcome': 'completed',
              'workerSessionId': 'w-race-a111',
              'workerName': 'worker-1',
              'workerRoleLabel': '主审',
              'agent': 'codex',
              'reply': '竞态 A 汇报 1',
            },
          ]).json,
          'id': 'item-race-a1',
        });
        final reportA2 = ConversationItem.fromJson({
          ..._reportItem([
            {
              'kind': 'turn-ended',
              'outcome': 'completed',
              'workerSessionId': 'w-race-a111',
              'workerName': 'worker-1',
              'workerRoleLabel': '主审',
              'agent': 'codex',
              'reply': '竞态 A 汇报 2',
            },
          ]).json,
          'id': 'item-race-a2',
        });
        final staleBothStatus = ProjectAgentStatus.fromJson({
          'capable': true,
          'lead': {
            'sessionId': 'lead-race-1',
            'paused': false,
            'scope': {
              'workspaceIds': ['w1'],
              'policies': ['workspace-write-on-request'],
              'maxLanes': 4,
              'maxAutoTurns': 25,
              'approvals': <String>[],
              'answers': false,
            },
            'pendingReports': 0,
            'workers': [
              {
                'name': 'worker-1',
                'sessionId': 'w-race-a111',
                'status': 'idle',
                'role': {
                  'label': '主审',
                  'description': '主审',
                  'updatedBy': 'user',
                  'updatedAt': '2026-12-08T01:00:00Z',
                },
              },
              {
                'name': 'worker-2',
                'sessionId': 'w-race-b222',
                'status': 'idle',
                'role': {
                  'label': '主审',
                  'description': '主审',
                  'updatedBy': 'user',
                  'updatedAt': '2026-12-08T01:00:00Z',
                },
              },
            ],
            'reviews': const [],
            'roleChanges': const [],
          },
        });
        final freshOnlyAStatus = ProjectAgentStatus.fromJson({
          'capable': true,
          'lead': {
            'sessionId': 'lead-race-1',
            'paused': false,
            'scope': {
              'workspaceIds': ['w1'],
              'policies': ['workspace-write-on-request'],
              'maxLanes': 4,
              'maxAutoTurns': 25,
              'approvals': <String>[],
              'answers': false,
            },
            'pendingReports': 0,
            'workers': [
              {
                'name': 'worker-1',
                'sessionId': 'w-race-a111',
                'status': 'idle',
                'role': {
                  'label': '主审',
                  'description': '主审',
                  'updatedBy': 'user',
                  'updatedAt': '2026-12-08T01:00:00Z',
                },
              },
            ],
            'reviews': const [],
            'roleChanges': const [],
          },
        });

        final blockedRead = Completer<ProjectAgentStatus>();
        var readCount = 0;
        late _ProductionFlowClient fakeClient;
        final realHost = HostRepository(
          MemorySecrets(),
          clientFactory: (connection, _, _) => fakeClient =
              _ProductionFlowClient(
                connection,
                catalogResponse: catalogWithBoth,
                pagesBySession: {
                  'lead-race-1': ConversationEventPage.fromJson({
                    'events': [reportA1.json, reportA2.json],
                    'next_cursor': null,
                  }),
                },
                leadResponse: freshOnlyAStatus,
                onProjectAgent: (_) {
                  readCount++;
                  if (readCount == 1) return blockedRead.future;
                  return Future.value(freshOnlyAStatus);
                },
              ),
        );
        await realHost.connect('https://race-panel.example.test', name: 'Mac');
        final prefs = Preferences()..locale = const Locale('zh');

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              secretStoreProvider.overrideWithValue(MemorySecrets()),
              hostProvider.overrideWith((_) => realHost),
              preferencesProvider.overrideWith((_) => prefs),
            ],
            child: MaterialApp(
              locale: const Locale('zh'),
              supportedLocales: AppLocalizations.supportedLocales,
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              theme: buildAppTheme(Brightness.light),
              builder: (_, child) => LiquidGlassTheme(
                data: const LiquidGlassThemeData(
                  reduceTransparency: true,
                  reduceMotion: true,
                ),
                child: child!,
              ),
              home: ConversationScreen(session: leadSession),
            ),
          ),
        );
        await tester.pumpAndSettle();
        fakeClient.ready();
        await tester.pumpAndSettle();

        // 1. Open ProjectAgentScreen -> first GET starts while catalog has A+B.
        await tester.tap(find.byKey(const ValueKey('conversation-controls')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('menu-project-agent')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(find.byType(ProjectAgentScreen), findsOneWidget);
        expect(readCount, 1);

        // 2. While first GET is blocked, catalog refreshes confirming B was
        // removed (B remains readable, orchestration cleared).
        fakeClient.catalogResponse = catalogBRemoved;
        await realHost.refresh();
        await tester.pump();

        // 3. Stale first GET finally returns A+B. Immediately exit panel.
        blockedRead.complete(staleBothStatus);
        await tester.pump();
        Navigator.of(tester.element(find.byType(ProjectAgentScreen))).pop();
        await tester.pumpAndSettle();

        // Stale A+B response MUST NOT poison cache or add ' · a111' on A's cards!
        expect(find.text(' · a111'), findsNothing);

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      'unrelated title rename or activity refresh does not evict a confirmed panel roster',
      (tester) async {
        final leadSession = SessionSummary.fromJson({
          'id': 'lead-unrelated-1',
          'agent': 'claude-code',
          'title': '无关刷新保留缓存主控',
          'workspace_id': 'w1',
          'availability': 'readable',
          'archived': false,
          'sidechain': false,
        });
        // Catalog currently only lists A as a worker (simulating pre-catalog-catchup
        // right after authoritative assignment of B), plus an unrelated session.
        final catalogBefore = _catalog([
          leadSession.json,
          {
            'id': 'w-unrel-a111',
            'agent': 'codex',
            'title': '代码审查',
            'orchestration': {
              'role': 'worker',
              'leadId': 'lead-unrelated-1',
              'name': 'worker-1',
            },
          },
          {
            'id': 'w-unrel-b222',
            'agent': 'codex',
            'title': '代码审查',
          },
          {
            'id': 'other-session-9999',
            'agent': 'codex',
            'title': '旧标题',
          },
        ]);
        // Only the unrelated session's title changes; this Lead's catalog
        // membership ({w-unrel-a111}) has NOT changed at all.
        final catalogAfterUnrelatedRename = _catalog([
          leadSession.json,
          {
            'id': 'w-unrel-a111',
            'agent': 'codex',
            'title': '代码审查',
            'orchestration': {
              'role': 'worker',
              'leadId': 'lead-unrelated-1',
              'name': 'worker-1',
            },
          },
          {
            'id': 'w-unrel-b222',
            'agent': 'codex',
            'title': '代码审查',
          },
          {
            'id': 'other-session-9999',
            'agent': 'codex',
            'title': '新标题',
          },
        ]);
        final confirmedAssigned = ProjectAgentStatus.fromJson({
          'capable': true,
          'lead': {
            'sessionId': 'lead-unrelated-1',
            'paused': false,
            'scope': {
              'workspaceIds': ['w1'],
              'policies': ['workspace-write-on-request'],
              'maxLanes': 4,
              'maxAutoTurns': 25,
              'approvals': <String>[],
              'answers': false,
            },
            'pendingReports': 0,
            'workers': [
              {
                'name': 'worker-1',
                'sessionId': 'w-unrel-a111',
                'status': 'idle',
                'role': {
                  'label': '主审',
                  'description': '主审',
                  'updatedBy': 'user',
                  'updatedAt': '2026-12-08T01:00:00Z',
                },
              },
              {
                'name': 'worker-2',
                'sessionId': 'w-unrel-b222',
                'status': 'idle',
                'role': {
                  'label': '主审',
                  'description': '主审',
                  'updatedBy': 'user',
                  'updatedAt': '2026-12-08T01:00:00Z',
                },
              },
            ],
            'reviews': const [],
            'roleChanges': const [],
          },
        });

        late _ProductionFlowClient fakeClient;
        final realHost = HostRepository(
          MemorySecrets(),
          clientFactory: (connection, _, _) => fakeClient =
              _ProductionFlowClient(
                connection,
                catalogResponse: catalogBefore,
                pagesBySession: const {},
                leadResponse: confirmedAssigned,
              ),
        );
        addTearDown(realHost.dispose);
        await realHost.connect('https://unrelated-refresh.example.test', name: 'Mac');

        final controller = ConversationController(
          realHost,
          leadSession,
          loadHistory: false,
          watch: false,
        );
        addTearDown(controller.dispose);
        controller.updateProjectAgentStatus(confirmedAssigned);
        expect(controller.projectAgentTeamMembers, hasLength(2));

        // Unrelated session rename refreshes catalog -> Lead's confirmed roster
        // MUST NOT be evicted merely because the global catalog version bumped!
        fakeClient.catalogResponse = catalogAfterUnrelatedRename;
        await realHost.refresh();
        expect(realHost.cachedProjectAgentStatus('lead-unrelated-1'), isNotNull);
        expect(controller.projectAgentTeamMembers, hasLength(2));
      },
    );

    testWidgets(
      'revoking an old worker ID alias invalidates cached panel roster even when canonical membership is unchanged, restoring report disambiguation',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final leadSession = SessionSummary.fromJson({
          'id': 'lead-alias-revoke-1',
          'agent': 'claude-code',
          'title': '别名撤回主控',
          'workspace_id': 'w1',
          'availability': 'readable',
          'archived': false,
          'sidechain': false,
        });
        final catalogWithAlias = _catalog([
          leadSession.json,
          {
            'id': 'w-rev-a111',
            'agent': 'codex',
            'availability': 'readable',
            'title': '同名任务',
            'orchestration': {
              'role': 'worker',
              'leadId': 'lead-alias-revoke-1',
            },
          },
          {
            'id': 'w-rev-b222',
            'indexedSessionId': 'legacy-rev-b',
            'agent': 'codex',
            'availability': 'readable',
            'title': '同名任务',
            'orchestration': {
              'role': 'worker',
              'leadId': 'lead-alias-revoke-1',
            },
          },
          {
            'id': 'other-unrelated-session',
            'agent': 'codex',
            'availability': 'readable',
            'title': '无关旧标题',
          },
        ]);
        final catalogTitleChangeKeepingAlias = _catalog([
          leadSession.json,
          {
            'id': 'w-rev-a111',
            'agent': 'codex',
            'availability': 'readable',
            'title': '同名任务',
            'orchestration': {
              'role': 'worker',
              'leadId': 'lead-alias-revoke-1',
            },
          },
          {
            'id': 'w-rev-b222',
            'indexedSessionId': 'legacy-rev-b',
            'agent': 'codex',
            'availability': 'readable',
            'title': '同名任务',
            'orchestration': {
              'role': 'worker',
              'leadId': 'lead-alias-revoke-1',
            },
          },
          {
            'id': 'other-unrelated-session',
            'agent': 'codex',
            'availability': 'readable',
            'title': '无关新标题',
          },
        ]);
        final catalogAliasRevokedSameMembership = _catalog([
          leadSession.json,
          {
            'id': 'w-rev-a111',
            'agent': 'codex',
            'availability': 'readable',
            'title': '同名任务',
            'orchestration': {
              'role': 'worker',
              'leadId': 'lead-alias-revoke-1',
            },
          },
          {
            'id': 'w-rev-b222',
            // Old alias legacy-rev-b revoked, while B remains assigned to the same Lead.
            'agent': 'codex',
            'availability': 'readable',
            'title': '同名任务',
            'orchestration': {
              'role': 'worker',
              'leadId': 'lead-alias-revoke-1',
            },
          },
          {
            'id': 'other-unrelated-session',
            'agent': 'codex',
            'availability': 'readable',
            'title': '无关新标题',
          },
        ]);

        // Panel roster references B by its old alias ID.
        final panelWithLegacyAlias = ProjectAgentStatus.fromJson({
          'capable': true,
          'lead': {
            'sessionId': 'lead-alias-revoke-1',
            'paused': false,
            'scope': {
              'workspaceIds': ['w1'],
              'policies': ['workspace-write-on-request'],
              'maxLanes': 10,
              'maxAutoTurns': 25,
              'approvals': <String>[],
              'answers': false,
            },
            'pendingReports': 0,
            'workers': [
              {
                'name': 'worker-1',
                'sessionId': 'w-rev-a111',
                'status': 'idle',
                'role': {
                  'label': '主审',
                  'description': '主审',
                  'updatedBy': 'user',
                  'updatedAt': '2026-12-08T01:00:00Z',
                },
              },
              {
                'name': 'worker-2',
                'sessionId': 'legacy-rev-b',
                'status': 'idle',
                'role': {
                  'label': '主审',
                  'description': '主审',
                  'updatedBy': 'user',
                  'updatedAt': '2026-12-08T01:00:00Z',
                },
              },
            ],
            'reviews': const [],
            'roleChanges': const [],
          },
        });

        final reportA = ConversationItem.fromJson({
          ..._reportItem([
            {
              'kind': 'turn-ended',
              'outcome': 'completed',
              'workerSessionId': 'w-rev-a111',
              'workerName': 'worker-1',
              'workerRoleLabel': '主审',
              'agent': 'codex',
              'reply': 'A 汇报',
              'occurredAt': '2026-12-08T02:00:00Z',
            },
          ]).json,
          'id': 'item-rev-a',
        });
        final reportB = ConversationItem.fromJson({
          ..._reportItem([
            {
              'kind': 'turn-ended',
              'outcome': 'completed',
              'workerSessionId': 'w-rev-b222',
              'workerName': 'worker-2',
              'workerRoleLabel': '主审',
              'agent': 'codex',
              'reply': 'B 汇报',
              'occurredAt': '2026-12-08T02:01:00Z',
            },
          ]).json,
          'id': 'item-rev-b',
        });

        late _ProductionFlowClient fakeClient;
        final realHost = HostRepository(
          MemorySecrets(),
          clientFactory: (connection, _, _) => fakeClient =
              _ProductionFlowClient(
                connection,
                catalogResponse: catalogWithAlias,
                pagesBySession: {
                  'lead-alias-revoke-1': ConversationEventPage.fromJson({
                    'events': [reportA.json, reportB.json],
                    'next_cursor': null,
                  }),
                },
                leadResponse: panelWithLegacyAlias,
              ),
        );
        addTearDown(realHost.dispose);
        await realHost.connect('https://alias-revoke.example.test', name: 'Mac');

        final controller = ConversationController(
          realHost,
          leadSession,
          loadHistory: true,
          watch: false,
        );
        addTearDown(controller.dispose);
        await controller.initialize();
        controller.updateProjectAgentStatus(panelWithLegacyAlias);
        expect(realHost.cachedProjectAgentStatus('lead-alias-revoke-1'), isNotNull);
        expect(controller.projectAgentTeamMembers, hasLength(2));

        // Ordinary unrelated title refresh keeping the alias preserves cache.
        final evidenceBeforeRevoke = realHost.visibleLeadCatalogEvidence(
          'lead-alias-revoke-1',
        );
        final identityBeforeRevoke = realHost.verifiedHostIdentity;
        fakeClient.catalogResponse = catalogTitleChangeKeepingAlias;
        await realHost.refresh();
        expect(realHost.cachedProjectAgentStatus('lead-alias-revoke-1'), isNotNull);
        expect(controller.projectAgentTeamMembers, hasLength(2));

        // Revoking B's old alias while A & B remain assigned to the same Lead
        // MUST invalidate the cached alias-based roster so body reports fall
        // back to page reports and disambiguate A with 'a111'.
        fakeClient.catalogResponse = catalogAliasRevokedSameMembership;
        await realHost.refresh();
        expect(realHost.cachedProjectAgentStatus('lead-alias-revoke-1'), isNull);
        expect(realHost.cachedProjectAgentMembers('lead-alias-revoke-1'), isNull);
        expect(controller.projectAgentTeamMembers, isNull);

        // A late in-flight GET that started before the alias was revoked must
        // also be rejected instead of re-caching the revoked alias.
        expect(
          controller.updateProjectAgentStatus(
            panelWithLegacyAlias,
            expectedIdentity: identityBeforeRevoke,
            requestCatalogEvidence: evidenceBeforeRevoke,
          ),
          isFalse,
        );
        expect(realHost.cachedProjectAgentStatus('lead-alias-revoke-1'), isNull);
        expect(controller.projectAgentTeamMembers, isNull);

        await tester.pumpWidget(
          _app(
            SingleChildScrollView(
              child: Column(
                children: [
                  WorkerReportCard(
                    item: reportA,
                    report: reportA.workerReports!,
                    controller: controller,
                  ),
                  WorkerReportCard(
                    item: reportB,
                    report: reportB.workerReports!,
                    controller: controller,
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text(' · a111'), findsOneWidget);
        expect(find.text(' · b222'), findsOneWidget);
      },
    );

    testWidgets(
      'rejected late roster GET during assignment sheet reconcile waits for verified follow-up GET and keeps outcome unconfirmed on failure',
      (tester) async {
        clearWorkerAssignmentCache();
        SharedPreferences.setMockInitialValues({});
        tester.view.physicalSize = const Size(430, 1200);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final leadSession = SessionSummary.fromJson({
          'id': 'lead-reconcile-drift',
          'agent': 'claude-code',
          'title': '指派核对竞态主控',
          'workspace_id': 'w1',
          'availability': 'readable',
          'archived': false,
          'sidechain': false,
        });

        ConversationCatalog makeCatalog({required bool w2Assigned}) =>
            _catalog([
              leadSession.json,
              {
                'id': 'w-1',
                'agent': 'codex',
                'availability': 'readable',
                'title': '成员一',
                'orchestration': {
                  'role': 'worker',
                  'leadId': 'lead-reconcile-drift',
                },
              },
              {
                'id': 'w-2',
                'agent': 'codex',
                'availability': 'readable',
                'title': '成员二',
                if (w2Assigned)
                  'orchestration': {
                    'role': 'worker',
                    'leadId': 'lead-reconcile-drift',
                  },
              },
              {
                'id': 'w-3',
                'agent': 'codex',
                'availability': 'readable',
                'title': '成员三',
              },
            ]);

        ProjectAgentStatus makeStatus(List<String> workerIds) =>
            ProjectAgentStatus.fromJson({
              'capable': true,
              'lead': {
                'sessionId': 'lead-reconcile-drift',
                'paused': false,
                'scope': {
                  'workspaceIds': ['w1'],
                  'policies': ['workspace-write-on-request'],
                  'maxLanes': 10,
                  'maxAutoTurns': 25,
                  'approvals': <String>[],
                  'answers': false,
                },
                'pendingReports': 0,
                'workers': [
                  for (var i = 0; i < workerIds.length; i++)
                    {
                      'name': 'worker-${i + 1}',
                      'sessionId': workerIds[i],
                      'status': 'idle',
                      'title': '成员 ${i + 1}',
                    },
                ],
                'reviews': const [],
                'roleChanges': const [],
              },
            });

        ProjectAgentAssignmentOptions makeOptions(List<String> candidateIds) =>
            ProjectAgentAssignmentOptions.fromJson({
              'capable': true,
              'remaining': 10,
              'eligibility': {
                'executionSide': 'agentkib',
                'availability': {'available': true},
                'toolsReady': true,
              },
              'candidates': [
                for (final id in candidateIds)
                  {'sessionId': id, 'reason': null, 'agent': 'codex'},
              ],
            });

        var leadCalls = 0;
        final reconcileStaleLead = Completer<ProjectAgentStatus>();
        final reconcileFollowUpLead = Completer<ProjectAgentStatus>();
        var optionsCalls = 0;
        final reconcileOptions = Completer<ProjectAgentAssignmentOptions>();
        var assignPosts = 0;

        late _ProductionFlowClient fakeClient;
        final realHost = HostRepository(
          MemorySecrets(),
          clientFactory: (connection, _, _) => fakeClient =
              _ProductionFlowClient(
                connection,
                catalogResponse: makeCatalog(w2Assigned: false),
                pagesBySession: const {},
                leadResponse: makeStatus(['w-1']),
                onProjectAgent: (_) {
                  leadCalls++;
                  if (leadCalls <= 2) {
                    return Future.value(makeStatus(['w-1']));
                  }
                  if (leadCalls == 3) {
                    return reconcileStaleLead.future;
                  }
                  return reconcileFollowUpLead.future;
                },
                onProjectAgentAssignmentOptions: (_) {
                  optionsCalls++;
                  if (optionsCalls == 1) {
                    return Future.value(makeOptions(['w-2', 'w-3']));
                  }
                  return reconcileOptions.future;
                },
                onAssignProjectAgentWorkers: (_, _) async {
                  assignPosts++;
                  throw ApiException(
                    'request_failed',
                    controlOutcome: AgentKibRemoteContract
                        .remoteControlOutcomes['unknown']!,
                  );
                },
              )..identity = Access.fromJson({
                ...approvedAccess().json,
                'projectAgentAssignmentVersion': 1,
                'device': {
                  ...jsonObject(approvedAccess().json['device']),
                  'accessMode': 'full',
                  'send': true,
                  'manage': true,
                  'advancedControl': true,
                  'approve': true,
                  'settings': true,
                },
              }),
        );
        addTearDown(realHost.dispose);
        await realHost.connect('https://reconcile-drift.example.test', name: 'Mac');

        final controller = ConversationController(
          realHost,
          leadSession,
          loadHistory: false,
          watch: false,
        );
        addTearDown(controller.dispose);

        await tester.pumpWidget(
          MaterialApp(
            locale: const Locale('zh'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: buildAppTheme(Brightness.light),
            builder: (_, child) => LiquidGlassTheme(
              data: const LiquidGlassThemeData(
                reduceTransparency: true,
                reduceMotion: true,
              ),
              child: child!,
            ),
            home: ProjectAgentScreen(controller: controller),
          ),
        );
        await tester.pumpAndSettle();
        expect(leadCalls, 1);

        final assignEntry = find.byKey(
          const ValueKey('project-agent-assign-workers'),
        );
        await tester.scrollUntilVisible(
          assignEntry,
          240,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(assignEntry);
        await tester.pumpAndSettle();
        expect(leadCalls, 2);

        // Select w-2 and confirm -> outcome_unknown starts _reconcile (lead GET #3 + options GET #2).
        await tester.tap(find.byKey(const ValueKey('assign-worker-row-w-2')));
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('assign-workers-confirm')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        expect(assignPosts, 1);
        expect(leadCalls, 3);
        expect(optionsCalls, 2);
        expect(find.byKey(const ValueKey('assign-workers-unknown')), findsOneWidget);

        // While GET #3 is in flight, catalog refreshes confirming w-2 IS now assigned.
        fakeClient.catalogResponse = makeCatalog(w2Assigned: true);
        await realHost.refresh();

        // Release options GET #2 AND stale lead GET #3 (still [w-1]), while HOLDING follow-up GET #4.
        reconcileOptions.complete(makeOptions(['w-3']));
        reconcileStaleLead.complete(makeStatus(['w-1']));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        // Follow-up GET #4 was started, and while it is still pending the sheet
        // MUST NOT clear outcome-unknown or unlock candidate selection with stale _status!
        expect(leadCalls, 4);
        expect(
          find.byKey(const ValueKey('assign-workers-unknown')),
          findsOneWidget,
        );
        expect(
          tester
              .widget<InkWell>(
                find.byKey(const ValueKey('assign-worker-row-w-3')),
              )
              .onTap,
          isNull,
        );

        // Failing follow-up GET #4 MUST keep outcome-unknown active so the user
        // cannot treat the stale roster as confirmed.
        reconcileFollowUpLead.completeError(
          const ApiException('operation_busy', statusCode: 409),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        expect(
          find.byKey(const ValueKey('assign-workers-unknown')),
          findsOneWidget,
        );
        expect(
          tester
              .widget<InkWell>(
                find.byKey(const ValueKey('assign-worker-row-w-3')),
              )
              .onTap,
          isNull,
        );

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      'superseded older roster GET during assignment sheet reconcile waits for newer GET instead of returning stale response',
      (tester) async {
        clearWorkerAssignmentCache();
        SharedPreferences.setMockInitialValues({});
        tester.view.physicalSize = const Size(430, 1200);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final leadSession = SessionSummary.fromJson({
          'id': 'lead-reconcile-superseded',
          'agent': 'claude-code',
          'title': '超越读请求主控',
          'workspace_id': 'w1',
          'availability': 'readable',
          'archived': false,
          'sidechain': false,
        });
        final catalog = _catalog([
          leadSession.json,
          {
            'id': 'w-1',
            'agent': 'codex',
            'availability': 'readable',
            'title': '成员一',
            'orchestration': {
              'role': 'worker',
              'leadId': 'lead-reconcile-superseded',
            },
          },
          {
            'id': 'w-2',
            'agent': 'codex',
            'availability': 'readable',
            'title': '成员二',
          },
          {
            'id': 'w-3',
            'agent': 'codex',
            'availability': 'readable',
            'title': '成员三',
          },
        ]);

        ProjectAgentStatus makeStatus(List<String> workerIds) =>
            ProjectAgentStatus.fromJson({
              'capable': true,
              'lead': {
                'sessionId': 'lead-reconcile-superseded',
                'paused': false,
                'scope': {
                  'workspaceIds': ['w1'],
                  'policies': ['workspace-write-on-request'],
                  'maxLanes': 10,
                  'maxAutoTurns': 25,
                  'approvals': <String>[],
                  'answers': false,
                },
                'pendingReports': 0,
                'workers': [
                  for (var i = 0; i < workerIds.length; i++)
                    {
                      'name': 'worker-${i + 1}',
                      'sessionId': workerIds[i],
                      'status': 'idle',
                      'title': '成员 ${i + 1}',
                    },
                ],
                'reviews': const [],
                'roleChanges': const [],
              },
            });

        ProjectAgentAssignmentOptions makeOptions(List<String> candidateIds) =>
            ProjectAgentAssignmentOptions.fromJson({
              'capable': true,
              'remaining': 10,
              'eligibility': {
                'executionSide': 'agentkib',
                'availability': {'available': true},
                'toolsReady': true,
              },
              'candidates': [
                for (final id in candidateIds)
                  {'sessionId': id, 'reason': null, 'agent': 'codex'},
              ],
            });

        var leadCalls = 0;
        final reconcileOlderLead = Completer<ProjectAgentStatus>();
        final newerPollLead = Completer<ProjectAgentStatus>();
        var optionsCalls = 0;
        final reconcileOptions = Completer<ProjectAgentAssignmentOptions>();

        final realHost = HostRepository(
          MemorySecrets(),
          clientFactory: (connection, _, _) => _ProductionFlowClient(
            connection,
            catalogResponse: catalog,
            pagesBySession: const {},
            leadResponse: makeStatus(['w-1']),
            onProjectAgent: (_) {
              leadCalls++;
              if (leadCalls <= 2) {
                return Future.value(makeStatus(['w-1']));
              }
              if (leadCalls == 3) {
                return reconcileOlderLead.future;
              }
              return newerPollLead.future;
            },
            onProjectAgentAssignmentOptions: (_) {
              optionsCalls++;
              if (optionsCalls == 1) {
                return Future.value(makeOptions(['w-2', 'w-3']));
              }
              return reconcileOptions.future;
            },
            onAssignProjectAgentWorkers: (_, _) async {
              throw ApiException(
                'request_failed',
                controlOutcome:
                    AgentKibRemoteContract.remoteControlOutcomes['unknown']!,
              );
            },
          )..identity = Access.fromJson({
            ...approvedAccess().json,
            'projectAgentAssignmentVersion': 1,
            'device': {
              ...jsonObject(approvedAccess().json['device']),
              'accessMode': 'full',
              'send': true,
              'manage': true,
              'advancedControl': true,
              'approve': true,
              'settings': true,
            },
          }),
        );
        addTearDown(realHost.dispose);
        await realHost.connect('https://reconcile-superseded.example.test', name: 'Mac');

        final controller = ConversationController(
          realHost,
          leadSession,
          loadHistory: false,
          watch: false,
        );
        addTearDown(controller.dispose);

        await tester.pumpWidget(
          MaterialApp(
            locale: const Locale('zh'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: buildAppTheme(Brightness.light),
            builder: (_, child) => LiquidGlassTheme(
              data: const LiquidGlassThemeData(
                reduceTransparency: true,
                reduceMotion: true,
              ),
              child: child!,
            ),
            home: ProjectAgentScreen(controller: controller),
          ),
        );
        await tester.pumpAndSettle();

        final assignEntry = find.byKey(
          const ValueKey('project-agent-assign-workers'),
        );
        await tester.scrollUntilVisible(
          assignEntry,
          240,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(assignEntry);
        await tester.pumpAndSettle();

        // Trigger outcome_unknown -> starts _reconcile (lead GET #3 + options GET #2).
        await tester.tap(find.byKey(const ValueKey('assign-worker-row-w-2')));
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('assign-workers-confirm')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(leadCalls, 3);

        // Advance 5 seconds so parent's periodic timer issues a newer lead GET #4
        // superseding GET #3, while GET #4 remains in flight.
        await tester.pump(const Duration(seconds: 5));
        await tester.pump();
        expect(leadCalls, 4);

        // Complete options GET #2 and the SUPERSEDED older GET #3 with stale [w-1].
        reconcileOptions.complete(makeOptions(['w-3']));
        reconcileOlderLead.complete(makeStatus(['w-1']));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        // While newer GET #4 is still pending, superseded GET #3 MUST NOT
        // return its stale payload to clear outcome-unknown!
        expect(
          find.byKey(const ValueKey('assign-workers-unknown')),
          findsOneWidget,
        );
        expect(
          tester
              .widget<InkWell>(
                find.byKey(const ValueKey('assign-worker-row-w-3')),
              )
              .onTap,
          isNull,
        );

        // Once newer GET #4 completes with the verified fresh roster, reconcile
        // clears outcome-unknown and unlocks candidate selection.
        newerPollLead.complete(makeStatus(['w-1', 'w-2']));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('assign-workers-unknown')),
          findsNothing,
        );
        expect(
          tester
              .widget<InkWell>(
                find.byKey(const ValueKey('assign-worker-row-w-3')),
              )
              .onTap,
          isNotNull,
        );

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      'superseded older reconcile GET does not clear outcome-unknown with a newer GET status invalidated by subsequent catalog drift',
      (tester) async {
        clearWorkerAssignmentCache();
        SharedPreferences.setMockInitialValues({});
        tester.view.physicalSize = const Size(430, 1200);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final leadSession = SessionSummary.fromJson({
          'id': 'lead-reconcile-invalidated-b',
          'agent': 'claude-code',
          'title': '失效新读回包主控',
          'workspace_id': 'w1',
          'availability': 'readable',
          'archived': false,
          'sidechain': false,
        });

        ConversationCatalog makeCatalog({required bool w2Assigned}) =>
            _catalog([
              leadSession.json,
              {
                'id': 'w-1',
                'agent': 'codex',
                'availability': 'readable',
                'title': '成员一',
                'orchestration': {
                  'role': 'worker',
                  'leadId': 'lead-reconcile-invalidated-b',
                },
              },
              {
                'id': 'w-2',
                'agent': 'codex',
                'availability': 'readable',
                'title': '成员二',
                if (w2Assigned)
                  'orchestration': {
                    'role': 'worker',
                    'leadId': 'lead-reconcile-invalidated-b',
                  },
              },
              {
                'id': 'w-3',
                'agent': 'codex',
                'availability': 'readable',
                'title': '成员三',
              },
            ]);

        ProjectAgentStatus makeStatus(List<String> workerIds) =>
            ProjectAgentStatus.fromJson({
              'capable': true,
              'lead': {
                'sessionId': 'lead-reconcile-invalidated-b',
                'paused': false,
                'scope': {
                  'workspaceIds': ['w1'],
                  'policies': ['workspace-write-on-request'],
                  'maxLanes': 10,
                  'maxAutoTurns': 25,
                  'approvals': <String>[],
                  'answers': false,
                },
                'pendingReports': 0,
                'workers': [
                  for (var i = 0; i < workerIds.length; i++)
                    {
                      'name': 'worker-${i + 1}',
                      'sessionId': workerIds[i],
                      'status': 'idle',
                      'title': '成员 ${i + 1}',
                    },
                ],
                'reviews': const [],
                'roleChanges': const [],
              },
            });

        ProjectAgentAssignmentOptions makeOptions(List<String> candidateIds) =>
            ProjectAgentAssignmentOptions.fromJson({
              'capable': true,
              'remaining': 10,
              'eligibility': {
                'executionSide': 'agentkib',
                'availability': {'available': true},
                'toolsReady': true,
              },
              'candidates': [
                for (final id in candidateIds)
                  {'sessionId': id, 'reason': null, 'agent': 'codex'},
              ],
            });

        var leadCalls = 0;
        final reconcileGetA = Completer<ProjectAgentStatus>();
        final periodicGetB = Completer<ProjectAgentStatus>();
        var optionsCalls = 0;
        final reconcileOptions = Completer<ProjectAgentAssignmentOptions>();

        late _ProductionFlowClient fakeClient;
        final realHost = HostRepository(
          MemorySecrets(),
          clientFactory: (connection, _, _) => fakeClient =
              _ProductionFlowClient(
                connection,
                catalogResponse: makeCatalog(w2Assigned: false),
                pagesBySession: const {},
                leadResponse: makeStatus(['w-1']),
                onProjectAgent: (_) {
                  leadCalls++;
                  if (leadCalls <= 2) {
                    return Future.value(makeStatus(['w-1']));
                  }
                  if (leadCalls == 3) {
                    return reconcileGetA.future;
                  }
                  return periodicGetB.future;
                },
                onProjectAgentAssignmentOptions: (_) {
                  optionsCalls++;
                  if (optionsCalls == 1) {
                    return Future.value(makeOptions(['w-2', 'w-3']));
                  }
                  return reconcileOptions.future;
                },
                onAssignProjectAgentWorkers: (_, _) async {
                  throw ApiException(
                    'request_failed',
                    controlOutcome: AgentKibRemoteContract
                        .remoteControlOutcomes['unknown']!,
                  );
                },
              )..identity = Access.fromJson({
                ...approvedAccess().json,
                'projectAgentAssignmentVersion': 1,
                'device': {
                  ...jsonObject(approvedAccess().json['device']),
                  'accessMode': 'full',
                  'send': true,
                  'manage': true,
                  'advancedControl': true,
                  'approve': true,
                  'settings': true,
                },
              }),
        );
        addTearDown(realHost.dispose);
        await realHost.connect(
          'https://reconcile-invalidated-b.example.test',
          name: 'Mac',
        );

        final controller = ConversationController(
          realHost,
          leadSession,
          loadHistory: false,
          watch: false,
        );
        addTearDown(controller.dispose);

        await tester.pumpWidget(
          MaterialApp(
            locale: const Locale('zh'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: buildAppTheme(Brightness.light),
            builder: (_, child) => LiquidGlassTheme(
              data: const LiquidGlassThemeData(
                reduceTransparency: true,
                reduceMotion: true,
              ),
              child: child!,
            ),
            home: ProjectAgentScreen(controller: controller),
          ),
        );
        await tester.pumpAndSettle();

        final assignEntry = find.byKey(
          const ValueKey('project-agent-assign-workers'),
        );
        await tester.scrollUntilVisible(
          assignEntry,
          240,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(assignEntry);
        await tester.pumpAndSettle();

        // Trigger outcome_unknown -> starts reconcile GET A (lead #3) + options (#2).
        await tester.tap(find.byKey(const ValueKey('assign-worker-row-w-2')));
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('assign-workers-confirm')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(leadCalls, 3);

        // Advance 5s -> periodic GET B (lead #4) starts and completes FIRST with
        // stale [w-1] BEFORE catalog updates.
        await tester.pump(const Duration(seconds: 5));
        await tester.pump();
        expect(leadCalls, 4);
        periodicGetB.complete(makeStatus(['w-1']));
        await tester.pump();
        await tester.pump();
        expect(
          realHost.cachedProjectAgentStatus('lead-reconcile-invalidated-b'),
          isNotNull,
        );

        // Now catalog updates confirming w-2 is assigned -> repository cache
        // invalidates GET B's stale roster.
        fakeClient.catalogResponse = makeCatalog(w2Assigned: true);
        await realHost.refresh();
        expect(
          realHost.cachedProjectAgentStatus('lead-reconcile-invalidated-b'),
          isNull,
        );

        // Release older GET A and options GET -> GET A MUST NOT hand GET B's
        // already-invalidated status back to WorkerAssignmentSheet to clear
        // outcome-unknown!
        reconcileOptions.complete(makeOptions(['w-3']));
        reconcileGetA.complete(makeStatus(['w-1']));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        expect(
          find.byKey(const ValueKey('assign-workers-unknown')),
          findsOneWidget,
        );
        expect(
          tester
              .widget<InkWell>(
                find.byKey(const ValueKey('assign-worker-row-w-3')),
              )
              .onTap,
          isNull,
        );

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    test(
      'unrelated session alias change during GET preserves confirmed roster ahead of catalog, while relevant alias revocation or rebind still rejects it',
      () async {
        final leadSession = SessionSummary.fromJson({
          'id': 'lead-unrel-alias',
          'agent': 'claude-code',
          'title': '无关别名变更主控',
          'workspace_id': 'w1',
          'availability': 'readable',
          'archived': false,
          'sidechain': false,
        });

        ConversationCatalog makeCatalog({
          required String otherAlias,
          String? bAlias,
          String? cAlias,
        }) => _catalog([
          leadSession.json,
          {
            'id': 'w-unrel-a',
            'agent': 'codex',
            'availability': 'readable',
            'title': '成员 A',
            'orchestration': {
              'role': 'worker',
              'leadId': 'lead-unrel-alias',
            },
          },
          {
            'id': 'w-unrel-b',
            'indexedSessionId': ?bAlias,
            'agent': 'codex',
            'availability': 'readable',
            'title': '成员 B',
            // Catalog has not caught up to B's orchestration yet while B is readable.
          },
          {
            'id': 'w-unrel-c',
            'indexedSessionId': ?cAlias,
            'agent': 'codex',
            'availability': 'readable',
            'title': '其他会话 C',
          },
          {
            'id': 'other-non-member',
            'indexedSessionId': otherAlias,
            'agent': 'codex',
            'availability': 'readable',
            'title': '无关会话',
          },
        ]);

        ProjectAgentStatus makeRoster(String bId) => ProjectAgentStatus.fromJson({
          'capable': true,
          'lead': {
            'sessionId': 'lead-unrel-alias',
            'paused': false,
            'scope': {
              'workspaceIds': ['w1'],
              'policies': ['workspace-write-on-request'],
              'maxLanes': 10,
              'maxAutoTurns': 25,
              'approvals': <String>[],
              'answers': false,
            },
            'pendingReports': 0,
            'workers': [
              {
                'name': 'worker-1',
                'sessionId': 'w-unrel-a',
                'status': 'idle',
              },
              {
                'name': 'worker-2',
                'sessionId': bId,
                'status': 'idle',
              },
            ],
            'reviews': const [],
            'roleChanges': const [],
          },
        });

        final confirmedCanonicalAB = makeRoster('w-unrel-b');
        final confirmedAliasAB = makeRoster('legacy-rel-b');

        late _ProductionFlowClient fakeClient;
        final realHost = HostRepository(
          MemorySecrets(),
          clientFactory: (connection, _, _) => fakeClient =
              _ProductionFlowClient(
                connection,
                catalogResponse: makeCatalog(
                  otherAlias: 'other-alias-v1',
                  bAlias: 'legacy-rel-b',
                ),
                pagesBySession: const {},
                leadResponse: confirmedCanonicalAB,
              ),
        );
        addTearDown(realHost.dispose);
        await realHost.connect('https://unrelated-alias.example.test', name: 'Mac');

        final controller = ConversationController(
          realHost,
          leadSession,
          loadHistory: false,
          watch: false,
        );
        addTearDown(controller.dispose);

        // 1. Seed confirmed roster A+B ahead of catalog (catalog only marks A).
        expect(controller.updateProjectAgentStatus(confirmedCanonicalAB), isTrue);
        expect(realHost.cachedProjectAgentStatus('lead-unrel-alias'), isNotNull);

        // Snapshot evidence at GET start, then change ONLY an unrelated session's alias.
        final evidenceBeforeOtherAlias = realHost.visibleLeadCatalogEvidence(
          'lead-unrel-alias',
        );
        final identity = realHost.verifiedHostIdentity;
        fakeClient.catalogResponse = makeCatalog(
          otherAlias: 'other-alias-v2',
          bAlias: 'legacy-rel-b',
        );
        await realHost.refresh();

        // Unrelated non-member alias change MUST NOT reject or evict confirmed A+B!
        expect(
          controller.updateProjectAgentStatus(
            confirmedCanonicalAB,
            expectedIdentity: identity,
            requestCatalogEvidence: evidenceBeforeOtherAlias,
          ),
          isTrue,
        );
        expect(realHost.cachedProjectAgentStatus('lead-unrel-alias'), isNotNull);
        expect(controller.projectAgentTeamMembers, hasLength(2));

        // 2. Relevant alias revocation during GET STILL rejects and invalidates cache.
        final evidenceBeforeRevoke = realHost.visibleLeadCatalogEvidence(
          'lead-unrel-alias',
        );
        fakeClient.catalogResponse = makeCatalog(
          otherAlias: 'other-alias-v2',
          bAlias: null,
        );
        await realHost.refresh();
        expect(
          controller.updateProjectAgentStatus(
            confirmedAliasAB,
            expectedIdentity: identity,
            requestCatalogEvidence: evidenceBeforeRevoke,
          ),
          isFalse,
        );
        expect(realHost.cachedProjectAgentStatus('lead-unrel-alias'), isNull);

        // 3. Relevant alias rebind (legacy-rel-b moved from B to C) during GET
        //    STILL rejects and invalidates cache.
        fakeClient.catalogResponse = makeCatalog(
          otherAlias: 'other-alias-v2',
          bAlias: 'legacy-rel-b',
        );
        await realHost.refresh();
        final evidenceBeforeRebind = realHost.visibleLeadCatalogEvidence(
          'lead-unrel-alias',
        );
        fakeClient.catalogResponse = makeCatalog(
          otherAlias: 'other-alias-v2',
          bAlias: null,
          cAlias: 'legacy-rel-b',
        );
        await realHost.refresh();
        expect(
          controller.updateProjectAgentStatus(
            confirmedAliasAB,
            expectedIdentity: identity,
            requestCatalogEvidence: evidenceBeforeRebind,
          ),
          isFalse,
        );
        expect(realHost.cachedProjectAgentStatus('lead-unrel-alias'), isNull);
      },
    );
  });
}

class _ProductionFlowClient extends FakeHostClient {
  _ProductionFlowClient(
    super.connection, {
    required this.catalogResponse,
    required this.pagesBySession,
    required this.leadResponse,
    this.onProjectAgent,
    this.onProjectAgentAssignmentOptions,
    this.onAssignProjectAgentWorkers,
  });

  ConversationCatalog catalogResponse;
  final Map<String, ConversationEventPage> pagesBySession;
  ProjectAgentStatus leadResponse;
  final Future<ProjectAgentStatus> Function(String sessionId)? onProjectAgent;
  final Future<ProjectAgentAssignmentOptions> Function(String sessionId)?
  onProjectAgentAssignmentOptions;
  final Future<ProjectAgentAssignWorkersResult> Function(
    String sessionId,
    List<String> workers,
  )?
  onAssignProjectAgentWorkers;

  @override
  Future<ConversationCatalog> catalog({
    int? limit,
    int? perWorkspaceLimit,
  }) async => catalogResponse;

  @override
  Future<ConversationEventPage> events(
    String sessionId, {
    String? cursor,
    int limit = 50,
  }) async =>
      pagesBySession[sessionId] ??
      ConversationEventPage.fromJson({'events': const [], 'next_cursor': null});

  @override
  Future<ProjectAgentStatus> projectAgent(String sessionId) async =>
      onProjectAgent != null ? onProjectAgent!(sessionId) : leadResponse;

  @override
  Future<ProjectAgentAssignmentOptions> projectAgentAssignmentOptions(
    String sessionId,
  ) async => onProjectAgentAssignmentOptions != null
      ? onProjectAgentAssignmentOptions!(sessionId)
      : super.projectAgentAssignmentOptions(sessionId);

  @override
  Future<ProjectAgentAssignWorkersResult> assignProjectAgentWorkers(
    String sessionId,
    List<String> workers,
  ) async => onAssignProjectAgentWorkers != null
      ? onAssignProjectAgentWorkers!(sessionId, workers)
      : super.assignProjectAgentWorkers(sessionId, workers);
}

class _CatalogFakeClient extends FakeHostClient {
  _CatalogFakeClient(
    super.connection, {
    required this.catalogResponse,
    required this.leadResponse,
  });

  ConversationCatalog catalogResponse;
  ProjectAgentStatus leadResponse;

  @override
  Future<ConversationCatalog> catalog({
    int? limit,
    int? perWorkspaceLimit,
  }) async => catalogResponse;

  @override
  Future<ProjectAgentStatus> projectAgent(String sessionId) async =>
      leadResponse;
}
