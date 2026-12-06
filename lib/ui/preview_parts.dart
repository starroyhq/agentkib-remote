import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';

import 'app_theme.dart';
import 'tokens.dart';

/// Source text with line numbers in a monospaced card. Long lines scroll
/// sideways instead of wrapping, so the numbers stay beside their lines.
class CodeView extends StatelessWidget {
  const CodeView({super.key, required this.text});
  final String text;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final lines = '\n'.allMatches(text).length + 1;
    const strut = StrutStyle(
      fontFamily: 'Menlo',
      fontFamilyFallback: ['monospace', 'Courier New', 'Courier'],
      fontSize: 13,
      height: 1.55,
      forceStrutHeight: true,
    );
    final style = appMono.copyWith(fontSize: 13, height: 1.55);
    return Container(
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(AppRadius.lg),
      ),
      clipBehavior: Clip.antiAlias,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(12, 14, 16, 14),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ExcludeSemantics(
              child: Text(
                [for (var i = 1; i <= lines; i++) '$i'].join('\n'),
                textAlign: TextAlign.end,
                strutStyle: strut,
                style: style.copyWith(color: colors.textTertiary),
              ),
            ),
            const SizedBox(width: 14),
            SelectableText(
              text,
              key: const ValueKey('code-view'),
              strutStyle: strut,
              style: style.copyWith(color: colors.textPrimary),
            ),
          ],
        ),
      ),
    );
  }
}

/// Save and share for a previewed file, as one glass capsule; each shows
/// its icon followed by its label.
class FileActionBar extends StatelessWidget {
  const FileActionBar({
    super.key,
    required this.saveLabel,
    required this.shareLabel,
    required this.onSave,
    required this.onShare,
    this.openLabel,
    this.onOpen,
  });
  final String saveLabel, shareLabel;
  final VoidCallback? onSave, onShare;

  /// Opens the file in the phone's own viewer, before save and share;
  /// without a label the bar has no such action.
  final String? openLabel;
  final VoidCallback? onOpen;

  @override
  Widget build(BuildContext context) => LiquidGlassToolbar(
    alignment: Alignment.center,
    groups: [
      [
        if (openLabel case final label?)
          LiquidGlassAction(
            id: 'preview-open',
            label: label,
            icon: Icons.open_in_new,
            sfSymbol: 'eye',
            showLabel: true,
            onPressed: onOpen,
          ),
        LiquidGlassAction(
          id: 'preview-save',
          label: saveLabel,
          icon: Icons.download_outlined,
          sfSymbol: 'square.and.arrow.down',
          showLabel: true,
          onPressed: onSave,
        ),
        LiquidGlassAction(
          id: 'preview-share',
          label: shareLabel,
          icon: Icons.ios_share,
          sfSymbol: 'square.and.arrow.up',
          showLabel: true,
          onPressed: onShare,
        ),
      ],
    ],
  );
}

/// Why a file is not shown, on a card: a mark, the file's name and type,
/// the reason and what can be done.
class PreviewStateCard extends StatelessWidget {
  const PreviewStateCard({
    super.key,
    required this.icon,
    required this.name,
    required this.message,
    this.detail,
    this.action,
  });
  final IconData icon;
  final String name, message;

  /// The file's type and size, such as "PDF · 96 KB".
  final String? detail;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(AppSpace.gutter),
        child: Container(
          width: double.infinity,
          constraints: const BoxConstraints(maxWidth: 420),
          padding: const EdgeInsets.fromLTRB(20, 24, 20, 24),
          decoration: BoxDecoration(
            color: colors.surface,
            borderRadius: BorderRadius.circular(AppRadius.lg),
          ),
          child: Semantics(
            container: true,
            liveRegion: true,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 56,
                  height: 56,
                  decoration: BoxDecoration(
                    color: colors.surface2,
                    shape: BoxShape.circle,
                  ),
                  child: Icon(
                    icon,
                    size: AppIconSize.regular,
                    color: colors.textSecondary,
                  ),
                ),
                const SizedBox(height: 14),
                Text(
                  name,
                  textAlign: TextAlign.center,
                  style: AppText.rowTitle.copyWith(
                    fontSize: 16,
                    color: colors.textPrimary,
                  ),
                ),
                if (detail != null) ...[
                  const SizedBox(height: 2),
                  Text(
                    detail!,
                    textAlign: TextAlign.center,
                    style: AppText.meta.copyWith(color: colors.textTertiary),
                  ),
                ],
                const SizedBox(height: 10),
                Text(
                  message,
                  textAlign: TextAlign.center,
                  style: AppText.rowSubtitle.copyWith(
                    color: colors.textSecondary,
                  ),
                ),
                if (action != null) ...[const SizedBox(height: 16), action!],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Playback controls on a glass capsule: play or pause, the position, a
/// seek slider, the length and mute.
class MediaControls extends StatelessWidget {
  const MediaControls({
    super.key,
    required this.playing,
    required this.position,
    required this.duration,
    required this.muted,
    required this.onPlay,
    required this.onSeek,
    required this.onMute,
    required this.playLabel,
    required this.pauseLabel,
    required this.muteLabel,
    required this.unmuteLabel,
  });
  final bool playing, muted;
  final Duration position, duration;
  final VoidCallback onPlay, onMute;
  final ValueChanged<Duration> onSeek;
  final String playLabel, pauseLabel, muteLabel, unmuteLabel;

  static String clock(Duration value) {
    final seconds = value.inSeconds;
    final minutes = seconds ~/ 60;
    final rest = (seconds % 60).toString().padLeft(2, '0');
    return minutes >= 60
        ? '${minutes ~/ 60}:${(minutes % 60).toString().padLeft(2, '0')}:$rest'
        : '$minutes:$rest';
  }

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final total = duration.inMilliseconds;
    final value = total <= 0
        ? 0.0
        : (position.inMilliseconds / total).clamp(0.0, 1.0);
    final time = appMono.copyWith(fontSize: 13, color: colors.textSecondary);
    return LiquidGlassSurface(
      radius: AppRadius.xl,
      padding: const EdgeInsetsDirectional.fromSTEB(6, 6, 6, 6),
      child: Row(
        children: [
          _MediaCircleButton(
            key: const ValueKey('media-play'),
            icon: playing ? Icons.pause : Icons.play_arrow,
            semanticLabel: playing ? pauseLabel : playLabel,
            prominent: true,
            onPressed: onPlay,
          ),
          const SizedBox(width: 10),
          ExcludeSemantics(child: Text(clock(position), style: time)),
          Expanded(
            child: LiquidGlassSlider(
              value: value,
              semanticLabel: clock(position),
              onChanged: total <= 0
                  ? null
                  : (next) =>
                        onSeek(Duration(milliseconds: (next * total).round())),
            ),
          ),
          ExcludeSemantics(child: Text(clock(duration), style: time)),
          const SizedBox(width: 10),
          _MediaCircleButton(
            key: const ValueKey('media-mute'),
            icon: muted ? Icons.volume_off_outlined : Icons.volume_up_outlined,
            semanticLabel: muted ? unmuteLabel : muteLabel,
            prominent: false,
            onPressed: onMute,
          ),
        ],
      ),
    );
  }
}

/// Flat inline circular control inside [MediaControls]'s single glass capsule,
/// avoiding nested glass-on-glass layers.
class _MediaCircleButton extends StatelessWidget {
  const _MediaCircleButton({
    super.key,
    required this.icon,
    required this.semanticLabel,
    required this.prominent,
    required this.onPressed,
  });

  final IconData icon;
  final String semanticLabel;
  final bool prominent;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    return Semantics(
      button: true,
      label: semanticLabel,
      excludeSemantics: true,
      child: Tooltip(
        message: semanticLabel,
        child: Material(
          color: prominent ? colors.prominent : colors.surface2,
          shape: CircleBorder(
            side: MediaQuery.highContrastOf(context)
                ? BorderSide(color: colors.textPrimary, width: 1.25)
                : BorderSide.none,
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onPressed,
            child: SizedBox.square(
              dimension: 40,
              child: Icon(
                icon,
                size: 20,
                color: prominent ? colors.onProminent : colors.textPrimary,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
