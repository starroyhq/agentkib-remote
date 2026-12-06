import 'dart:io' show InternetAddress;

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
  const mode = LaunchMode.inAppBrowserView;
  try {
    // Without this check the Android plugin can fall back to a plain WebView.
    if (!isComputerLoopback(uri) &&
        await supportsLaunchMode(mode) &&
        context.mounted &&
        await launchUrl(uri, mode: mode)) {
      return;
    }
  } on PlatformException {
    // The available browser can change between detection and launch.
  }
  if (!context.mounted) return;
  showAppToast(
    context,
    context.strings.webPageUnavailable,
    icon: Icons.link_off,
    success: false,
  );
}
