import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import 'diagnostic_strings.dart';
import 'diagnostics.dart';

enum DiagnosticShareOutcome { completed, cancelled, unconfirmed }

typedef DiagnosticShare =
    Future<DiagnosticShareOutcome> Function(String document, Rect origin);

class DiagnosticsScreen extends ConsumerStatefulWidget {
  const DiagnosticsScreen({super.key, this.share});
  final DiagnosticShare? share;

  @override
  ConsumerState<DiagnosticsScreen> createState() => _DiagnosticsScreenState();
}

class _DiagnosticsScreenState extends ConsumerState<DiagnosticsScreen> {
  bool _exporting = false;

  Future<void> _export(AppDiagnostics log, BuildContext buttonContext) async {
    if (_exporting) return;
    final generation = log.generation;
    final document = log.exportJson();
    final renderBox = buttonContext.findRenderObject() as RenderBox?;
    if (renderBox == null || !renderBox.hasSize) return;
    final origin = renderBox.localToGlobal(Offset.zero) & renderBox.size;
    bool current() => mounted && generation == log.generation;
    setState(() => _exporting = true);
    try {
      final outcome =
          await (widget.share?.call(document, origin) ??
              _share(document, origin, current));
      if (!mounted ||
          generation != log.generation ||
          outcome == DiagnosticShareOutcome.cancelled) {
        return;
      }
      final s = DiagnosticStrings.of(context);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            s(
              outcome == DiagnosticShareOutcome.completed
                  ? 'diagnosticExportDone'
                  : 'diagnosticExportOpened',
            ),
          ),
        ),
      );
    } catch (error) {
      if (!mounted || generation != log.generation) return;
      log.recordError(error, source: DiagnosticErrorSource.export);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            DiagnosticStrings.of(context)('diagnosticExportFailed'),
          ),
        ),
      );
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  Future<DiagnosticShareOutcome> _share(
    String document,
    Rect origin,
    bool Function() current,
  ) async {
    final directory = await (await getTemporaryDirectory()).createTemp(
      'agentkib-diagnostics-',
    );
    try {
      if (!current()) return DiagnosticShareOutcome.cancelled;
      final file = File('${directory.path}/agentkib-diagnostics.json');
      await file.writeAsString(document, flush: true);
      if (!current()) return DiagnosticShareOutcome.cancelled;
      final result = await SharePlus.instance.share(
        ShareParams(
          files: [XFile(file.path, mimeType: 'application/json')],
          sharePositionOrigin: origin,
        ),
      );
      return switch (result.status) {
        ShareResultStatus.success => DiagnosticShareOutcome.completed,
        ShareResultStatus.dismissed => DiagnosticShareOutcome.cancelled,
        ShareResultStatus.unavailable => DiagnosticShareOutcome.unconfirmed,
      };
    } finally {
      await directory.delete(recursive: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final log = ref.watch(diagnosticsProvider),
        s = DiagnosticStrings.of(context);
    return Scaffold(
      appBar: LiquidGlassNavigationBar(
        title: s('diagnostics'),
        leading: [
          LiquidGlassAction(
            id: 'back',
            label: MaterialLocalizations.of(context).backButtonTooltip,
            icon: Icons.chevron_left,
            sfSymbol: 'chevron.left',
            onPressed: () => Navigator.pop(context),
          ),
        ],
      ),
      body: ListenableBuilder(
        listenable: log,
        builder: (context, _) {
          final snapshot = log.snapshot(), build = log.buildInfo;
          final events = (snapshot['events'] as List)
              .cast<Map<String, dynamic>>();
          return ListView(
            padding: const EdgeInsets.fromLTRB(24, 16, 24, 36),
            children: [
              Text(s('diagnosticHint')),
              const SizedBox(height: 20),
              Builder(
                builder: (buttonContext) => LiquidGlassButton(
                  key: const Key('export-diagnostics'),
                  label: s('exportDiagnostics'),
                  icon: Icons.ios_share,
                  sfSymbol: 'square.and.arrow.up',
                  loading: _exporting,
                  onPressed: _exporting
                      ? null
                      : () => _export(log, buttonContext),
                ),
              ),
              const SizedBox(height: 24),
              Text(
                s('buildInformation'),
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 12),
              _metadata(
                s('appVersion'),
                '${build.appVersion} (${build.buildNumber})',
              ),
              _metadata(
                s('systemVersion'),
                '${build.system.name} ${build.systemVersion}',
              ),
              _metadata(s('appSha'), build.appSha),
              _metadata(s('componentSha'), build.componentSha),
              _metadata(s('buildEnvironment'), s(build.environment.name)),
              _metadata(s('buildMode'), s(build.mode.name)),
              const SizedBox(height: 20),
              ExpansionTile(
                key: const Key('diagnostics-preview'),
                tilePadding: EdgeInsets.zero,
                title: Text(s('previewDiagnostics')),
                children: [
                  SelectableText(
                    log.exportJson(),
                    style: const TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 12,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 20),
              Wrap(
                spacing: 12,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    '${s('recentEvents')} (${log.length}/${AppDiagnostics.capacity})',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  TextButton(
                    onPressed: _exporting || log.length == 0 ? null : log.clear,
                    child: Text(s('clearDiagnostics')),
                  ),
                ],
              ),
              if (events.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 16),
                  child: Text(s('noDiagnostics')),
                ),
              for (final event in events.reversed)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(
                    s(switch (event['kind']) {
                      'connection' => 'diagnosticConnection',
                      'receipt' => 'diagnosticReceipt',
                      'error' => 'diagnosticError',
                      _ => 'diagnosticLifecycle',
                    }),
                  ),
                  subtitle: Text(
                    [
                      event['at'],
                      event['state'],
                      event['reason'],
                      event['operation'],
                      event['outcome'],
                      event['category'],
                      event['computer'],
                      event['session'],
                    ].whereType<String>().join(' · '),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }

  Widget _metadata(String label, String value) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 5),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: Theme.of(context).textTheme.labelMedium),
        const SizedBox(height: 2),
        SelectableText(value),
      ],
    ),
  );
}
