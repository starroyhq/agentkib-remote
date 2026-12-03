import 'dart:async';
import 'dart:io' show InternetAddress;

import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../core/strings.dart';
import 'activity_indicator.dart';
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
    context.strings.webPageUnavailable,
    icon: Icons.link_off,
    success: false,
  );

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
          if (!failed && progress > 0 && progress < 100)
            AppProgressView(
              progress: (progress / 100).clamp(0.0, 1.0),
              height: 3,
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
                          label: s.retry,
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
