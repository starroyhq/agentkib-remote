import 'dart:async';
import 'dart:math' as math;

import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:image_picker/image_picker.dart' show XFile;

import '../account/computer_names.dart';
import '../core/providers.dart';
import '../core/strings.dart';
import '../hosts/computers_screen.dart';
import '../hosts/host_repository.dart';
import '../ui/chrome.dart';
import '../ui/common.dart';
import 'chat_composer.dart';
import 'conversation_inspector.dart';
import 'conversation_screen.dart';
import 'conversation_header.dart';
import 'session_status_slot.dart';

const _maxConversationReadingWidth = 720.0;
const _floatingControlGutter = 12.0;

/// Keeps the person inside the conversation view whenever a session row is
/// known, connecting or reconnecting in place instead of replacing the page
/// with a full-screen empty state. Full-screen gates are reserved strictly for
/// user-action-required empty states (re-authorization, computer changed, no
/// computer selected, or first connection with no cached session row).
class ConversationConnectionGate extends ConsumerStatefulWidget {
  const ConversationConnectionGate({
    super.key,
    required this.sessionId,
    this.initialSession,
    this.firstMessage,
    this.firstImages = const [],
    this.reviewState,
    this.focusInteraction = false,
  });

  final String sessionId;
  final SessionSummary? initialSession;
  final String? firstMessage;
  final List<XFile> firstImages;
  final ConversationReadState? reviewState;
  final bool focusInteraction;

  @override
  ConsumerState<ConversationConnectionGate> createState() =>
      _ConversationConnectionGateState();
}

class _ConversationConnectionGateState
    extends ConsumerState<ConversationConnectionGate>
    with WidgetsBindingObserver {
  late final HostRepository _host;
  late final int _hostGeneration, _accountGeneration;
  late final String? _address;
  late final String _computerName;
  final _pendingDraft = TextEditingController();
  GoRouter? _router;
  SessionSummary? _previewSession;
  SessionSummary? _session;
  String? _firstMessage;
  List<XFile> _firstImages = const [];
  String? _handoffDraft;
  bool _connecting = false, _retired = false, _missing = false;
  bool _returnScheduled = false, _foreground = true;
  int _attemptSerial = 0;

  bool _matchesConversation(Uri uri) {
    final path = uri.pathSegments;
    return path.length == 2 &&
        path.first == 'conversation' &&
        path.last == widget.sessionId;
  }

  bool get _routeSelected {
    final config = _router?.routerDelegate.currentConfiguration;
    if (config == null) return false;
    final last = config.matches.isEmpty ? null : config.matches.last;
    final uri = last is ImperativeRouteMatch ? last.matches.uri : config.uri;
    return _matchesConversation(uri);
  }

  bool get _routeInStack {
    final config = _router?.routerDelegate.currentConfiguration;
    if (config == null) return false;
    if (_matchesConversation(config.uri)) return true;
    return config.matches.any(
      (match) =>
          match is ImperativeRouteMatch &&
          _matchesConversation(match.matches.uri),
    );
  }

  bool get _sameIdentity =>
      _host.generation == _hostGeneration &&
      _host.current?.address == _address &&
      ref.read(accountProvider).identityGeneration == _accountGeneration;

  bool get _ownsIntent =>
      mounted &&
      !_retired &&
      _sameIdentity &&
      _routeSelected &&
      ModalRoute.of(context)?.isCurrent == true &&
      _foreground;

  SessionSummary? _candidateSession({SessionSummary? fallback}) {
    final latest =
        _host.catalog?.sessions
            .where((session) => session.id == widget.sessionId)
            .firstOrNull ??
        fallback;
    return latest != null &&
            latest.id == widget.sessionId &&
            isSessionVisible(latest) &&
            latest.readable
        ? latest
        : null;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _host = ref.read(hostProvider);
    _hostGeneration = _host.generation;
    _accountGeneration = ref.read(accountProvider).identityGeneration;
    _address = _host.current?.address;
    _computerName = _host.current?.name ?? '';
    _previewSession = _candidateSession(fallback: widget.initialSession);
    if (_host.client != null &&
        _host.access?.approved == true &&
        !_host.catalogIsStale &&
        !_host.catalogIsCached) {
      // An online, explicit launch may precede catalog propagation.
      _resolveSession(fallback: widget.initialSession);
      // A first message belongs only to a new conversation launched online.
      // Recovering an old cached route never sends or retries a message.
      _firstMessage = widget.firstMessage;
      _firstImages = widget.firstImages;
    } else if (_host.client != null &&
        _host.access?.approved == true &&
        _host.canDisplayConnectedContent &&
        _previewSession != null) {
      // Already verified on this computer during this app session: enter
      // ConversationScreen directly so loaded transcript and drafts stay in
      // place while the connection recovers.
      _session = _previewSession;
      unawaited(
        _host.refresh(background: true).catchError((Object _) {
          // Transient recovery failures stay local to the conversation strip.
        }),
      );
    } else if (!_host.requiresAuthorization && _address != null) {
      _connecting = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_ownsIntent) unawaited(_attemptConnection());
      });
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final router = GoRouter.of(context);
    if (identical(router, _router)) return;
    _router?.routerDelegate.removeListener(_routeChanged);
    _router = router;
    router.routerDelegate.addListener(_routeChanged);
  }

  void _routeChanged() {
    if (_session != null) return;
    if (!_routeInStack) {
      _retire();
    } else if (!_routeSelected) {
      ++_attemptSerial;
      if (mounted && _connecting) setState(() => _connecting = false);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      _foreground = false;
      if (_session == null) {
        ++_attemptSerial;
        if (mounted) setState(() => _connecting = false);
      }
    } else if (state == AppLifecycleState.resumed) {
      final returning = !_foreground;
      _foreground = true;
      if (returning && _session == null && !_retired) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (_ownsIntent && !_host.requiresAuthorization) {
            unawaited(_attemptConnection());
          }
        });
      }
    }
  }

  void _retire() {
    if (_retired) return;
    ++_attemptSerial;
    _retired = true;
    // This cancels only the page's intent; shared recovery remains safe to
    // complete for the catalog and for any other foreground reader.
    if (mounted) setState(() => _connecting = false);
  }

  void _resolveSession({SessionSummary? fallback}) {
    _session = _candidateSession(fallback: fallback);
    _missing = _session == null;
  }

  Future<void> _attemptConnection() async {
    if (!_ownsIntent) return;
    final serial = ++_attemptSerial;
    setState(() => _connecting = true);
    try {
      await _host.ensureConnected();
      if (!_ownsIntent || serial != _attemptSerial) return;
      setState(() {
        _connecting = false;
        _resolveSession();
        if (_session != null && _pendingDraft.text.isNotEmpty) {
          _handoffDraft = _pendingDraft.text;
        }
      });
    } catch (_) {
      // Authorization and offline states come from the repository. Transport
      // failures remain local to this page, without a transient error toast.
      if (!_ownsIntent || serial != _attemptSerial) return;
      setState(() => _connecting = false);
    }
  }

  void _returnToCatalog() {
    if (_returnScheduled) return;
    _returnScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_ownsIntent) context.go('/sessions');
    });
  }

  void _back() {
    _retire();
    if (context.canPop()) {
      context.pop();
    } else {
      context.go('/sessions');
    }
  }

  void _chooseComputer() {
    ++_attemptSerial;
    if (mounted && _connecting) setState(() => _connecting = false);
    unawaited(context.push(ComputersScreen.path));
  }

  @override
  void dispose() {
    ++_attemptSerial;
    _pendingDraft.dispose();
    _router?.routerDelegate.removeListener(_routeChanged);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final host = ref.watch(hostProvider);
    ref.watch(accountProvider.select((account) => account.identityGeneration));
    final s = context.strings;
    final computerName =
        AccountComputerNames.of(context)?.computerAt(_address ?? '')?.name ??
        _computerName;
    final sameIdentity = !_retired && _sameIdentity;
    final authorization = sameIdentity && host.requiresAuthorization;
    final excluded = host.isSessionExcluded(widget.sessionId);
    if (sameIdentity && !authorization && (_missing || excluded)) {
      _returnToCatalog();
    }
    if (sameIdentity && _session != null && !authorization && !excluded) {
      return ConversationInspector(
        key: ValueKey('$_hostGeneration:${widget.sessionId}'),
        session: _session!,
        child: ConversationScreen(
          session: _session!,
          firstMessage: _firstMessage,
          firstImages: _firstImages,
          initialDraft: _handoffDraft,
          reviewState: widget.reviewState,
          focusInteraction: widget.focusInteraction,
        ),
      );
    }
    if (sameIdentity &&
        !authorization &&
        !_missing &&
        !excluded &&
        _previewSession == null) {
      _previewSession = _candidateSession(fallback: widget.initialSession);
    }
    final connecting = sameIdentity && _connecting && !authorization;
    // Whenever a session row is already known (e.g. cold launch with cached
    // catalog or notification jump), enter the conversation shell immediately
    // and connect in place instead of pausing on a full-screen gate.
    if (sameIdentity &&
        !authorization &&
        _address != null &&
        !_missing &&
        !excluded &&
        _previewSession != null) {
      return _ConnectingConversationView(
        session: _previewSession!,
        host: host,
        computerName: computerName,
        connecting: connecting,
        draft: _pendingDraft,
        onRetry: connecting ? null : _attemptConnection,
      );
    }
    final message = !sameIdentity
        ? s.hostChanged
        : authorization
        ? s.computerAuthorizationRequired
        : _address == null
        ? s.selectComputer
        : connecting
        ? s.connectingComputer(computerName)
        : s.computerOffline(computerName);
    return Scaffold(
      appBar: appNavigationBar(context, title: computerName),
      body: EmptyState(
        icon: authorization ? Icons.key_outlined : Icons.computer,
        message: message,
        action: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (connecting)
              const DelayedSpinner(
                centered: false,
                padding: EdgeInsets.only(bottom: 16),
              )
            else if (authorization) ...[
              LiquidGlassButton(
                key: const ValueKey('conversation-reauthorize'),
                id: 'conversation-reauthorize',
                prominent: true,
                icon: Icons.key_outlined,
                sfSymbol: 'key',
                label: s.reauthorizeComputer,
                onPressed: _chooseComputer,
              ),
              const SizedBox(height: 12),
            ] else if (sameIdentity && _address != null) ...[
              LiquidGlassButton(
                key: const ValueKey('conversation-retry-connection'),
                id: 'conversation-retry-connection',
                prominent: true,
                icon: Icons.refresh,
                sfSymbol: 'arrow.clockwise',
                label: s.retryConnection,
                onPressed: _attemptConnection,
              ),
              const SizedBox(height: 12),
            ],
            Wrap(
              spacing: 8,
              runSpacing: 8,
              alignment: WrapAlignment.center,
              children: [
                LiquidGlassButton(
                  key: const ValueKey('conversation-connection-back'),
                  id: 'conversation-connection-back',
                  icon: Icons.arrow_back,
                  sfSymbol: 'arrow.left',
                  label: MaterialLocalizations.of(context).backButtonTooltip,
                  onPressed: _back,
                ),
                LiquidGlassButton(
                  key: const ValueKey('conversation-switch-computer'),
                  id: 'conversation-switch-computer',
                  icon: Icons.computer,
                  sfSymbol: 'desktopcomputer',
                  label: s.switchComputer,
                  onPressed: _chooseComputer,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// In-place conversation view shown while connecting to a known session row
/// before live authorization/history finishes. Preserves the conversation
/// header, draft input, and a single concise status word (U68).
class _ConnectingConversationView extends StatelessWidget {
  const _ConnectingConversationView({
    required this.session,
    required this.host,
    required this.computerName,
    required this.connecting,
    required this.draft,
    required this.onRetry,
  });

  final SessionSummary session;
  final HostRepository host;
  final String computerName;
  final bool connecting;
  final TextEditingController draft;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final s = context.strings;
    final title = session.title.isEmpty ? s.sessions : session.title;
    final bottomInset = MediaQuery.paddingOf(context).bottom;
    final composerBottom = math.max(4.0, bottomInset - 12);
    final action = onRetry == null
        ? null
        : resolveConversationActionStatus(
            strings: s,
            offline: !connecting,
            computerName: computerName,
            onRetryConnection: onRetry,
          );
    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            ConversationHeader(
              title: title,
              session: session,
              catalog: host.catalog,
              host: host,
              workspace: conversationWorkspaceName(
                host.catalog,
                session.workspaceId,
              ),
              computer: computerName,
              connectionStatus: connecting
                  ? SessionConnectionStatus.connecting
                  : SessionConnectionStatus.computerOffline,
              actions: (_) => [
                LiquidGlassAction(
                  id: 'conversation-create',
                  label: s.newSession,
                  sfSymbol: 'square.and.pencil',
                  icon: Icons.edit_square,
                ),
                LiquidGlassAction(
                  id: 'conversation-controls',
                  label: s.sessionMenu,
                  sfSymbol: 'ellipsis',
                  icon: Icons.more_horiz,
                ),
              ],
            ),
            const Spacer(),
            LayoutBuilder(
              builder: (context, constraints) {
                final readingInset =
                    (constraints.maxWidth - _maxConversationReadingWidth) / 2;
                final footerInset = math.max(
                  _floatingControlGutter,
                  readingInset,
                );
                return Padding(
                  padding: EdgeInsets.fromLTRB(
                    footerInset + _floatingControlGutter,
                    4,
                    footerInset + _floatingControlGutter,
                    composerBottom,
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (action != null)
                        ConversationActionCapsule(data: action),
                      ChatComposer(
                        key: const ValueKey('conversation-composer-body'),
                        text: draft,
                        hint: s.composerHint,
                        enabled: true,
                        attachments: const [],
                        onChanged: (_) {},
                        onSend: null,
                        onStop: null,
                        onAdd: null,
                      ),
                    ],
                  ),
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}
