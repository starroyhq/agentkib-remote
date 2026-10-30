import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

/// Some iOS Dart runtimes require one DER-encoded X509 certificate per call.
/// The local beta harness supplies one PEM CA; do not silently trust any
/// additional certificates or material appended to that file.
List<int> developmentCaPemToDer(List<int> pemBytes) {
  if (pemBytes.isEmpty || pemBytes.length > 64 * 1024) {
    throw const FormatException('Invalid development CA certificate');
  }
  final match = RegExp(
    r'^\s*-----BEGIN CERTIFICATE-----\r?\n([A-Za-z0-9+/=\s]+)\r?\n-----END CERTIFICATE-----\s*$',
  ).firstMatch(utf8.decode(pemBytes));
  if (match == null) {
    throw const FormatException('Expected one development CA certificate');
  }
  final der = base64Decode(match.group(1)!.replaceAll(RegExp(r'\s'), ''));
  if (der.isEmpty || der.first != 0x30) {
    throw const FormatException('Invalid development CA certificate');
  }
  // SecurityContext performs full X509 parsing and certificate validation.
  return der;
}

/// Dart 3.11.5's security_context.cc imports PEM/PKCS12, despite the SDK's
/// iOS DER-only note; the Flutter iOS runtime confirms this PEM behavior.
/// Keep PEM first and use a fresh context for older iOS runtimes that reject it.
/// The optional factory/platform arguments isolate this format compatibility
/// decision in tests; application callers use the actual platform and roots.
SecurityContext createDevelopmentSecurityContext(
  List<int> pemBytes, {
  bool? isIOS,
  SecurityContext Function()? contextFactory,
  void Function(SecurityContext, List<int>)? certificateImporter,
}) {
  final derBytes = developmentCaPemToDer(pemBytes);
  final createContext =
      contextFactory ?? () => SecurityContext(withTrustedRoots: true);
  final importCertificate =
      certificateImporter ??
      (SecurityContext context, List<int> bytes) =>
          context.setTrustedCertificatesBytes(bytes);
  final context = createContext();
  try {
    importCertificate(context, pemBytes);
    return context;
  } on TlsException {
    if (!(isIOS ?? Platform.isIOS)) rethrow;
    // A failed import may have partially mutated its context. Never reuse it,
    // and do not catch errors from the DER attempt or TLS request itself.
    final legacyContext = createContext();
    importCertificate(legacyContext, derBytes);
    return legacyContext;
  }
}

/// A build must explicitly opt into both the development identity and this
/// ephemeral test CA. Normal chain and hostname verification remain enabled.
http.Client createDevelopmentHttpClient({
  required bool development,
  String testCaPemBase64 = const String.fromEnvironment(
    'AGENTKIB_TEST_CA_PEM_BASE64',
  ),
}) {
  final context = developmentSecurityContext(
    development: development,
    testCaPemBase64: testCaPemBase64,
  );
  return context == null
      ? http.Client()
      : IOClient(HttpClient(context: context));
}

/// Shares the explicit test trust configuration with direct TLS connections.
/// Null means the normal platform trust roots, including production builds.
SecurityContext? developmentSecurityContext({
  required bool development,
  String testCaPemBase64 = const String.fromEnvironment(
    'AGENTKIB_TEST_CA_PEM_BASE64',
  ),
}) {
  if (testCaPemBase64.isEmpty) return null;
  if (!development) {
    throw StateError('A test CA is only permitted in a development build.');
  }
  final pemBytes = base64Decode(testCaPemBase64);
  return createDevelopmentSecurityContext(pemBytes);
}
