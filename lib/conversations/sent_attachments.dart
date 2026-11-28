import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/material.dart';

import '../core/strings.dart';
import '../ui/app_theme.dart';
import '../ui/tokens.dart';
import 'composer_attachments.dart';
import 'message_images.dart';

/// Formats a positive byte count using desktop's exact compact scale
/// (`122 B`, `1.5 KB`, `57 KB`, `1.5 MB`, `2 GB`). Returns null for `<= 0`.
String? formatAttachmentSize(int bytes) {
  if (bytes <= 0) return null;
  if (bytes < 1024) return '$bytes B';
  final kib = bytes / 1024;
  if (kib < 1024) return _formatScaledUnit(kib, 'KB');
  final mib = kib / 1024;
  if (mib < 1024) return _formatScaledUnit(mib, 'MB');
  return _formatScaledUnit(mib / 1024, 'GB');
}

String _formatScaledUnit(double value, String unit) {
  final fixed = value < 10
      ? value.toStringAsFixed(1).replaceFirst(RegExp(r'\.0$'), '')
      : value.round().toString();
  return '$fixed $unit';
}

/// Renders structured `user-message.attachments` below a sent message bubble
/// (or standalone right-aligned when a message has attachments only).
///
/// Card size (`84×84`), type icons, accent colors, and middle-truncated
/// filenames stay aligned with [ComposerAttachmentStrip].
class SentAttachmentStrip extends StatelessWidget {
  const SentAttachmentStrip({
    super.key,
    required this.attachments,
    this.client,
    this.sessionId,
    this.alignEnd = true,
  });

  final List<ConversationSentAttachment> attachments;
  final AgentKibClient? client;
  final String? sessionId;
  final bool alignEnd;

  @override
  Widget build(BuildContext context) {
    if (attachments.isEmpty) return const SizedBox.shrink();
    final s = context.strings;
    return Semantics(
      container: true,
      label: s.sentAttachments,
      child: Wrap(
        key: const ValueKey('sent-attachment-strip'),
        alignment: alignEnd ? WrapAlignment.end : WrapAlignment.start,
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final (index, attachment) in attachments.indexed)
            if (attachment.kind == 'image' &&
                attachment.available &&
                attachment.imageId != null &&
                client != null &&
                sessionId != null)
              _SentImageAttachmentCard(
                key: ValueKey('sent-attachment:${attachment.imageId}:$index'),
                attachment: attachment,
                imageId: attachment.imageId!,
                client: client!,
                sessionId: sessionId!,
              )
            else
              _SentFileAttachmentCard(
                key: ValueKey('sent-attachment:${attachment.name}:$index'),
                attachment: attachment,
                unavailable: !attachment.available || attachment.kind == 'image',
              ),
        ],
      ),
    );
  }
}

class _SentFileAttachmentCard extends StatelessWidget {
  const _SentFileAttachmentCard({
    super.key,
    required this.attachment,
    required this.unavailable,
  });

  final ConversationSentAttachment attachment;
  final bool unavailable;

  @override
  Widget build(BuildContext context) {
    final sizeLabel = formatAttachmentSize(attachment.size);
    final label = sizeLabel == null
        ? attachment.name
        : '${attachment.name} · $sizeLabel';
    return Semantics(
      container: true,
      label: label,
      excludeSemantics: true,
      child: _CardFrame(
        stateKey: ValueKey(
          'sent-attachment-state:${unavailable ? 'unavailable' : 'file'}:${attachment.name}',
        ),
        dashed: unavailable,
        child: _SentFileCardBody(
          attachment: attachment,
          muted: unavailable,
        ),
      ),
    );
  }
}

class _SentImageAttachmentCard extends StatefulWidget {
  const _SentImageAttachmentCard({
    super.key,
    required this.attachment,
    required this.imageId,
    required this.client,
    required this.sessionId,
  });

  final ConversationSentAttachment attachment;
  final String imageId;
  final AgentKibClient client;
  final String sessionId;

  @override
  State<_SentImageAttachmentCard> createState() =>
      _SentImageAttachmentCardState();
}

class _SentImageAttachmentCardState extends State<_SentImageAttachmentCard> {
  static const _skeletonDelay = Duration(milliseconds: 300);

  Uint8List? _bytes;
  bool _failed = false;
  bool _loading = false;
  bool _showSkeleton = false;
  bool _decodeFailed = false;
  Timer? _skeletonTimer;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    _syncFromStore(allowFetch: true);
  }

  @override
  void didUpdateWidget(covariant _SentImageAttachmentCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.client != widget.client ||
        oldWidget.sessionId != widget.sessionId ||
        oldWidget.imageId != widget.imageId) {
      _syncFromStore(allowFetch: true);
    }
  }

  @override
  void dispose() {
    _generation++;
    _skeletonTimer?.cancel();
    super.dispose();
  }

  void _syncFromStore({required bool allowFetch, bool retry = false}) {
    _generation++;
    final gen = _generation;
    _skeletonTimer?.cancel();
    _decodeFailed = false;

    final store = MessageImageStore.of(widget.client);
    if (!retry) {
      final cached = store.cachedBytes(widget.sessionId, widget.imageId);
      if (cached != null && cached.isNotEmpty) {
        _bytes = cached;
        _failed = false;
        _loading = false;
        _showSkeleton = false;
        return;
      }
      if (store.isFailed(widget.sessionId, widget.imageId)) {
        // Never auto-retry on scroll/rebuild after an earlier fetch failure.
        _bytes = null;
        _failed = true;
        _loading = false;
        _showSkeleton = false;
        return;
      }
      if (!allowFetch) return;
    }

    _bytes = null;
    _failed = false;
    _loading = true;
    _showSkeleton = false;
    _skeletonTimer = Timer(_skeletonDelay, () {
      if (mounted && gen == _generation && _loading) {
        setState(() => _showSkeleton = true);
      }
    });

    unawaited(
      store
          .read(widget.client, widget.sessionId, widget.imageId, retry: retry)
          .then(
            (bytes) {
              if (!mounted || gen != _generation) return;
              _skeletonTimer?.cancel();
              setState(() {
                _bytes = bytes;
                _failed = false;
                _loading = false;
                _showSkeleton = false;
              });
            },
            onError: (Object _) {
              if (!mounted || gen != _generation) return;
              _skeletonTimer?.cancel();
              setState(() {
                _bytes = null;
                _failed = true;
                _loading = false;
                _showSkeleton = false;
              });
            },
          ),
    );
  }

  void _handleTap(BuildContext context, String name) {
    final bytes = _bytes;
    if (bytes != null && bytes.isNotEmpty && !_decodeFailed) {
      openMessageImagePreview(context, bytes, name);
      return;
    }
    if (_failed || _decodeFailed) {
      setState(() => _syncFromStore(allowFetch: true, retry: true));
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = context.strings;
    final colors = AppColors.of(context);
    final name = widget.attachment.name.trim().isNotEmpty
        ? widget.attachment.name.trim()
        : s.messageImage;
    final bytes = _bytes;
    final ready = bytes != null && bytes.isNotEmpty && !_decodeFailed;
    final failed = _failed || _decodeFailed;
    final stateName = failed
        ? 'retry'
        : ready
        ? 'image'
        : 'loading';
    final decodeExtent = attachmentThumbnailDecodeExtent(
      MediaQuery.devicePixelRatioOf(context),
    );

    return Semantics(
      button: ready || failed,
      label: ready
          ? s.imageOpen(name)
          : failed
          ? s.imageRetry(name)
          : s.imageLoading(name),
      excludeSemantics: true,
      child: _CardFrame(
        stateKey: ValueKey('sent-attachment-state:$stateName:${widget.imageId}'),
        dashed: failed,
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            key: ValueKey('sent-attachment-tap:${widget.imageId}'),
            onTap: ready || failed ? () => _handleTap(context, name) : null,
            child: Stack(
              fit: StackFit.expand,
              children: [
                if (ready)
                  Image(
                    key: ValueKey('sent-attachment-image:${widget.imageId}'),
                    image: ResizeImage(
                      MemoryImage(bytes),
                      width: decodeExtent,
                      height: decodeExtent,
                      policy: ResizeImagePolicy.fit,
                    ),
                    fit: BoxFit.cover,
                    gaplessPlayback: true,
                    errorBuilder: (_, _, _) {
                      if (!_decodeFailed) {
                        WidgetsBinding.instance.addPostFrameCallback((_) {
                          if (!mounted) return;
                          MessageImageStore.of(
                            widget.client,
                          ).markFailed(widget.sessionId, widget.imageId);
                          setState(() {
                            _decodeFailed = true;
                            _failed = true;
                            _bytes = null;
                          });
                        });
                      }
                      return _SentFileCardBody(
                        attachment: widget.attachment,
                        muted: true,
                        retryLabel: s.retry,
                        retryKey: ValueKey(
                          'sent-attachment-retry:${widget.imageId}',
                        ),
                      );
                    },
                  )
                else if (failed)
                  _SentFileCardBody(
                    attachment: widget.attachment,
                    muted: true,
                    retryLabel: s.retry,
                    retryKey: ValueKey(
                      'sent-attachment-retry:${widget.imageId}',
                    ),
                  )
                else
                  ColoredBox(
                    color: colors.surface2.withValues(alpha: 0.45),
                  ),
                if (_loading && _showSkeleton)
                  _SentAttachmentSkeleton(
                    key: ValueKey('sent-attachment-skeleton:${widget.imageId}'),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _SentAttachmentSkeleton extends StatelessWidget {
  const _SentAttachmentSkeleton({super.key});

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    return ColoredBox(
      color: dark
          ? Colors.white.withValues(alpha: 0.1)
          : colors.separator.withValues(alpha: 0.7),
      child: Center(
        child: Container(
          width: 28,
          height: 28,
          decoration: BoxDecoration(
            color: colors.surface.withValues(alpha: dark ? 0.28 : 0.65),
            borderRadius: BorderRadius.circular(AppRadius.sm),
          ),
        ),
      ),
    );
  }
}

class _SentFileCardBody extends StatelessWidget {
  const _SentFileCardBody({
    required this.attachment,
    this.muted = false,
    this.retryLabel,
    this.retryKey,
  });

  final ConversationSentAttachment attachment;
  final bool muted;
  final String? retryLabel;
  final Key? retryKey;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final classification = classifyAttachmentFile(
      attachment.name,
      attachment.mimeType,
    );
    final sizeLabel = formatAttachmentSize(attachment.size);
    final iconColor = muted
        ? colors.textTertiary
        : attachmentAccentColor(context, classification.icon);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: ColoredBox(
            color: colors.surface2.withValues(alpha: muted ? 0.35 : 0.5),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Opacity(
                    opacity: muted ? 0.7 : 1,
                    child: Icon(
                      attachmentIconForKind(
                        classification.icon,
                        Icons.insert_drive_file_outlined,
                      ),
                      size: 20,
                      color: iconColor,
                    ),
                  ),
                  const SizedBox(height: 3),
                  if (retryLabel != null)
                    Container(
                      key: retryKey,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 2.5,
                      ),
                      decoration: ShapeDecoration(
                        color: colors.surface,
                        shape: StadiumBorder(
                          side: BorderSide(color: colors.separator),
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.refresh,
                            size: 10,
                            color: colors.textPrimary,
                          ),
                          const SizedBox(width: 2),
                          Flexible(
                            child: Text(
                              retryLabel!,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 9.5,
                                fontWeight: FontWeight.w500,
                                height: 1.1,
                                color: colors.textPrimary,
                              ),
                            ),
                          ),
                        ],
                      ),
                    )
                  else ...[
                    if (classification.badge case final badge?
                        when badge.isNotEmpty)
                      Opacity(
                        opacity: muted ? 0.65 : 1,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 5,
                            vertical: 1,
                          ),
                          decoration: BoxDecoration(
                            color: colors.textPrimary.withValues(alpha: 0.08),
                            borderRadius: BorderRadius.circular(
                              AppRadius.sm / 2,
                            ),
                          ),
                          child: Text(
                            badge,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 8.5,
                              fontWeight: FontWeight.w600,
                              letterSpacing: 0.3,
                              height: 1.1,
                              color: colors.textSecondary,
                            ),
                          ),
                        ),
                      ),
                    if (sizeLabel != null) ...[
                      const SizedBox(height: 2),
                      Opacity(
                        opacity: muted ? 0.65 : 1,
                        child: Text(
                          sizeLabel,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 8.5,
                            height: 1.1,
                            fontFeatures: const [FontFeature.tabularFigures()],
                            color: colors.textSecondary,
                          ),
                        ),
                      ),
                    ],
                  ],
                ],
              ),
            ),
          ),
        ),
        Container(
          height: 22,
          padding: const EdgeInsets.symmetric(horizontal: 6),
          decoration: BoxDecoration(
            color: colors.surface,
            border: Border(
              top: BorderSide(
                color: colors.separator.withValues(alpha: 0.7),
              ),
            ),
          ),
          child: Row(
            children: [
              Icon(
                attachmentIconForKind(
                  classification.icon,
                  Icons.insert_drive_file_outlined,
                ),
                size: 12,
                color: iconColor,
              ),
              const SizedBox(width: 4),
              Expanded(
                child: MiddleTruncatedFilename(
                  name: attachment.name,
                  color: muted ? colors.textSecondary : colors.textPrimary,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _CardFrame extends StatelessWidget {
  const _CardFrame({
    required this.stateKey,
    required this.dashed,
    required this.child,
  });

  final Key stateKey;
  final bool dashed;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final radius = BorderRadius.circular(AppRadius.md);
    final dark = Theme.of(context).brightness == Brightness.dark;
    final box = Container(
      key: stateKey,
      width: ComposerAttachmentStrip.cardSize,
      height: ComposerAttachmentStrip.cardSize,
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: radius,
        border: dashed ? null : Border.all(color: colors.separator),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: dark ? 0.25 : 0.05),
            blurRadius: 3,
            offset: const Offset(0, 1),
          ),
        ],
      ),
      clipBehavior: Clip.antiAlias,
      child: child,
    );
    if (!dashed) return box;
    return CustomPaint(
      foregroundPainter: _DashedRRectPainter(
        color: colors.separator,
        radius: AppRadius.md,
      ),
      child: box,
    );
  }
}

class _DashedRRectPainter extends CustomPainter {
  const _DashedRRectPainter({
    required this.color,
    required this.radius,
  });

  final Color color;
  final double radius;

  @override
  void paint(Canvas canvas, Size size) {
    const strokeWidth = 1.0;
    const dashLength = 4.0;
    const dashGap = 3.0;
    final paint = Paint()
      ..color = color
      ..strokeWidth = strokeWidth
      ..style = PaintingStyle.stroke;
    final rect = Offset.zero & size;
    final rrect = RRect.fromRectAndRadius(
      rect.deflate(strokeWidth / 2),
      Radius.circular(radius),
    );
    final path = ui.Path()..addRRect(rrect);
    for (final metric in path.computeMetrics()) {
      var distance = 0.0;
      while (distance < metric.length) {
        final next = (distance + dashLength).clamp(0.0, metric.length);
        canvas.drawPath(metric.extractPath(distance, next), paint);
        distance += dashLength + dashGap;
      }
    }
  }

  @override
  bool shouldRepaint(covariant _DashedRRectPainter oldDelegate) =>
      oldDelegate.color != color || oldDelegate.radius != radius;
}
