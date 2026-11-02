import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../core/strings.dart';
import 'chrome.dart';
import 'common.dart';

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
