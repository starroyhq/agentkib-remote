import 'dart:io' show InternetAddress;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../core/strings.dart';
import 'toast.dart';

bool isWebPage(Uri uri) =>
    (uri.scheme == 'https' || uri.scheme == 'http') &&
    uri.host.isNotEmpty &&
    uri.userInfo.isEmpty;

/// On a phone a loopback address points to the phone itself. Other LAN
/// addresses are passed directly to the system browser.
bool isComputerLoopback(Uri uri) {
  final host = uri.host.toLowerCase();
  return host == 'localhost' ||
      host.endsWith('.localhost') ||
      host == '0.0.0.0' ||
      (InternetAddress.tryParse(host)?.isLoopback ?? false);
}

Future<void> openWebPage(BuildContext context, Uri uri) async {
  if (!isWebPage(uri)) return;
  if (!isComputerLoopback(uri)) {
    const panel = LaunchMode.inAppBrowserView;
    var tryExternalBrowser = defaultTargetPlatform == TargetPlatform.android;
    try {
      // Without this check the Android plugin can fall back to a plain WebView.
      if (await supportsLaunchMode(panel)) {
        if (!context.mounted) return;
        // iOS returns false when the user closes Safari before the first load.
        await launchUrl(uri, mode: panel);
        return;
      }
    } on PlatformException catch (error) {
      // The panel already shows an initial-load error.
      if (error.code == 'Error') return;
      tryExternalBrowser =
          tryExternalBrowser && error.code == 'ACTIVITY_NOT_FOUND';
    }
    if (tryExternalBrowser && context.mounted) {
      try {
        if (await launchUrl(uri, mode: LaunchMode.externalApplication)) return;
      } on PlatformException {
        // Use the same notice for an external launch that throws or returns false.
      }
    }
  }
  if (!context.mounted) return;
  showAppToast(
    context,
    context.strings.webPageUnavailable,
    icon: Icons.link_off,
    success: false,
  );
}
