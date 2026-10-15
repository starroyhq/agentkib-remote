import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'package:agentkib_client/agentkib_client.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:video_player/video_player.dart';
import 'package:webview_flutter/webview_flutter.dart';
import '../core/strings.dart';
import '../hosts/host_repository.dart';
import '../ui/chrome.dart';
import '../ui/common.dart';
import '../ui/markdown.dart';
import 'artifact_preview_controller.dart';
import 'artifact_transport.dart';
import 'content_strings.dart';
import '../ui/tokens.dart';

class ArtifactPreviewScreen extends StatefulWidget {
  const ArtifactPreviewScreen({
    super.key,
    required this.host,
    required this.workspaceId,
    required this.entry,
  });
  final HostRepository host;
  final String workspaceId;
  final ArtifactEntry entry;
  @override
  State<ArtifactPreviewScreen> createState() => _ArtifactPreviewScreenState();
}

class _ArtifactPreviewScreenState extends State<ArtifactPreviewScreen>
    with WidgetsBindingObserver {
  late final ArtifactPreviewController model;
  bool _exporting = false;
  @override
  void initState() {
    super.initState();
    model = ArtifactPreviewController(
      widget.host,
      workspaceId: widget.workspaceId,
      entry: widget.entry,
    );
    WidgetsBinding.instance.addObserver(this);
    model.load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    model.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    unawaited(model.setForeground(state == AppLifecycleState.resumed));
  }

  Future<void> _export(bool share) async {
    if (_exporting) return;
    setState(() => _exporting = true);
    try {
      final bytes = await model.download();
      if (bytes == null || !mounted || !model.current) return;
      final name = safeArtifactName(widget.entry.name);
      if (!share) {
        await FilePicker.saveFile(fileName: name, bytes: bytes);
        return;
      }
      final directory = await (await getTemporaryDirectory()).createTemp(
        'agentkib-export-',
      );
      try {
        final file = File('${directory.path}/$name');
        await file.writeAsBytes(bytes, flush: true);
        if (!mounted || !model.current) return;
        final box = context.findRenderObject() as RenderBox?;
        await SharePlus.instance.share(
          ShareParams(
            files: [XFile(file.path, mimeType: widget.entry.mime)],
            sharePositionOrigin: box == null
                ? null
                : box.localToGlobal(Offset.zero) & box.size,
          ),
        );
      } finally {
        await directory.delete(recursive: true);
      }
    } catch (e) {
      if (mounted && model.current) model.fail(e);
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: model,
    builder: (context, _) {
      final s = context.strings;
      String c(String key) => contentString(context, key);
      final code = model.error is ApiException
          ? (model.error as ApiException).code
          : '';
      return Scaffold(
        appBar: appNavigationBar(
          context,
          title: model.current ? widget.entry.name : s('files'),
          actions: [
            LiquidGlassAction(
              id: 'preview-refresh',
              onPressed:
                  model.busy || model.exporting || _exporting || !model.current
                  ? null
                  : model.load,
              label: s('refresh'),
              icon: Icons.refresh,
              sfSymbol: 'arrow.clockwise',
            ),
          ],
        ),
        body: !model.current
            ? EmptyState(icon: Icons.lock_outline, message: s('hostChanged'))
            : Column(
                children: [
                  if (model.busy) const LinearProgressIndicator(),
                  if (model.exporting)
                    LinearProgressIndicator(
                      value: model.totalBytes == null || model.totalBytes == 0
                          ? null
                          : model.loadedBytes / model.totalBytes!,
                    ),
                  if (model.error != null)
                    Padding(
                      padding: const EdgeInsets.all(12),
                      child:
                          code == 'artifact_expired' ||
                              code == 'artifact_changed' ||
                              code == 'artifact_too_large' ||
                              code == 'preview_host_update_required'
                          ? Text(
                              c(
                                code == 'artifact_expired'
                                    ? 'previewExpired'
                                    : code == 'artifact_changed'
                                    ? 'fileChanged'
                                    : code == 'preview_host_update_required'
                                    ? 'previewHostUpdate'
                                    : 'largeFile',
                              ),
                            )
                          : ErrorNotice(model.error!),
                    ),
                  Expanded(child: _preview(context)),
                  SafeArea(
                    top: false,
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Wrap(
                        spacing: 12,
                        children: [
                          OutlinedButton.icon(
                            onPressed:
                                model.busy || model.exporting || _exporting
                                ? null
                                : () => _export(false),
                            icon: const Icon(Icons.save_alt),
                            label: Text(c('saveFile')),
                          ),
                          FilledButton.icon(
                            onPressed:
                                model.busy || model.exporting || _exporting
                                ? null
                                : () => _export(true),
                            icon: const Icon(Icons.ios_share),
                            label: Text(c('shareFile')),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
      );
    },
  );
  Widget _preview(BuildContext context) {
    if (model.text case final text?) {
      if (RegExp(
        r'\.(md|markdown|mdown)$',
        caseSensitive: false,
      ).hasMatch(widget.entry.name)) {
        return Markdown(
          data: text,
          styleSheet: appMarkdownStyle(context),
          padding: const EdgeInsets.all(AppSpace.gutter),
          selectable: true,
          onTapLink: (_, _, _) {},
          imageBuilder: (_, _, _) =>
              const Icon(Icons.image_not_supported_outlined),
        );
      }
      return SingleChildScrollView(
        padding: const EdgeInsets.all(AppSpace.gutter),
        child: SizedBox(
          width: double.infinity,
          child: SelectableText(text, style: appMono.copyWith(fontSize: 13)),
        ),
      );
    }
    if (model.ticket case final ticket?) {
      if (ticket.kind == 'html' ||
          ticket.kind == 'image' &&
              widget.entry.mime.split(';').first.trim() == 'image/svg+xml') {
        final url = model.previewUrl;
        return url == null
            ? const SizedBox.shrink()
            : _IsolatedHtml(
                key: ValueKey(url),
                url: url,
                documentUrl: model.bridge!.documentUrl,
              );
      }
      if (model.bytes case final bytes?) {
        if (ticket.kind == 'image') {
          return InteractiveViewer(
            child: Center(
              child: Image.memory(
                bytes,
                errorBuilder: (_, _, _) =>
                    const Icon(Icons.broken_image_outlined),
              ),
            ),
          );
        }
        if (ticket.kind == 'video' || ticket.kind == 'audio') {
          return _MediaPreview(
            key: ValueKey('${widget.entry.id}:${widget.entry.revision}'),
            bytes: bytes,
            name: safeArtifactName(widget.entry.name),
            audio: ticket.kind == 'audio',
          );
        }
      }
      return EmptyState(
        icon: Icons.insert_drive_file_outlined,
        message: contentString(context, 'previewLimited'),
      );
    }
    return const SizedBox.shrink();
  }
}

/// Android reports a nested frame rejected by CSP with the same URL as its
/// parent document. That is successful isolation, not an entry download error.
/// Only the exact native policy failure is exempt; network, HTTP and main-frame
/// errors continue to invalidate the preview.
@visibleForTesting
bool isArtifactPreviewLoadFailure(
  WebResourceError error, {
  required Uri wrapperUrl,
  required Uri documentUrl,
}) {
  final blockedChild =
      error.isForMainFrame == false &&
      error.errorCode == -1 &&
      error.errorType == WebResourceErrorType.unknown &&
      error.description == 'net::ERR_BLOCKED_BY_CSP';
  if (blockedChild) return false;
  return error.isForMainFrame == true ||
      error.url == wrapperUrl.toString() ||
      error.url == documentUrl.toString();
}

class _IsolatedHtml extends StatefulWidget {
  const _IsolatedHtml({
    super.key,
    required this.url,
    required this.documentUrl,
  });
  final Uri url;
  final Uri documentUrl;
  @override
  State<_IsolatedHtml> createState() => _IsolatedHtmlState();
}

class _IsolatedHtmlState extends State<_IsolatedHtml> {
  late final WebViewController controller;
  bool ready = false;
  Object? error;
  @override
  void initState() {
    super.initState();
    controller = WebViewController();
    unawaited(_configure());
  }

  Future<void> _configure() async {
    try {
      await controller.setJavaScriptMode(JavaScriptMode.unrestricted);
      await controller.setNavigationDelegate(
        NavigationDelegate(
          onWebResourceError: (value) {
            if (isArtifactPreviewLoadFailure(
              value,
              wrapperUrl: widget.url,
              documentUrl: widget.documentUrl,
            )) {
              _readFailed();
            }
          },
          onHttpError: (value) {
            if (value.request?.uri == widget.url ||
                value.request?.uri == widget.documentUrl) {
              _readFailed();
            }
          },
          onNavigationRequest: (request) {
            final uri = Uri.tryParse(request.url);
            if (request.isMainFrame) {
              return request.url == 'about:blank' ||
                      request.url == widget.url.toString()
                  ? NavigationDecision.navigate
                  : NavigationDecision.prevent;
            }
            return uri?.scheme == 'http' &&
                    uri?.origin == widget.url.origin &&
                    uri!.path.startsWith(
                      '/${widget.url.pathSegments.first}/resources/',
                    )
                ? NavigationDecision.navigate
                : NavigationDecision.prevent;
          },
        ),
      );
      await controller.loadRequest(widget.url);
      if (mounted) setState(() => ready = true);
    } catch (_) {
      _readFailed();
    }
  }

  void _readFailed() {
    if (mounted) {
      setState(
        () =>
            error = const ArtifactDownloadException('artifact_download_failed'),
      );
    }
  }

  @override
  void dispose() {
    unawaited(
      controller
          .loadHtmlString('<!doctype html><html></html>')
          .catchError((_) {}),
    );
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => error != null
      ? ErrorNotice(error!)
      : ready
      ? WebViewWidget(controller: controller)
      : const Center(child: CircularProgressIndicator());
}

class _MediaPreview extends StatefulWidget {
  const _MediaPreview({
    super.key,
    required this.bytes,
    required this.name,
    required this.audio,
  });
  final Uint8List bytes;
  final String name;
  final bool audio;
  @override
  State<_MediaPreview> createState() => _MediaPreviewState();
}

class _MediaPreviewState extends State<_MediaPreview>
    with WidgetsBindingObserver {
  VideoPlayerController? player;
  Directory? directory;
  Object? error;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_load());
  }

  Future<void> _load() async {
    Directory? temporary;
    VideoPlayerController? next;
    try {
      temporary = await (await getTemporaryDirectory()).createTemp(
        'agentkib-preview-',
      );
      final file = await File(
        '${temporary.path}/${widget.name}',
      ).writeAsBytes(widget.bytes);
      if (!mounted) return;
      next = VideoPlayerController.file(file);
      await next.initialize();
      if (!mounted) return;
      directory = temporary;
      player = next;
      temporary = null;
      next = null;
      setState(() {});
    } catch (e) {
      if (mounted) setState(() => error = e);
    } finally {
      await next?.dispose();
      await temporary?.delete(recursive: true);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) unawaited(player?.pause());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    final old = player, files = directory;
    unawaited(() async {
      await old?.dispose();
      await files?.delete(recursive: true);
    }());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final value = player;
    if (error != null) return ErrorNotice(error!);
    if (value == null) return const Center(child: CircularProgressIndicator());
    return ValueListenableBuilder<VideoPlayerValue>(
      valueListenable: value,
      builder: (context, state, _) => Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (widget.audio)
              const Icon(Icons.audiotrack, size: 64)
            else
              Flexible(
                child: AspectRatio(
                  aspectRatio: state.aspectRatio,
                  child: VideoPlayer(value),
                ),
              ),
            VideoProgressIndicator(
              value,
              allowScrubbing: true,
              padding: const EdgeInsets.all(16),
            ),
            IconButton(
              onPressed: state.isPlaying ? value.pause : value.play,
              tooltip: context.strings(state.isPlaying ? 'pause' : 'start'),
              icon: Icon(state.isPlaying ? Icons.pause : Icons.play_arrow),
            ),
          ],
        ),
      ),
    );
  }
}
