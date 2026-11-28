import 'dart:typed_data';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/material.dart';

import '../core/strings.dart';
import '../ui/chrome.dart';
import '../ui/common.dart';
import '../ui/tokens.dart';

/// Message images already read from one computer, newest last.
///
/// Failed reads are tracked in [_failed] so scrolling off-screen and back does
/// not automatically hammer the host again; callers must pass `retry: true`
/// after an explicit user retry tap.
class MessageImageStore {
  static final _stores = Expando<MessageImageStore>();
  static const _limit = 48;

  static MessageImageStore of(AgentKibClient client) =>
      _stores[client] ??= MessageImageStore();

  /// Clears all cached images and failure flags for [client] (e.g. on
  /// connection/access change).
  static void invalidate(AgentKibClient client) {
    final store = _stores[client];
    if (store == null) return;
    store._entries.clear();
    store._resolved.clear();
    store._failed.clear();
  }

  static String _key(String sessionId, String imageId) => '$sessionId\u0000$imageId';

  // Insertion-ordered, so the first key is the one read longest ago.
  final _entries = <String, Future<Uint8List>>{};
  final _resolved = <String, Uint8List>{};
  final _failed = <String>{};

  Uint8List? cachedBytes(String sessionId, String imageId) =>
      _resolved[_key(sessionId, imageId)];

  bool isFailed(String sessionId, String imageId) =>
      _failed.contains(_key(sessionId, imageId));

  void markFailed(String sessionId, String imageId) {
    final key = _key(sessionId, imageId);
    _entries.remove(key);
    _resolved.remove(key);
    _failed.add(key);
  }

  Future<Uint8List> read(
    AgentKibClient client,
    String sessionId,
    String imageId, {
    bool retry = false,
  }) {
    final key = _key(sessionId, imageId);
    if (retry) {
      _failed.remove(key);
      _entries.remove(key);
      _resolved.remove(key);
    }
    final kept = _entries.remove(key);
    if (kept != null) return _entries[key] = kept;
    final read = client.sessionImage(sessionId, imageId).then((data) {
      if (data.bytes.isEmpty) {
        throw const FormatException('Empty image response');
      }
      return data.bytes;
    });
    _entries[key] = read;
    read.then<void>(
      (bytes) {
        if (identical(_entries[key], read)) {
          _failed.remove(key);
          _resolved[key] = bytes;
        }
      },
      onError: (Object _) {
        if (identical(_entries[key], read)) {
          _entries.remove(key);
          _resolved.remove(key);
          _failed.add(key);
        }
      },
    );
    while (_entries.length > _limit) {
      final oldest = _entries.keys.first;
      _entries.remove(oldest);
      _resolved.remove(oldest);
    }
    return read;
  }
}

/// Opens the existing full-screen pinch-zoom preview for a message or sent
/// attachment image.
void openMessageImagePreview(
  BuildContext context,
  Uint8List bytes,
  String name,
) => Navigator.of(context).push<void>(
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

  Future<Uint8List> _read({bool retry = false}) => MessageImageStore.of(
    widget.client,
  ).read(widget.client, widget.sessionId, widget.image.id, retry: retry);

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
                  ? () => openMessageImagePreview(context, bytes, name)
                  : failed
                  ? () => setState(() {
                      _bytes = _read(retry: true);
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
                          child: DelayedSpinner(centered: false),
                        ),
                      ),
              ),
            ),
          ),
        );
      },
    );
  }
}
