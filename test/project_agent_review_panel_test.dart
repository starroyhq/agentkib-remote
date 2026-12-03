import 'dart:convert';
import 'dart:io';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/conversations/project_agent_review_panel.dart';
import 'package:agentkib_remote/l10n/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

// Mirrored from the desktop contract fixture at blob 6c621ded61e2e4a709ceeb827a0e37dd8555e7e8.
final _fixture = jsonObject(
  jsonDecode(
    File('test/fixtures/project-agent-reviews.json').readAsStringSync(),
  ),
);
ProjectAgent _lead(String key) =>
    ProjectAgentStatus.fromJson(jsonObject(_fixture[key])).lead!;

Widget _app(Widget child, {Locale locale = const Locale('en')}) => MaterialApp(
  locale: locale,
  supportedLocales: AppLocalizations.supportedLocales,
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  home: Scaffold(body: SingleChildScrollView(child: child)),
);

void main() {
  test('reads current and legacy overview and handles ambiguous names', () {
    expect(_lead('legacy').reviews, isEmpty);
    expect(_lead('legacy').notice, isNull);
    expect(_lead('current').reviews, hasLength(4));
    final noIds = _lead('withoutParticipantIds');
    expect(
      ProjectAgentReviewProjection(noIds).workerBadges.keys,
      unorderedEquals(['author', 'reviewer']),
    );
    final duplicate = ProjectAgent.fromJson({
      ...noIds.json,
      'workers': [
        ...noIds.json['workers']! as List,
        {'name': noIds.reviews.first.author, 'sessionId': 'other'},
      ],
      'reviews': [
        ...noIds.json['reviews']! as List,
        {'status': 'unrecognized'},
      ],
    });
    expect(duplicate.reviews, hasLength(noIds.reviews.length));
    expect(ProjectAgentReviewProjection(duplicate).workerBadges.keys, [
      'reviewer',
    ]);
  });

  testWidgets('five oldest loops, then more, use explicit participant IDs', (
    tester,
  ) async {
    final lead = _lead('current');
    final source = lead.reviews.first.json;
    final rows = ProjectAgentReviewProjection(
      ProjectAgent.fromJson({
        ...lead.json,
        'reviews': [
          for (var i = 6; i > 0; i--)
            {
              ...source,
              'exchange': 'x-$i',
              'status': 'paused',
              'subject': 'Review item $i',
              'round': 0,
              'author': 'Renamed Worker',
              'createdAt': '2026-12-02T10:00:0${i}Z',
            },
        ],
      }),
    ).rows;
    String? opened;
    await tester.pumpWidget(
      _app(ProjectAgentReviews(rows: rows, open: (id) => opened = id)),
    );
    expect(find.text('Review item 1'), findsOneWidget);
    expect(find.text('Review item 6'), findsNothing);
    expect(find.text('0/3'), findsNothing);
    await tester.tap(find.text('Renamed Worker').first);
    expect(opened, 'author');
    await tester.tap(find.text('1 more'));
    await tester.pump();
    expect(find.text('Review item 6'), findsOneWidget);
  });

  testWidgets('Japanese active and passive labels are distinct', (
    tester,
  ) async {
    final lead = _lead('current');
    final projection = ProjectAgentReviewProjection(
      ProjectAgent.fromJson({
        ...lead.json,
        'reviews': [lead.reviews.first.json],
      }),
    );
    await tester.pumpWidget(
      _app(
        Builder(
          builder: (context) {
            final strings = AppLocalizations.of(context);
            return Column(
              children: [
                for (final badge in projection.workerBadges.values)
                  Text(badge.label(strings)),
              ],
            );
          },
        ),
        locale: const Locale('ja'),
      ),
    );
    expect(find.text('レビュー中'), findsOneWidget);
    expect(find.text('レビューループ'), findsOneWidget);
  });

  testWidgets('notice expands and expires without leaving space', (
    tester,
  ) async {
    var now = DateTime.utc(2026, 12, 2, 10);
    final text = List.filled(24, 'Confirm the review checklist.').join(' ');
    final lead = ProjectAgent.fromJson({
      'notice': {
        'text': text,
        'expiresAt': now
            .add(const Duration(seconds: 10))
            .millisecondsSinceEpoch,
      },
    });
    const key = ValueKey('notice');
    await tester.pumpWidget(
      _app(
        ProjectAgentNoticeRow(key: key, notice: lead.notice, now: () => now),
      ),
    );
    expect(find.text('Ending soon'), findsOneWidget);
    expect(tester.widget<Text>(find.text(text)).maxLines, 2);
    await tester.tap(find.text(text));
    await tester.pump();
    expect(tester.widget<Text>(find.text(text)).maxLines, isNull);
    now = now.add(const Duration(seconds: 10));
    await tester.pump(const Duration(seconds: 10));
    expect(find.text(text), findsNothing);
    expect(tester.getSize(find.byKey(key)).height, 0);
  });
}
