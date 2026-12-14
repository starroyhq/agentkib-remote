import 'dart:async';
import 'dart:io';
import 'package:agentkib_client/agentkib_client.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:open_filex/open_filex.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:video_player/video_player.dart';
import 'package:webview_flutter/webview_flutter.dart';
import '../core/strings.dart';
import '../hosts/host_repository.dart';
import '../ui/activity_indicator.dart';
import '../ui/app_theme.dart';
import '../ui/chrome.dart';
import '../ui/inspector_header.dart';
import '../ui/common.dart';
import '../ui/markdown.dart';
import '../ui/preview_parts.dart';
import '../ui/toast.dart';
import '../ui/web_page_links.dart';
import 'artifact_preview_controller.dart';
import 'artifact_transport.dart';
import 'content_strings.dart';
import 'files_screen.dart' show formatBytes;
import '../ui/tokens.dart';

class ArtifactPreviewScreen extends StatefulWidget {
  const ArtifactPreviewScreen({
    super.key,
    required this.host,
    required this.workspaceId,
    required this.entry,
    this.detail,
    this.path,
    this.transport,
    this.systemOpen,
  });
  final HostRepository host;
  final String workspaceId;
  final ArtifactEntry entry;

  /// Where the file is, such as its folder or conversation, shown with its
  /// size under the title.
  final String? detail;

  /// The file's path on the computer when the app knows it; a file too
  /// large to download offers to copy it.
  final String? path;

  /// Replaces the preview transport, for tests and screenshots only.
  @visibleForTesting
  final ArtifactTransport? transport;

  /// Replaces only the platform viewer call, without changing file ownership.
  @visibleForTesting
  final Future<OpenResult> Function(String path)? systemOpen;
  @override
  State<ArtifactPreviewScreen> createState() => _ArtifactPreviewScreenState();
}

class _ArtifactPreviewScreenState extends State<ArtifactPreviewScreen>
    with WidgetsBindingObserver {
  late final ArtifactPreviewController model;
  bool _exporting = false;

  /// The copy the phone's viewer opened last, kept until this page closes:
  /// on Android the other app reads it after the open call returns.
  Directory? _opened;
  @override
  void initState() {
    super.initState();
    model = ArtifactPreviewController(
      widget.host,
      workspaceId: widget.workspaceId,
      entry: widget.entry,
      transport: widget.transport,
    );
    WidgetsBinding.instance.addObserver(this);
    model.load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _discardOpened();
    model.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    unawaited(model.setForeground(state == AppLifecycleState.resumed));
  }

  void _discardOpened() {
    final directory = _opened;
    _opened = null;
    if (directory != null) {
      unawaited(
        directory.delete(recursive: true).then((_) {}, onError: (_) {}),
      );
    }
  }

  /// Opens the file in the phone's viewer: Quick Look on iOS, another app
  /// on Android. HTML stays in the isolated preview and never comes here.
  Future<void> _open() async {
    if (_exporting) return;
    setState(() => _exporting = true);
    String? path;
    Directory? temporary;
    try {
      final bytes = await model.download();
      if (bytes == null || !mounted || !model.current) return;
      _discardOpened();
      temporary = await (await getTemporaryDirectory()).createTemp(
        'agentkib-open-',
      );
      if (!mounted || !model.current) return;
      final file = File(
        '${temporary.path}/${safeArtifactName(widget.entry.name)}',
      );
      await file.writeAsBytes(bytes, flush: true);
      if (!mounted || !model.current) return;
      // The operation owns the directory across awaits. Only a current page
      // takes ownership; otherwise finally removes the abandoned private copy.
      _opened = temporary;
      temporary = null;
      path = file.path;
    } catch (e) {
      if (mounted && model.current) model.fail(e);
    } finally {
      if (temporary != null) {
        try {
          await temporary.delete(recursive: true);
        } catch (_) {
          // Match page disposal's best-effort cleanup if the OS removed it.
        }
      }
      if (mounted) setState(() => _exporting = false);
    }
    if (path == null || !mounted || !model.current) return;
    // iOS answers only when Quick Look closes, and not at all when no app can
    // take the file, so the buttons never wait on the answer.
    OpenResult? result;
    try {
      result = await (widget.systemOpen ?? OpenFilex.open)(path);
    } catch (_) {
      result = null;
    }
    if (mounted && result?.type != ResultType.done) {
      showAppToast(
        context,
        context.strings.cannotOpenFile,
        icon: Icons.error_outline,
        success: false,
      );
    }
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

  /// "PDF · 96 KiB": the file's extension, or its media type, and size.
  String _typeDetail() {
    final name = widget.entry.name;
    final dot = name.lastIndexOf('.');
    final type = dot > 0 && dot < name.length - 1
        ? name.substring(dot + 1).toUpperCase()
        : widget.entry.mime.split(';').first.trim();
    return [
      if (type.isNotEmpty) type,
      formatBytes(widget.entry.size),
    ].join(' · ');
  }

  /// A file that has a ticket but no inline preview, such as a PDF, or text
  /// too large to show.
  bool get _limited {
    if (model.textTooLarge) return true;
    final ticket = model.ticket;
    return model.text == null &&
        ticket != null &&
        !model.usesContentBridge &&
        !(model.bytes != null &&
            const ['image', 'video', 'audio'].contains(ticket.kind));
  }

  /// Files the phone's viewer shows better than this page: those without an
  /// inline preview, and tables, which this page shows as plain text.
  bool get _opensInViewer =>
      _limited ||
      RegExp(r'\.(csv|tsv)$', caseSensitive: false).hasMatch(widget.entry.name);

  bool get _markdown => RegExp(
    r'\.(md|markdown|mdown)$',
    caseSensitive: false,
  ).hasMatch(widget.entry.name);

  Future<void> _openLink(String? href) async {
    final text = model.text;
    if (!model.current || text == null) return;
    final s = context.strings, uri = Uri.tryParse(href ?? '');
    if (uri == null ||
        !isWebPage(uri) ||
        isComputerLoopback(uri)) {
      showAppToast(context, s.webPageUnavailable, success: false);
      return;
    }
    if (!await confirmAction(
          context,
          s.openInBrowser,
          uri.authority,
          confirmLabel: s.openInBrowser,
        ) ||
        !mounted ||
        model.text != text ||
        !await model.verifyAccess() ||
        !mounted ||
        !model.current ||
        model.text != text) {
      return;
    }
    try {
      if (await launchUrl(uri, mode: LaunchMode.externalApplication)) return;
    } catch (_) {
      // The device might not have a browser that can open this link.
    }
    if (mounted) showAppToast(context, s.webPageUnavailable, success: false);
  }

  /// The card for a preview that cannot be shown.
  Widget _stateCard(BuildContext context, Object error, bool busy) {
    final s = context.strings, name = widget.entry.name;
    final detail = _typeDetail();
    final code = error is ApiException ? error.code : null;
    final unknown = fileReadUnknown(error);
    final refresh = LiquidGlassButton(
      key: const ValueKey('preview-refresh'),
      id: 'preview-refresh',
      prominent: true,
      icon: Icons.refresh,
      sfSymbol: 'arrow.clockwise',
      label: s.retry,
      onPressed: busy ? null : model.load,
    );
    return switch (code) {
      'artifact_expired' => PreviewStateCard(
        key: const ValueKey('preview-expired'),
        icon: Icons.schedule,
        name: name,
        detail: detail,
        message: s.previewExpired,
        action: refresh,
      ),
      'artifact_changed' => PreviewStateCard(
        key: const ValueKey('preview-changed'),
        icon: Icons.difference_outlined,
        name: name,
        detail: detail,
        message: s.fileChanged,
        action: LiquidGlassButton(
          key: const ValueKey('preview-back'),
          id: 'preview-back',
          prominent: true,
          icon: Icons.arrow_back,
          sfSymbol: 'arrow.left',
          label: s.backToList,
          onPressed: () => Navigator.maybePop(context),
        ),
      ),
      'artifact_too_large' => PreviewStateCard(
        key: const ValueKey('preview-large'),
        icon: Icons.block,
        name: name,
        detail: detail,
        message: s.largeFile,
        action: widget.path == null
            ? null
            : LiquidGlassButton(
                key: const ValueKey('preview-copy-path'),
                id: 'preview-copy-path',
                icon: Icons.copy_outlined,
                sfSymbol: 'doc.on.doc',
                label: s.copyPath,
                onPressed: busy
                    ? null
                    : () async {
                        if (!await model.verifyAccess() || !model.current) {
                          return;
                        }
                        await Clipboard.setData(
                          ClipboardData(text: widget.path!),
                        );
                        if (context.mounted) showAppToast(context, s.copied);
                      },
              ),
      ),
      'preview_host_update_required' => PreviewStateCard(
        key: const ValueKey('preview-update'),
        icon: Icons.block,
        name: name,
        detail: detail,
        message: s.contentUnavailable,
      ),
      _ => PreviewStateCard(
        key: ValueKey(unknown ? 'preview-unknown' : 'preview-failed'),
        icon: unknown ? Icons.help_outline : Icons.error_outline,
        name: name,
        detail: detail,
        message: unknown ? s.previewReadUnknown : s.previewFailed,
        action: refresh,
      ),
    };
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: model,
    builder: (context, _) {
      final s = context.strings;
      final busy = model.busy || model.exporting || _exporting;
      final error = model.error;
      final state = model.current && error != null
          ? _stateCard(context, error, busy)
          : null;
      final actions = FileActionBar(
        saveLabel: s.saveFile,
        shareLabel: s.shareFile,
        onSave: busy ? null : () => _export(false),
        onShare: busy ? null : () => _export(true),
        openLabel: _opensInViewer ? s.openFile : null,
        onOpen: busy ? null : _open,
      );
      final ready =
          state == null &&
          model.error == null &&
          !model.busy &&
          (model.text != null || model.ticket != null || model.textTooLarge);
      final inspectorHeader = InspectorHeaderScope.maybeBuild(
        context,
        title: model.current ? widget.entry.name : null,
        showBack: true,
      );
      final floatingTopBar = inspectorHeader == null;
      final showBottomActions = ready && !_limited;
      final insets = MediaQuery.paddingOf(context);
      final topClearance = floatingTopBar ? insets.top + 64.0 : 0.0;
      final bottomClearance = showBottomActions ? insets.bottom + 76.0 : 0.0;
      final markdownSurface = model.text != null && _markdown && ready;
      final pageBackground = markdownSurface
          ? AppColors.of(context).surface
          : Theme.of(context).scaffoldBackgroundColor;
      return Scaffold(
        backgroundColor: markdownSurface ? AppColors.of(context).surface : null,
        extendBodyBehindAppBar: floatingTopBar,
        appBar:
            inspectorHeader ??
            appNavigationBar(
              context,
              title: model.current ? widget.entry.name : s.files,
              subtitle: model.current
                  ? [?widget.detail, formatBytes(widget.entry.size)].join(' · ')
                  : null,
            ),
        body: !model.current
            ? Padding(
                padding: EdgeInsets.only(top: topClearance),
                child: fileAccessState(context, model),
              )
            : Stack(
                fit: StackFit.expand,
                children: [
                  if (state != null)
                    Padding(
                      padding: EdgeInsets.only(top: topClearance),
                      child: state,
                    )
                  else if (ready && _limited)
                    Padding(
                      padding: EdgeInsets.only(top: topClearance),
                      child: PreviewStateCard(
                        key: const ValueKey('preview-limited'),
                        icon: Icons.description_outlined,
                        name: widget.entry.name,
                        detail: _typeDetail(),
                        message: model.textTooLarge
                            ? s.textTooLarge
                            : s.previewLimited,
                        action: actions,
                      ),
                    )
                  else
                    _preview(
                      context,
                      topClearance: topClearance,
                      bottomClearance: bottomClearance,
                      floatingTopBar: floatingTopBar,
                      showBottomActions: showBottomActions,
                      edgeColor: pageBackground,
                    ),
                  if (model.busy || model.exporting)
                    Positioned(
                      top: topClearance,
                      left: 0,
                      right: 0,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (model.busy)
                            const DelayedSpinner(
                              padding: EdgeInsets.symmetric(vertical: 8),
                            ),
                          if (model.exporting)
                            model.totalBytes == null || model.totalBytes == 0
                                ? const DelayedSpinner(
                                    padding: EdgeInsets.symmetric(vertical: 6),
                                  )
                                : Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: AppSpace.gutter,
                                      vertical: 4,
                                    ),
                                    child: AppProgressView(
                                      progress:
                                          (model.loadedBytes /
                                                  model.totalBytes!)
                                              .clamp(0.0, 1.0),
                                      height: 4,
                                    ),
                                  ),
                        ],
                      ),
                    ),
                  if (showBottomActions)
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      child: SafeArea(
                        top: false,
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                          child: actions,
                        ),
                      ),
                    ),
                ],
              ),
      );
    },
  );

  Widget _preview(
    BuildContext context, {
    required double topClearance,
    required double bottomClearance,
    required bool floatingTopBar,
    required bool showBottomActions,
    required Color edgeColor,
  }) {
    final colors = AppColors.of(context);
    if (model.text case final text?) {
      final scrollable = _markdown
          ? Markdown(
              data: text,
              styleSheet: appMarkdownStyle(context),
              padding: EdgeInsets.fromLTRB(
                AppSpace.gutter,
                topClearance + 8,
                AppSpace.gutter,
                bottomClearance + 24,
              ),
              selectable: true,
              onTapLink: (_, href, _) => unawaited(_openLink(href)),
              imageBuilder: (_, _, _) =>
                  const Icon(Icons.image_not_supported_outlined),
            )
          : SingleChildScrollView(
              padding: EdgeInsets.fromLTRB(
                16,
                topClearance + 8,
                16,
                bottomClearance + 24,
              ),
              child: CodeView(text: text),
            );
      return AppScrollEdgeEffect(
        top: floatingTopBar ? topClearance : 0,
        bottom: showBottomActions ? bottomClearance + 12 : 0,
        color: edgeColor,
        child: scrollable,
      );
    }
    if (model.ticket case final ticket?) {
      Widget framed(Widget child) => Padding(
        padding: EdgeInsets.fromLTRB(
          16,
          topClearance + 8,
          16,
          showBottomActions ? bottomClearance + 8 : 8,
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(AppRadius.lg),
          child: ColoredBox(color: colors.surface, child: child),
        ),
      );
      if (model.usesContentBridge) {
        final url = model.previewUrl;
        return url == null
            ? const SizedBox.shrink()
            : framed(
                _IsolatedHtml(
                  key: ValueKey(url),
                  url: url,
                  documentUrl: model.bridge!.documentUrl,
                  onFailure: () {
                    if (model.previewUrl == url) _previewFailed();
                  },
                ),
              );
      }
      if (model.bytes case final bytes?) {
        if (ticket.kind == 'image') {
          return framed(
            InteractiveViewer(
              child: Center(
                child: Image.memory(
                  bytes,
                  errorBuilder: (_, _, _) {
                    WidgetsBinding.instance.addPostFrameCallback((_) {
                      if (identical(model.bytes, bytes)) _previewFailed();
                    });
                    return const SizedBox.shrink();
                  },
                ),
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
            topPadding: topClearance + 8,
            bottomPadding: showBottomActions ? bottomClearance + 8 : 8,
            onFailure: () {
              if (identical(model.bytes, bytes)) _previewFailed();
            },
          );
        }
      }
    }
    return const SizedBox.shrink();
  }

  void _previewFailed() {
    if (mounted && model.current && model.error == null) {
      model.fail(const ArtifactDownloadException('artifact_download_failed'));
    }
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
    required this.onFailure,
  });
  final Uri url;
  final Uri documentUrl;
  final VoidCallback onFailure;
  @override
  State<_IsolatedHtml> createState() => _IsolatedHtmlState();
}

class _IsolatedHtmlState extends State<_IsolatedHtml> {
  late final WebViewController controller;
  bool ready = false;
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
    if (mounted) widget.onFailure();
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
  Widget build(BuildContext context) => ready
      ? WebViewWidget(controller: controller)
      : const DelayedSpinner();
}

class _MediaPreview extends StatefulWidget {
  const _MediaPreview({
    super.key,
    required this.bytes,
    required this.name,
    required this.audio,
    this.topPadding = 8,
    this.bottomPadding = 8,
    required this.onFailure,
  });
  final Uint8List bytes;
  final String name;
  final bool audio;
  final double topPadding;
  final double bottomPadding;
  final VoidCallback onFailure;
  @override
  State<_MediaPreview> createState() => _MediaPreviewState();
}

class _MediaPreviewState extends State<_MediaPreview>
    with WidgetsBindingObserver {
  VideoPlayerController? player;
  Directory? directory;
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
    } catch (_) {
      if (mounted) widget.onFailure();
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
    final s = context.strings, value = player;
    if (value == null) return const DelayedSpinner();
    return ValueListenableBuilder<VideoPlayerValue>(
      valueListenable: value,
      builder: (context, state, _) => Padding(
        padding: EdgeInsets.fromLTRB(
          16,
          widget.topPadding,
          16,
          widget.bottomPadding,
        ),
        child: Column(
          children: [
            Expanded(
              child: Center(
                child: widget.audio
                    ? Icon(
                        Icons.audiotrack,
                        size: 64,
                        color: AppColors.of(context).textTertiary,
                      )
                    : ClipRRect(
                        borderRadius: BorderRadius.circular(AppRadius.lg),
                        child: AspectRatio(
                          aspectRatio: state.aspectRatio,
                          child: VideoPlayer(value),
                        ),
                      ),
              ),
            ),
            const SizedBox(height: 12),
            MediaControls(
              playing: state.isPlaying,
              position: state.position,
              duration: state.duration,
              muted: state.volume == 0,
              playLabel: s.start,
              pauseLabel: s.pause,
              muteLabel: s.mute,
              unmuteLabel: s.unmute,
              onPlay: () async {
                if (state.isPlaying) {
                  await value.pause();
                  return;
                }
                // Play again from the start once the end was reached.
                if (state.duration > Duration.zero &&
                    state.position >= state.duration) {
                  await value.seekTo(Duration.zero);
                }
                await value.play();
              },
              onSeek: value.seekTo,
              onMute: () => value.setVolume(state.volume == 0 ? 1 : 0),
            ),
          ],
        ),
      ),
    );
  }
}
