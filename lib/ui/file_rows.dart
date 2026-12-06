import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';

import 'agent_identity.dart';
import 'app_theme.dart';
import 'form_fields.dart';
import 'solid_surface.dart';
import 'tokens.dart';

/// The icon of a file by its preview kind, or by its name when the host
/// gives no kind.
IconData fileIcon(String name, {String? kind}) {
  final extension = name.contains('.')
      ? name.split('.').last.toLowerCase()
      : '';
  final type = switch (kind) {
    'image' || 'video' || 'audio' || 'html' || 'pdf' || 'markdown' => kind,
    _ => switch (extension) {
      'png' || 'jpg' || 'jpeg' || 'gif' || 'webp' || 'heic' || 'svg' => 'image',
      'mov' || 'mp4' || 'm4v' || 'webm' => 'video',
      'mp3' || 'm4a' || 'wav' || 'aac' || 'flac' => 'audio',
      'html' || 'htm' => 'html',
      'pdf' => 'pdf',
      'md' || 'markdown' || 'txt' || 'log' || 'csv' => 'text',
      'dart' ||
      'js' ||
      'ts' ||
      'tsx' ||
      'jsx' ||
      'py' ||
      'rb' ||
      'go' ||
      'rs' ||
      'swift' ||
      'kt' ||
      'java' ||
      'c' ||
      'h' ||
      'cpp' ||
      'm' ||
      'mm' ||
      'sh' ||
      'json' ||
      'yaml' ||
      'yml' ||
      'toml' ||
      'xml' ||
      'css' ||
      'scss' => 'code',
      _ => 'file',
    },
  };
  return switch (type) {
    'image' => Icons.image_outlined,
    'video' => Icons.movie_outlined,
    'audio' => Icons.audiotrack_outlined,
    'html' => Icons.web_outlined,
    'pdf' => Icons.picture_as_pdf_outlined,
    'markdown' || 'text' => Icons.description_outlined,
    'code' => Icons.code,
    _ => Icons.insert_drive_file_outlined,
  };
}

/// Where a listing sits: the root, then each folder entered. Earlier parts
/// go back to that folder; the current one is bold. Scrolls sideways, kept
/// at its end, when the path is long.
class Breadcrumb extends StatelessWidget {
  const Breadcrumb({super.key, required this.parts, this.onSelect});
  final List<String> parts;

  /// Receives the index of an earlier part that was tapped.
  final ValueChanged<int>? onSelect;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    return LayoutBuilder(
      builder: (context, constraints) => SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        reverse: true,
        padding: const EdgeInsets.symmetric(horizontal: 14),
        // A long path scrolls so the current folder stays in view; a short one
        // still starts at the leading edge.
        child: ConstrainedBox(
          constraints: BoxConstraints(
            minWidth: constraints.hasBoundedWidth
                ? (constraints.maxWidth - 28).clamp(0.0, double.infinity)
                : 0,
          ),
          child: Row(
            children: [
              for (var i = 0; i < parts.length; i++) ...[
                if (i > 0)
                  ExcludeSemantics(
                    child: Icon(
                      Icons.chevron_right,
                      size: AppIconSize.tiny,
                      color: colors.textTertiary,
                    ),
                  ),
                if (i == parts.length - 1)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: Semantics(
                      header: true,
                      child: Text(
                        parts[i],
                        style: AppText.rowTitle.copyWith(
                          color: colors.textPrimary,
                        ),
                      ),
                    ),
                  )
                else
                  Semantics(
                    button: onSelect != null,
                    child: InkWell(
                      onTap: onSelect == null ? null : () => onSelect!(i),
                      borderRadius: BorderRadius.circular(AppRadius.sm),
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(minHeight: 44),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 4),
                          child: Center(
                            widthFactor: 1,
                            child: Text(
                              parts[i],
                              style: AppText.rowTitle.copyWith(
                                fontWeight: FontWeight.w400,
                                color: colors.textSecondary,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// One entry of a folder listing: an icon (on a tile for artifacts), the
/// name and a details line. [selected] adds a checkbox before it for an
/// entry that can be chosen; folders and openable files end with a
/// chevron. An entry that is not [enabled] is greyed and says why in its
/// details line.
class FileEntryRow extends StatelessWidget {
  const FileEntryRow({
    super.key,
    required this.name,
    required this.icon,
    this.detail,
    this.selected,
    this.chevron = false,
    this.enabled = true,
    this.tile = false,
    this.onTap,
  });
  final String name;
  final IconData icon;
  final String? detail;
  final bool? selected;
  final bool chevron, enabled, tile;
  final VoidCallback? onTap;

  /// Separator indent of an `AppGroup` of plain rows: the name's start.
  static const double textInset = 14 + 24 + 14;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final foreground = enabled ? colors.textPrimary : colors.textTertiary;
    final mark = tile
        ? Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color: colors.surface2,
              borderRadius: BorderRadius.circular(AppRadius.md),
            ),
            child: Icon(icon, size: AppIconSize.regular, color: foreground),
          )
        : Icon(icon, size: AppIconSize.regular, color: foreground);
    final row = ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 56),
      child: Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(14, 10, 14, 10),
        child: Row(
          children: [
            if (selected != null) ...[
              AppCheckMark(checked: selected!, enabled: enabled),
              const SizedBox(width: 14),
            ],
            ExcludeSemantics(child: mark),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: AppText.rowTitle.copyWith(
                      fontSize: 16,
                      fontWeight: FontWeight.w400,
                      color: foreground,
                    ),
                  ),
                  if (detail != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Text(
                        detail!,
                        style: AppText.rowSubtitle.copyWith(
                          color: colors.textSecondary,
                        ),
                      ),
                    ),
                ],
              ),
            ),
            if (chevron) ...[
              const SizedBox(width: 8),
              Icon(
                Icons.chevron_right,
                size: AppIconSize.tiny,
                color: colors.textTertiary,
              ),
            ],
          ],
        ),
      ),
    );
    return MergeSemantics(
      child: Semantics(
        button: onTap != null && selected == null,
        checked: selected,
        enabled: enabled,
        child: InkWell(onTap: enabled ? onTap : null, child: row),
      ),
    );
  }
}

/// The heading of one conversation's artifacts: its agent, title and how
/// many artifacts it has.
class ArtifactGroupHeader extends StatelessWidget {
  const ArtifactGroupHeader({
    super.key,
    required this.title,
    required this.count,
    this.agent,
  });
  final String title;
  final int count;
  final String? agent;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    return Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(4, 8, 4, 10),
      child: Row(
        children: [
          if (agent != null) ...[
            SizedBox.square(
              dimension: 32,
              child: Center(
                child: Semantics(
                  label: agentName(agent),
                  child: AgentMark(agent: agent),
                ),
              ),
            ),
            const SizedBox(width: 8),
          ],
          Flexible(
            child: Semantics(
              header: true,
              child: Text.rich(
                TextSpan(
                  children: [
                    TextSpan(text: title),
                    TextSpan(
                      text: '  $count',
                      style: TextStyle(color: colors.textTertiary),
                    ),
                  ],
                ),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: AppText.groupTitle.copyWith(color: colors.textPrimary),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// A glass bar at the bottom of a picker: what is chosen, and the action
/// that takes it.
class SelectionBar extends StatelessWidget {
  const SelectionBar({
    super.key,
    required this.title,
    required this.actionLabel,
    required this.onAction,
    this.detail,
    this.actionId,
  });
  final String title, actionLabel;
  final String? detail, actionId;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    return SafeArea(
      top: false,
      minimum: const EdgeInsets.fromLTRB(16, 0, 16, 12),
      child: LiquidGlassSurface(
        radius: AppRadius.xl,
        padding: const EdgeInsetsDirectional.fromSTEB(20, 8, 8, 8),
        child: Row(
          children: [
            Expanded(
              child: Semantics(
                liveRegion: true,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: AppText.rowTitle.copyWith(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                        color: colors.textPrimary,
                      ),
                    ),
                    if (detail != null)
                      Text(
                        detail!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppText.rowSubtitle.copyWith(
                          color: colors.textSecondary,
                        ),
                      ),
                  ],
                ),
              ),
            ),
            const SizedBox(width: 12),
            AppSolidButton(
              key: actionId == null ? null : ValueKey<String>(actionId!),
              id: actionId,
              primary: true,
              label: actionLabel,
              onPressed: onAction,
            ),
          ],
        ),
      ),
    );
  }
}
