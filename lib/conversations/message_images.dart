import 'dart:typed_data';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/material.dart';

import '../core/strings.dart';
import '../ui/chrome.dart';
import '../ui/tokens.dart';

/// Message images already read from one computer, newest last. A failed read
/// is not kept, so the next attempt reads the image again.
class _ImageStore {
  static final _stores = Expando<_ImageStore>();
  static const _limit = 48;

  static _ImageStore of(AgentKibClient client) =>
      _stores[client] ??= _ImageStore();

  // Insertion-ordered, so the first key is the one read longest ago.
  final _entries = <String, Future<Uint8List>>{};

  Future<Uint8List> read(
    AgentKibClient client,
    String sessionId,
    String imageId,
  ) {
    final key = '$sessionId\u0000$imageId';
    final kept = _entries.remove(key);
    if (kept != null) return _entries[key] = kept;
    final read = client
        .sessionImage(sessionId, imageId)
        .then((data) => data.bytes);
    _entries[key] = read;
    read.then<void>(
      (_) {},
      onError: (Object _) {
        if (identical(_entries[key], read)) _entries.remove(key);
      },
    );
    while (_entries.length > _limit) {
      _entries.remove(_entries.keys.first);
    }
    return read;
  }
}

/// The images a message carries, as on the desktop: each is read from the
/// computer when its message is shown, a tap opens it, and a tap on one that
/// did not load tries again.
class MessageImages extends StatelessWidget {
  const MessageImages({
    super.key,
    required this.client,
    required this.sessionId,
    required this.images,
    this.alignEnd = false,
  });

  final AgentKibClient client;
  final String sessionId;
  final List<ConversationImage> images;

  /// Whether the images line up at the end, under a person's message.
  final bool alignEnd;

  @override
  Widget build(BuildContext context) => Wrap(
    alignment: alignEnd ? WrapAlignment.end : WrapAlignment.start,
    spacing: 8,
    runSpacing: 8,
    children: [
      for (final image in images)
        _Thumbnail(
          key: ValueKey('message-image-${image.id}'),
          client: client,
          sessionId: sessionId,
          image: image,
        ),
    ],
  );
}

class _Thumbnail extends StatefulWidget {
  const _Thumbnail({
    super.key,
    required this.client,
    required this.sessionId,
    required this.image,
  });

  final AgentKibClient client;
  final String sessionId;
  final ConversationImage image;

  @override
  State<_Thumbnail> createState() => _ThumbnailState();
}

class _ThumbnailState extends State<_Thumbnail> {
  static const _width = 128.0;
  static const _height = 96.0;

  late Future<Uint8List> _bytes = _read();

  Future<Uint8List> _read() => _ImageStore.of(
    widget.client,
  ).read(widget.client, widget.sessionId, widget.image.id);

  @override
  void didUpdateWidget(_Thumbnail old) {
    super.didUpdateWidget(old);
    if (old.client != widget.client ||
        old.sessionId != widget.sessionId ||
        old.image.id != widget.image.id) {
      _bytes = _read();
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = context.strings;
    final colors = Theme.of(context).colorScheme;
    final own = widget.image.name?.trim() ?? '';
    final name = own.isEmpty ? s.messageImage : own;
    final pixelRatio = MediaQuery.devicePixelRatioOf(context);
    return FutureBuilder<Uint8List>(
      future: _bytes,
      builder: (context, snapshot) {
        final bytes = snapshot.data;
        final ready = bytes != null && bytes.isNotEmpty;
        final failed =
            !ready && snapshot.connectionState == ConnectionState.done;
        return Semantics(
          button: ready || failed,
          label: ready
              ? s.imageOpen(name)
              : failed
              ? s.imageRetry(name)
              : s.imageLoading(name),
          excludeSemantics: true,
          child: Material(
            color: colors.surfaceContainerHighest,
            borderRadius: BorderRadius.circular(AppRadius.sm + 4),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: ready
                  ? () => _open(context, bytes, name)
                  : failed
                  ? () => setState(() {
                      _bytes = _read();
                    })
                  : null,
              child: SizedBox(
                width: _width,
                height: _height,
                child: ready
                    ? Image.memory(
                        bytes,
                        fit: BoxFit.cover,
                        gaplessPlayback: true,
                        cacheWidth: (_width * pixelRatio).round(),
                        errorBuilder: (_, _, _) => Icon(
                          Icons.broken_image_outlined,
                          color: colors.onSurfaceVariant,
                        ),
                      )
                    : failed
                    ? Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(
                            Icons.refresh,
                            size: AppIconSize.small,
                            color: colors.onSurfaceVariant,
                          ),
                          const SizedBox(height: 4),
                          Text(
                            s.imageRetryShort,
                            style: Theme.of(context).textTheme.labelSmall
                                ?.copyWith(color: colors.onSurfaceVariant),
                          ),
                        ],
                      )
                    : const Center(
                        child: SizedBox.square(
                          dimension: 18,
                          child: CircularProgressIndicator.adaptive(
                            strokeWidth: 2,
                          ),
                        ),
                      ),
              ),
            ),
          ),
        );
      },
    );
  }

  void _open(BuildContext context, Uint8List bytes, String name) =>
      Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (context) => Scaffold(
            appBar: appNavigationBar(context, title: name),
            body: InteractiveViewer(
              maxScale: 5,
              child: Center(
                child: Image.memory(
                  bytes,
                  semanticLabel: name,
                  errorBuilder: (_, _, _) =>
                      const Icon(Icons.broken_image_outlined),
                ),
              ),
            ),
          ),
        ),
      );
}
