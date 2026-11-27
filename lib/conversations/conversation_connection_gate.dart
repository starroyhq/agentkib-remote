import 'dart:async';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:image_picker/image_picker.dart' show XFile;

import '../core/providers.dart';
import '../account/computer_names.dart';
import '../core/strings.dart';
import '../hosts/computers_screen.dart';
import '../hosts/host_repository.dart';
import '../ui/chrome.dart';
import '../ui/common.dart';
import 'conversation_screen.dart';
import 'conversation_inspector.dart';

/// Cached rows carry navigation intent only. Conversation state is acquired
/// after the selected computer has supplied a current, authorized catalog.
class ConversationConnectionGate extends ConsumerStatefulWidget {
  const ConversationConnectionGate({
    super.key,
    required this.sessionId,
    this.initialSession,
    this.firstMessage,
    this.firstImages = const [],
    this.reviewState,
  });

  final String sessionId;
  final SessionSummary? initialSession;
  final String? firstMessage;
  final List<XFile> firstImages;
  final ConversationReadState? reviewState;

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
  GoRouter? _router;
  SessionSummary? _session;
  String? _firstMessage;
  List<XFile> _firstImages = const [];
  bool _connecting = false, _retired = false, _missing = false;
  bool _returnScheduled = false, _foreground = true;
  int _attemptSerial = 0;

  bool get _routeSelected {
    final path = _router?.routerDelegate.currentConfiguration.uri.pathSegments;
    return path != null &&
        path.length == 2 &&
        path.first == 'conversation' &&
        path.last == widget.sessionId;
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

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _host = ref.read(hostProvider);
    _hostGeneration = _host.generation;
    _accountGeneration = ref.read(accountProvider).identityGeneration;
    _address = _host.current?.address;
    _computerName = _host.current?.name ?? '';
    if (_host.client != null &&
        _host.access?.approved == true &&
        !_host.catalogIsStale &&
        !_host.catalogIsCached) {
      // An online, explicit launch may precede catalog propagation. Cached
      // rows do not get this fallback after their connection attempt.
      // 电脑已批准的缓存目录也一样：先经 ensureConnected() 等新读到的目录。
      _resolveSession(fallback: widget.initialSession);
      // A first message belongs only to a new conversation launched online.
      // Recovering an old cached route never sends or retries a message.
      _firstMessage = widget.firstMessage;
      _firstImages = widget.firstImages;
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
    if (_session == null && !_routeSelected) {
      _retire();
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
    final latest =
        _host.catalog?.sessions
            .where((session) => session.id == widget.sessionId)
            .firstOrNull ??
        fallback;
    _session =
        latest != null &&
            latest.id == widget.sessionId &&
            isSessionVisible(latest) &&
            latest.readable
        ? latest
        : null;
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
    _retire();
    context.go(ComputersScreen.path);
  }

  @override
  void dispose() {
    ++_attemptSerial;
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
    if (sameIdentity &&
        !authorization &&
        (_missing || host.isSessionExcluded(widget.sessionId))) {
      _returnToCatalog();
    }
    if (sameIdentity &&
        _session != null &&
        !authorization &&
        !host.isSessionExcluded(widget.sessionId)) {
      return ConversationInspector(
        key: ValueKey('$_hostGeneration:${widget.sessionId}'),
        session: _session!,
        child: ConversationScreen(
          session: _session!,
          firstMessage: _firstMessage,
          firstImages: _firstImages,
          reviewState: widget.reviewState,
        ),
      );
    }
    final connecting = sameIdentity && _connecting && !authorization;
    // 电脑已批准缓存目录、只差新读到的目录时，等待中说正在加载，不说正在连接。
    final message = !sameIdentity
        ? s.hostChanged
        : authorization
        ? s.computerAuthorizationRequired
        : _address == null
        ? s.selectComputer
        : connecting && host.catalogIsCached
        ? s.loading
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
              const Padding(
                padding: EdgeInsets.only(bottom: 16),
                child: CircularProgressIndicator(),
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
