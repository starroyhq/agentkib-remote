import 'dart:async';
import 'dart:io';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import 'strings.dart';
import 'diagnostics.dart';
import '../hosts/host_repository.dart';
import '../push/push_diagnostic.dart';
import '../push/push_provider.dart';
import '../ui/account_rows.dart';
import '../ui/app_theme.dart';
import '../ui/chrome.dart';
import '../ui/group.dart';
import '../ui/settings_row.dart';
import '../ui/tokens.dart';

enum DiagnosticShareOutcome { completed, cancelled, unconfirmed }

typedef DiagnosticShare =
    Future<DiagnosticShareOutcome> Function(String document, Rect origin);

/// Writes the export, then revalidates its eligibility immediately before the
/// native handoff. Files still owned by the app are always removed.
Future<DiagnosticShareOutcome> shareDiagnosticFile(
  String document,
  Rect origin,
  bool Function() current,
) async {
  final temporary = await getTemporaryDirectory();
  if (!current()) return DiagnosticShareOutcome.cancelled;
  final directory = await temporary.createTemp('agentkib-diagnostics-');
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

final diagnosticHostRatesProvider =
    Provider<Future<List<HostRateDiagnostic>> Function()>(
      (ref) => () async {
        final host = ref.read(hostProvider);
        final client = host.client;
        if (client == null) return const [];
        try {
          final rates = await client.readRateDiagnostics();
          return identical(host.client, client) ? rates : const [];
        } catch (_) {
          if (!identical(host.client, client)) return const [];
          rethrow;
        }
      },
    );

/// Only whether each exists: tokens never reach the screen or the export.
typedef DiagnosticPushStatus = ({
  bool registered,
  bool startToken,
  bool liveActivities,
});

final diagnosticPushStatusProvider = Provider<DiagnosticPushStatus>((ref) {
  final push = ref.watch(pushProvider), device = push.device;
  return (
    registered: push.registrationConfirmed,
    startToken: device?.activityStartToken != null,
    liveActivities: device?.liveActivitiesEnabled == true,
  );
});

final diagnosticPushExportProvider =
    Provider<Future<PushDiagnosticsSnapshot?> Function()>(
      (ref) =>
          () => ref.read(pushProvider).collectDiagnostics(),
    );

class DiagnosticsScreen extends ConsumerStatefulWidget {
  const DiagnosticsScreen({super.key, this.share});
  final DiagnosticShare? share;

  @override
  ConsumerState<DiagnosticsScreen> createState() => _DiagnosticsScreenState();
}

class _DiagnosticsScreenState extends ConsumerState<DiagnosticsScreen> {
  static const _visibleEventLimit = 5;
  int? _exportGeneration;
  bool get _exporting => _exportGeneration != null;
  bool _exportFailed = false;
  bool _openingPreview = false;

  Future<void> _preview(AppDiagnostics log) async {
    if (_openingPreview) return;
    _openingPreview = true;
    final generation = log.generation;
    final pairingGeneration = log.pairingGeneration;
    try {
      await log.initialize();
      if (!mounted ||
          generation != log.generation ||
          pairingGeneration != log.pairingGeneration) {
        return;
      }
      final output = log.captureExport();
      if (!output.isCurrent()) return;
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => _DiagnosticsJson(log, generation, output),
        ),
      );
    } finally {
      _openingPreview = false;
    }
  }

  Future<PushDiagnosticsSnapshot?> _readPushDiagnostics() async {
    try {
      return await ref.read(diagnosticPushExportProvider)();
    } catch (_) {
      return null;
    }
  }

  Future<void> _export(AppDiagnostics log, BuildContext buttonContext) async {
    if (_exporting) return;
    final generation = log.generation;
    final pairingGeneration = log.pairingGeneration;
    final renderBox = buttonContext.findRenderObject() as RenderBox?;
    if (renderBox == null || !renderBox.hasSize) return;
    final origin = renderBox.localToGlobal(Offset.zero) & renderBox.size;
    DiagnosticExport? output;
    bool current() =>
        mounted &&
        generation == log.generation &&
        pairingGeneration == log.pairingGeneration &&
        (output?.isCurrent() ?? true);
    setState(() {
      _exportGeneration = generation;
      _exportFailed = false;
    });
    try {
      await log.initialize();
      if (!current()) return;
      final pushRead = _readPushDiagnostics();
      var hostRates = const <HostRateDiagnostic>[];
      DiagnosticHostRatesStatus? hostRateStatus;
      try {
        hostRates = await ref.read(diagnosticHostRatesProvider)();
      } on ApiException catch (error) {
        hostRateStatus = switch (error) {
          ApiException(statusCode: 429) =>
            DiagnosticHostRatesStatus.rateLimited,
          ApiException(code: 'request_budget_paused', statusCode: null) =>
            DiagnosticHostRatesStatus.budgetPaused,
          _ => null,
        };
      } catch (_) {
        // The local export is still useful when the paired host is unreachable.
      }
      final push = await pushRead;
      if (!current()) return;
      final captured = log.captureExport(
        pushDiagnostics: push,
        hostRateDiagnostics: hostRates,
        hostRateStatus: hostRateStatus,
      );
      output = captured;
      if (!current()) return;
      await (widget.share?.call(captured.document, origin) ??
          shareDiagnosticFile(captured.document, origin, current));
    } catch (error) {
      if (!current()) return;
      log.recordError(error, source: DiagnosticErrorSource.export);
      setState(() => _exportFailed = true);
    } finally {
      if (mounted) setState(() => _exportGeneration = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final log = ref.watch(diagnosticsProvider), s = context.strings;
    final push = ref.watch(diagnosticPushStatusProvider);
    String presence(bool present) =>
        present ? s.diagnosticPresent : s.diagnosticAbsent;
    final build = log.buildInfo, colors = AppColors.of(context);
    return Scaffold(
      extendBody: true,
      extendBodyBehindAppBar: true,
      appBar: appNavigationBar(
        context,
        title: s.diagnostics,
        subtitle: build.appVersion == 'unknown'
            ? 'AgentKib'
            : 'AgentKib ${build.appVersion}',
      ),
      bottomNavigationBar: ListenableBuilder(
        listenable: log,
        builder: (context, _) => SafeArea(
          top: false,
          minimum: const EdgeInsets.fromLTRB(
            AppSpace.gutter,
            8,
            AppSpace.gutter,
            12,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (log.clearInProgress || log.clearFailed)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Semantics(
                    liveRegion: true,
                    child: Text(
                      log.clearInProgress
                          ? s.diagnosticClearing
                          : s.diagnosticClearIncomplete,
                      style: AppText.rowSubtitle.copyWith(
                        color: log.clearInProgress
                            ? colors.textSecondary
                            : colors.failed.text,
                      ),
                    ),
                  ),
                ),
              Row(
                children: [
                  Expanded(
                    child: LiquidGlassButton(
                      key: const Key('diagnostics-preview'),
                      id: 'diagnostics-preview',
                      label: s.previewDiagnostics,
                      icon: Icons.data_object,
                      sfSymbol: 'curlybraces',
                      onPressed: () => _preview(log),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: LiquidGlassButton(
                      key: const Key('diagnostics-clear'),
                      id: 'diagnostics-clear',
                      label: log.clearFailed
                          ? s.diagnosticRetryClear
                          : s.clearDiagnostics,
                      icon: Icons.delete_sweep_outlined,
                      sfSymbol: 'eraser',
                      onPressed:
                          log.clearInProgress ||
                              (!log.canClear &&
                                  _exportGeneration != log.generation)
                          ? null
                          : () {
                              if (_exportFailed) {
                                setState(() => _exportFailed = false);
                              }
                              log.clear();
                            },
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
      body: ListenableBuilder(
        listenable: log,
        builder: (context, _) {
          final bodyPadding = MediaQuery.paddingOf(context);
          final topClearance = bodyPadding.top;
          final bottomClearance = bodyPadding.bottom;
          final latestEvents = (log.snapshot()['events'] as List)
              .cast<Map<String, dynamic>>()
              .reversed;
          final events = latestEvents.take(_visibleEventLimit);
          final connectionErrors = latestEvents
              .where(_isConnectionError)
              .take(4);
          return AppScrollEdgeEffect(
            top: topClearance,
            bottom: bottomClearance + 12,
            child: ListView(
              padding: EdgeInsets.fromLTRB(
                AppSpace.gutter,
                topClearance + 8,
                AppSpace.gutter,
                bottomClearance + 24,
              ),
              children: [
              Builder(
                builder: (buttonContext) => Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    LiquidGlassButton(
                      key: const Key('export-diagnostics'),
                      id: 'export-diagnostics',
                      label: s.exportDiagnostics,
                      icon: Icons.ios_share,
                      sfSymbol: 'square.and.arrow.up',
                      loading: _exporting,
                      onPressed: _exporting
                          ? null
                          : () async => _export(log, buttonContext),
                    ),
                    if (_exportFailed) ...[
                      const SizedBox(height: 10),
                      Semantics(
                        key: const Key('diagnostics-export-error'),
                        liveRegion: true,
                        child: Row(
                          children: [
                            Icon(
                              Icons.error_outline,
                              size: AppIconSize.small,
                              color: colors.failed.main,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                s.diagnosticExportFailed,
                                style: AppText.rowSubtitle.copyWith(
                                  color: colors.failed.text,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            TextButton(
                              key: const Key('diagnostics-export-retry'),
                              onPressed: _exporting
                                  ? null
                                  : () => _export(log, buttonContext),
                              child: Text(s.retry),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 8),
              Text(
                s.diagnosticAliasHint,
                style: AppText.rowSubtitle.copyWith(
                  color: colors.textSecondary,
                ),
              ),
              const SizedBox(height: AppSpace.section),
              if (connectionErrors.isNotEmpty) ...[
                AppGroup(
                  key: const Key('diagnostics-connection-errors'),
                  header: s.diagnosticConnectionErrors,
                  separatorIndent: SettingsRow.textInset,
                  children: [
                    for (final event in connectionErrors)
                      _connectionError(event),
                  ],
                ),
                const SizedBox(height: AppSpace.section),
              ],
              AppGroup(
                header: s.buildInformation,
                children: [
                  SettingsRow(
                    label: s.appVersion,
                    value: appVersionLabel(build, s),
                  ),
                  SettingsRow(
                    label: s.systemVersion,
                    value:
                        '${_systemName(build.system)} ${build.systemVersion}',
                  ),
                  SettingsRow(
                    label: s.buildEnvironment,
                    value: switch (build.environment) {
                      DiagnosticEnvironment.development => s.development,
                      DiagnosticEnvironment.production => s.production,
                    },
                  ),
                  SettingsRow(
                    label: s.buildMode,
                    value: switch (build.mode) {
                      DiagnosticBuildMode.debug => s.debug,
                      DiagnosticBuildMode.profile => s.profile,
                      DiagnosticBuildMode.release => s.diagnosticRelease,
                    },
                  ),
                ],
              ),
              const SizedBox(height: AppSpace.section),
              AppGroup(
                key: const Key('diagnostics-push'),
                header: s.pushAlerts,
                children: [
                  SettingsRow(
                    label: s.diagnosticPushRegistration,
                    value: presence(push.registered),
                  ),
                  SettingsRow(
                    label: s.diagnosticActivityStartToken,
                    value: presence(push.startToken),
                  ),
                  SettingsRow(
                    label: s.diagnosticLiveActivityPermission,
                    value: presence(push.liveActivities),
                  ),
                ],
              ),
              const SizedBox(height: AppSpace.section),
              AppGroup(
                key: const Key('diagnostics-events'),
                header:
                    '${s.recentEvents} · '
                    '${s.diagnosticRecentSample(events.length, log.length)}',
                separatorIndent: ActivityRow.textInset,
                children: [
                  if (events.isEmpty)
                    Padding(
                      padding: const EdgeInsets.all(16),
                      child: Text(
                        s.noDiagnostics,
                        style: AppText.rowSubtitle.copyWith(
                          color: colors.textSecondary,
                        ),
                      ),
                    ),
                  for (final event in events) _event(event),
                ],
              ),
            ],
          ),
          );
        },
      ),
    );
  }

  static bool _isConnectionError(Map<String, dynamic> event) {
    if (event['kind'] == 'connection') {
      return event['code'] is String &&
          (event['state'] == DiagnosticConnectionState.disconnected.name ||
              event['state'] == DiagnosticConnectionState.unavailable.name) &&
          event['code'] != DiagnosticDisconnectReason.routeChanged.code &&
          event['code'] !=
              DiagnosticDisconnectReason.taskSummaryScopeChanged.code;
    }
    return event['kind'] == 'error' &&
        (event['code'] is String || event['httpStatus'] is int) &&
        (event['source'] == DiagnosticErrorSource.host.name ||
            event['source'] == DiagnosticErrorSource.conversation.name) &&
        event['category'] != DiagnosticErrorCategory.cancelled.name &&
        event['category'] != DiagnosticErrorCategory.storage.name;
  }

  /// A short kind for each connection error; the export keeps the code.
  String _connectionErrorLabel(
    Map<String, dynamic> event,
    AppLocalizations s,
  ) => switch (event['code']) {
    'request_timeout' ||
    'timeout' ||
    'stream_idle_timeout' ||
    'stream_connect_timeout' ||
    'stream_first_bytes_timeout' ||
    'stream_readiness_timeout' => s.diagnosticRequestTimeout,
    'rate_limited' ||
    'rateLimited' ||
    'stream_rate_limited' => s.diagnosticRateLimited,
    'stream_closed' ||
    'connection_closed' ||
    'disconnected' ||
    'stream_recovery_failed' => s.diagnosticConnectionLost,
    'stream_unavailable' ||
    'stream_connection_failed' ||
    'connection_attempt_failed' ||
    'network' ||
    'network_unknown' => s.diagnosticConnectionFailed,
    'unauthorized' ||
    'revoked' ||
    'access_ended' ||
    'stream_authentication_unavailable' => s.revoked,
    'permission_denied' ||
    'stream_permission_unavailable' => s.permissionDeniedError,
    'stream_invalid_event' ||
    'stream_stale_state' ||
    'invalid_response' => s.diagnosticInvalidData,
    _ => switch (event['category']) {
      'timeout' => s.diagnosticRequestTimeout,
      'rateLimited' => s.diagnosticRateLimited,
      'network' || 'tls' => s.diagnosticConnectionFailed,
      'authentication' => s.revoked,
      'permission' => s.permissionDeniedError,
      'invalidData' || 'protocol' => s.diagnosticInvalidData,
      _ => s.failed,
    },
  };

  Widget _connectionError(Map<String, dynamic> event) {
    final s = context.strings;
    final label = _connectionErrorLabel(event, s);
    final status = event['httpStatus'];
    final genericHttpFailure = label == s.failed && status is int;
    final lines = [
      ?_clock(event['at']),
      ?_attemptRoute(event),
      if (event['phase'] case final String phase)
        s.diagnosticStreamPhase(phase),
      if (event['elapsedMs'] case final int elapsed) '$elapsed ms',
      if (event['wasReady'] case final bool ready)
        ready ? s.diagnosticStreamWasReady : s.diagnosticStreamNotReady,
      if (!genericHttpFailure && status is int) 'HTTP $status',
      if (event['transportCategory'] case final String category)
        s.diagnosticStreamTransport(category),
      if (event['retryDelayMs'] case final int delay)
        s.diagnosticStreamRetry(delay),
    ];
    return SettingsRow(
      icon: Icons.link_off,
      label: genericHttpFailure ? '$label · HTTP $status' : label,
      subtitle: lines.isEmpty ? null : lines.join(' · '),
    );
  }

  /// The event preview uses localized statuses. The export keeps the complete
  /// typed fields, including pseudonymous computer and conversation IDs.
  Widget _event(Map<String, dynamic> event) {
    final s = context.strings;
    final kind = event['kind'], state = event['state'];
    final category = switch (kind) {
      'connection' || 'route' || 'routeFailure' => s.diagnosticConnection,
      'receipt' => s.diagnosticReceipt,
      'error' => s.failed,
      _ => s.diagnosticLifecycle,
    };
    final title = switch (kind) {
      'connection'
          when event['code'] == DiagnosticDisconnectReason.rateLimited.code =>
        s.diagnosticRateLimited,
      'connection' => switch (state) {
        'connecting' => s.connecting,
        'connected' || 'ready' => s.online,
        'disconnected' || 'unavailable' || 'closed' => s.offline,
        'accessEnded' => s.revoked,
        'resumed' => s.diagnosticConnectionRestored,
        _ => category,
      },
      'routeFailure' || 'error' => switch (event['category']) {
        'timeout' => s.diagnosticRequestTimeout,
        'permission' => s.permissionDeniedError,
        'rateLimited' => s.diagnosticRateLimited,
        'outcomeUnknown' => s.responseUnknown,
        'cancelled' => s.cancelled,
        _ => s.failed,
      },
      'receipt' => switch (event['outcome']) {
        'accepted' => s.accepted,
        'notDispatched' => s.diagnosticNotDispatched,
        'unknown' || 'notFound' => s.responseUnknown,
        'pending' => s.pending,
        _ => category,
      },
      'lifecycle' => switch (state) {
        'resumed' => s.diagnosticForeground,
        'hidden' || 'paused' => s.diagnosticBackground,
        _ => category,
      },
      'route' => switch (state) {
        'lan' => s.routeLan,
        'public' => s.routePublic,
        'recovering' => s.routeRecovering,
        _ => category,
      },
      _ => category,
    };
    final status = event['httpStatus'];
    final genericHttpFailure =
        kind == 'error' && title == s.failed && status is int;
    final details = [
      if (kind != 'error' && title != category) category,
      if (kind == 'error' && !genericHttpFailure && status is int)
        'HTTP $status',
      if (event['attempt'] is String) ...[
        ?_attemptRoute(event),
        if (event['phase'] case final String phase)
          s.diagnosticStreamPhase(phase),
        if (event['elapsedMs'] case final int elapsed) '$elapsed ms',
      ],
    ];
    return ActivityRow(
      icon: switch (kind) {
        'connection' => switch (state) {
          'disconnected' ||
          'unavailable' ||
          'accessEnded' ||
          'closed' => Icons.link_off,
          'connecting' => Icons.sync,
          _ => Icons.link,
        },
        'route' || 'routeFailure' => Icons.alt_route,
        'receipt' => Icons.task_alt,
        'error' => Icons.error_outline,
        _ => Icons.web_asset,
      },
      title: genericHttpFailure ? '$title · HTTP $status' : title,
      subtitle: details.isEmpty ? null : details.join(' · '),
      time: _clock(event['at']),
      warning: kind == 'error' || kind == 'routeFailure',
    );
  }

  String? _attemptRoute(Map<String, dynamic> event) => switch (event['route']) {
    'lan' => context.strings.routeLan,
    'public' => context.strings.routePublic,
    _ => null,
  };

  static String? _clock(Object? at) {
    final time = at is String ? DateTime.tryParse(at)?.toLocal() : null;
    if (time == null) return null;
    String two(int value) => value.toString().padLeft(2, '0');
    return '${two(time.hour)}:${two(time.minute)}:${two(time.second)}';
  }

  static String _systemName(DiagnosticSystem system) => switch (system) {
    DiagnosticSystem.ios => 'iOS',
    DiagnosticSystem.android => 'Android',
    DiagnosticSystem.macos => 'macOS',
    DiagnosticSystem.windows => 'Windows',
    DiagnosticSystem.linux => 'Linux',
    DiagnosticSystem.fuchsia => 'Fuchsia',
    DiagnosticSystem.unknown => 'unknown',
  };
}

/// Preview of the local log. Host statistics are only read when exporting.
class _DiagnosticsJson extends StatefulWidget {
  const _DiagnosticsJson(this.log, this.generation, this.output);
  final AppDiagnostics log;
  final int generation;
  final DiagnosticExport output;

  @override
  State<_DiagnosticsJson> createState() => _DiagnosticsJsonState();
}

class _DiagnosticsJsonState extends State<_DiagnosticsJson> {
  Timer? _expiry;

  @override
  void initState() {
    super.initState();
    _scheduleExpiryCheck();
  }

  void _scheduleExpiryCheck() {
    if (!widget.output.isCurrent()) return;
    final remaining = widget.output.timeUntilExpiry();
    if (remaining == null) return;
    _expiry = Timer(remaining, () {
      setState(() {});
      _scheduleExpiryCheck();
    });
  }

  @override
  void dispose() {
    _expiry?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: appNavigationBar(
        context,
        title: context.strings.previewDiagnostics,
        subtitle: context.strings.diagnosticHint,
      ),
      body: ListenableBuilder(
        listenable: widget.log,
        builder: (context, _) {
          final current =
              widget.generation == widget.log.generation &&
              widget.output.isCurrent();
          final topClearance = MediaQuery.paddingOf(context).top;
          return AppScrollEdgeEffect(
            top: topClearance,
            child: ListView(
              padding: EdgeInsets.fromLTRB(
                AppSpace.gutter,
                topClearance + 8,
                AppSpace.gutter,
                36,
              ),
              children: [
                Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: colors.surface,
                    borderRadius: BorderRadius.circular(AppRadius.lg),
                  ),
                  child: current
                      ? SelectableText(
                          widget.output.document,
                          key: const Key('diagnostics-json'),
                          style: appMono.copyWith(
                            fontSize: 12,
                            height: 1.5,
                            color: colors.textPrimary,
                          ),
                        )
                      : Semantics(
                          liveRegion: true,
                          child: Text(
                            context.strings.diagnosticPreviewExpired,
                            style: AppText.rowSubtitle.copyWith(
                              color: colors.textSecondary,
                            ),
                          ),
                        ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

/// The installed version and build, or Unknown for a build without them.
String appVersionLabel(DiagnosticBuildInfo build, AppLocalizations s) =>
    build.appVersion == 'unknown'
    ? s.unknown
    : build.buildNumber == 'unknown'
    ? build.appVersion
    : '${build.appVersion} (${build.buildNumber})';
