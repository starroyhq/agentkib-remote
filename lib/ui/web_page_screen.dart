import 'dart:async';
import 'dart:io' show InternetAddress;

import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../core/strings.dart';
import '../hosts/host_repository.dart';
import 'chrome.dart';
import 'common.dart';
import 'toast.dart';

/// A web page a reply links to, opened in the app as the next page rather
/// than in another app. The page may browse on; "Open in browser" hands the
/// address it shows to the system browser. Only http and https load here;
/// a page cannot start other apps, mail or calls.
class WebPageScreen extends StatefulWidget {
  const WebPageScreen({super.key, required this.uri});
  final Uri uri;

  /// Whether [uri] is a web page that opens here.
  static bool opens(Uri uri) =>
      ['https', 'http'].contains(uri.scheme) &&
      uri.host.isNotEmpty &&
      uri.userInfo.isEmpty;

  /// Whether [uri] names the computer's own loopback address, such as a dev
  /// server's `http://localhost:5173`. On the phone that address is the
  /// phone itself, so such a page cannot open here. Addresses on the local
  /// network are left alone: they open from a phone on the same network.
  static bool onComputer(Uri uri) {
    final host = uri.host.toLowerCase();
    if (host == 'localhost' || host.endsWith('.localhost')) return true;
    // A server listening on every interface prints 0.0.0.0.
    if (host == '0.0.0.0') return true;
    return InternetAddress.tryParse(host)?.isLoopback ?? false;
  }

  /// Says that a page on the computer's own address does not open here.
  static void explainComputerAddress(BuildContext context) => showAppToast(
    context,
    context.strings.computerOnlyAddress,
    icon: Icons.computer_outlined,
    success: false,
  );

  /// Opens a page served on the computer's own address, such as a dev
  /// server, through a live preview ticket from the computer. It opens in the
  /// in-app Safari view: the preview relies on a service worker, which an
  /// embedded web view does not run. A device without full control, or a
  /// computer that refuses, says why instead.
  static Future<void> openOnComputer(BuildContext context, Uri uri) async {
    final host = ProviderScope.containerOf(
      context,
      listen: false,
    ).read(hostProvider);
    final client = host.client;
    if (client == null || host.access?.device?.accessMode != 'full') {
      explainComputerAddress(context);
      return;
    }
    final overlay = Overlay.of(context, rootOverlay: true);
    final s = context.strings;
    final secure = uri.scheme == 'https';
    try {
      final ticket = await client.livePreviewTicket(
        uri.hasPort ? uri.port : (secure ? 443 : 80),
        path: uri.hasQuery ? '${uri.path}?${uri.query}' : uri.path,
        secure: secure,
      );
      await launchUrl(ticket.url, mode: LaunchMode.inAppBrowserView);
    } catch (e) {
      showAppToastOn(overlay, s.errorText(e), success: false);
    }
  }

  @override
  State<WebPageScreen> createState() => _WebPageScreenState();
}

class _WebPageScreenState extends State<WebPageScreen> {
  final controller = WebViewController();
  late Uri current = widget.uri;
  String? title;
  int progress = 0;
  bool failed = false;

  @override
  void initState() {
    super.initState();
    unawaited(_configure());
  }

  Future<void> _configure() async {
    try {
      await controller.setJavaScriptMode(JavaScriptMode.unrestricted);
      await controller.setNavigationDelegate(
        NavigationDelegate(
          onNavigationRequest: (request) {
            final uri = Uri.tryParse(request.url);
            if (uri != null &&
                WebPageScreen.opens(uri) &&
                WebPageScreen.onComputer(uri)) {
              if (mounted) WebPageScreen.explainComputerAddress(context);
              return NavigationDecision.prevent;
            }
            return request.url == 'about:blank' ||
                    (uri != null && WebPageScreen.opens(uri))
                ? NavigationDecision.navigate
                : NavigationDecision.prevent;
          },
          onPageStarted: (url) => _show(url, loading: true),
          onProgress: (value) {
            if (mounted) setState(() => progress = value);
          },
          onPageFinished: (url) async {
            final value = await controller.getTitle();
            if (!mounted) return;
            setState(() => title = value);
            _show(url, loading: false);
          },
          onWebResourceError: (error) {
            if (error.isForMainFrame != false && mounted) {
              setState(() => failed = true);
            }
          },
        ),
      );
      await controller.loadRequest(widget.uri);
    } catch (_) {
      if (mounted) setState(() => failed = true);
    }
  }

  void _show(String url, {required bool loading}) {
    if (!mounted) return;
    final uri = Uri.tryParse(url);
    setState(() {
      if (uri != null && WebPageScreen.opens(uri)) current = uri;
      if (loading) {
        failed = false;
        progress = 0;
      } else {
        progress = 100;
      }
    });
  }

  Future<void> _openInBrowser() => perform(
    context,
    () => launchUrl(current, mode: LaunchMode.externalApplication),
  );

  Future<void> _reload() async {
    setState(() {
      failed = false;
      progress = 0;
    });
    try {
      await controller.loadRequest(current);
    } catch (_) {
      if (mounted) setState(() => failed = true);
    }
  }

  @override
  void dispose() {
    // Stops sound and video when the page closes.
    unawaited(
      controller
          .loadHtmlString('<!doctype html><html></html>')
          .catchError((_) {}),
    );
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = context.strings;
    final named = title?.trim() ?? '';
    return Scaffold(
      appBar: appNavigationBar(
        context,
        title: named.isEmpty ? current.host : named,
        subtitle: named.isEmpty ? null : current.host,
        actions: [
          LiquidGlassAction(
            id: 'web-open-browser',
            icon: Icons.open_in_browser,
            sfSymbol: 'safari',
            label: s.openInBrowser,
            onPressed: _openInBrowser,
          ),
        ],
      ),
      body: Column(
        children: [
          if (!failed && progress < 100)
            LinearProgressIndicator(
              minHeight: 2,
              value: progress == 0 ? null : progress / 100,
            ),
          Expanded(
            child: failed
                ? EmptyState(
                    icon: Icons.public_off,
                    message: s.webPageUnavailable,
                    action: Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      alignment: WrapAlignment.center,
                      children: [
                        LiquidGlassButton(
                          key: const ValueKey('web-reload'),
                          id: 'web-reload',
                          prominent: true,
                          icon: Icons.refresh,
                          sfSymbol: 'arrow.clockwise',
                          label: s.refresh,
                          onPressed: _reload,
                        ),
                        LiquidGlassButton(
                          key: const ValueKey('web-failed-browser'),
                          id: 'web-failed-browser',
                          icon: Icons.open_in_browser,
                          sfSymbol: 'safari',
                          label: s.openInBrowser,
                          onPressed: _openInBrowser,
                        ),
                      ],
                    ),
                  )
                : WebViewWidget(controller: controller),
          ),
        ],
      ),
    );
  }
}
