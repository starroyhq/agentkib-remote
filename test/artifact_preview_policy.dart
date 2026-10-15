/// Synthetic response contract from desktop web/artifacts.ts (bfde761ea).
/// The host applies sandbox to HTML documents, not to every file in a bundle.
String desktopArtifactPreviewPolicy(
  Uri request, {
  required String mime,
  required Uri controlOrigin,
}) {
  final ancestors = 'frame-ancestors ${controlOrigin.origin}';
  if (mime.split(';').first.trim() != 'text/html') {
    return "default-src 'none'; base-uri 'none'; form-action 'none'; $ancestors";
  }
  final base = request
      .replace(pathSegments: ['p', request.pathSegments[1], ''], query: '')
      .toString()
      .replaceFirst(RegExp(r'\?$'), '');
  return "default-src 'none'; script-src 'unsafe-inline' $base; "
      "style-src 'unsafe-inline' $base; img-src $base data: blob:; "
      "media-src $base blob:; font-src $base data:; connect-src $base; "
      "object-src 'none'; worker-src 'none'; frame-src 'none'; "
      "base-uri 'none'; form-action 'none'; sandbox allow-scripts; $ancestors";
}
