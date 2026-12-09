import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';

import 'app_theme.dart';
import 'duo_layout.dart';
import 'editor_popup.dart';
import 'solid_surface.dart';
import 'tokens.dart';

/// Opens [builder] in the shared solid sheet used for every form and detail
/// dialog. The sheet is as tall as its content, up to 92% of the space the
/// keyboard and the system bars leave, and rides above the keyboard. A sheet
/// that is not [dismissible] has no drag handle, cannot be dragged away and
/// ignores barrier taps, so only its own actions close it.
Future<T?> showAppSheet<T>(
  BuildContext context, {
  required WidgetBuilder builder,
  String? title,
  bool dismissible = true,
  bool preserveEditorFocus = false,
  bool allowGlassControls = false,
}) {
  if (preserveEditorFocus) {
    assert(dismissible, 'Editor accessory sheets must be dismissible.');
    return showEditorPopup<T>(context, semanticLabel: title, builder: builder);
  }
  return showPaneAwareSheet<T>(
    context: context,
    semanticLabel: title,
    barrierDismissible: dismissible,
    enableDrag: dismissible,
    showDragHandle: dismissible,
    allowGlassControls: allowGlassControls,
    builder: builder,
  );
}

/// Layout of every app sheet: a title, scrolling content and a footer of
/// [actions]. Put the confirming action last: it becomes the prominent button,
/// and any earlier actions use quieter filled buttons. Content that must
/// stay above the keyboard scrolls; the footer stays put unless the window is
/// too short for both.
///
/// A sheet whose only way out is one full-width button, such as recovery
/// codes, passes that button and whatever must stay beside it as [footer]
/// instead of [actions].
class AppSheetPage extends StatelessWidget {
  const AppSheetPage({
    super.key,
    this.title,
    required this.children,
    this.actions = const [],
    this.footer,
    this.footerNote,
    this.formKey,
  }) : assert(actions.length > 0 || footer != null);
  final String? title;
  final List<Widget> children;
  final List<LiquidGlassAction> actions;
  final Widget? footer;

  /// Optional status note pinned directly above [actions] so it remains visible
  /// even while [children] scroll.
  final Widget? footerNote;

  /// Wraps the page in a [Form] so fields inside [children] can validate.
  final GlobalKey<FormState>? formKey;

  @override
  Widget build(BuildContext context) {
    final page = LayoutBuilder(
      builder: (context, constraints) => Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: ListView(
              // The sheet is as tall as this list; it scrolls only when the
              // space runs out. Keep the sheet's primary controller free for
              // the content's own scrollables.
              primary: false,
              shrinkWrap: true,
              padding: const EdgeInsets.fromLTRB(24, 4, 24, 4),
              children: [
                if (title != null) ...[
                  Semantics(
                    header: true,
                    child: Text(
                      title!,
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                  ),
                  const SizedBox(height: 20),
                ],
                ...children,
              ],
            ),
          ),
          // Keep the submit controls above the keyboard even when fields scroll.
          ConstrainedBox(
            // A short window can leave little height. Keep half for the fields
            // and let the footer scroll at that size.
            constraints: BoxConstraints(maxHeight: constraints.maxHeight / 2),
            child: SingleChildScrollView(
              primary: false,
              child: footer != null
                  ? Padding(
                      padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
                      child: footer,
                    )
                  : footerNote != null
                  ? Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Padding(
                          padding: const EdgeInsets.fromLTRB(24, 10, 24, 0),
                          child: footerNote,
                        ),
                        AppSheetActionBar(actions: actions),
                      ],
                    )
                  : AppSheetActionBar(actions: actions),
            ),
          ),
        ],
      ),
    );
    return formKey == null ? page : Form(key: formKey, child: page);
  }
}

class AppSheetActionBar extends StatelessWidget {
  const AppSheetActionBar({super.key, required this.actions});

  final List<LiquidGlassAction> actions;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(24, 12, 24, 24),
    child: OverflowBar(
      spacing: 12,
      overflowSpacing: 8,
      alignment: actions.length == 1
          ? MainAxisAlignment.end
          : MainAxisAlignment.spaceBetween,
      overflowAlignment: OverflowBarAlignment.end,
      children: [
        for (final (index, action) in actions.indexed)
          AppSolidButton(
            key: ValueKey(action.id),
            id: action.id,
            label: action.label,
            icon: action.icon,
            primary: index == actions.length - 1,
            onPressed: action.onPressed,
            onLongPress: action.onLongPress,
            longPressSemanticLabel: action.longPressSemanticLabel,
          ),
      ],
    ),
  );
}

/// The top of a sheet: an optional mark (an icon tile or an agent icon), the
/// title as a heading, a line below it and a status at the trailing edge.
class AppSheetHeader extends StatelessWidget {
  const AppSheetHeader({
    super.key,
    required this.title,
    this.icon,
    this.leading,
    this.subtitle,
    this.children = const [],
    this.trailing,
  });
  final String title;

  /// Drawn white on a black tile, like the pairing sheet's computer mark.
  final IconData? icon;

  /// Replaces the icon tile, for example with an agent icon.
  final Widget? leading;
  final String? subtitle;

  /// More lines below the subtitle.
  final List<Widget> children;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final mark =
        leading ??
        (icon == null
            ? null
            : ExcludeSemantics(
                child: Container(
                  width: 48,
                  height: 48,
                  decoration: BoxDecoration(
                    color: colors.prominent,
                    borderRadius: BorderRadius.circular(AppRadius.md),
                  ),
                  child: Icon(
                    icon,
                    size: AppIconSize.regular,
                    color: colors.onProminent,
                  ),
                ),
              ));
    return LayoutBuilder(
      builder: (context, constraints) => Row(
        crossAxisAlignment: subtitle == null && children.isEmpty
            ? CrossAxisAlignment.center
            : CrossAxisAlignment.start,
        children: [
          if (mark != null) ...[mark, const SizedBox(width: 14)],
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Semantics(
                  header: true,
                  child: Text(
                    title,
                    style: AppText.sectionTitle.copyWith(
                      fontSize: 22,
                      color: colors.textPrimary,
                    ),
                  ),
                ),
                if (subtitle != null) ...[
                  const SizedBox(height: 2),
                  Text(
                    subtitle!,
                    style: AppText.rowSubtitle.copyWith(
                      color: colors.textSecondary,
                    ),
                  ),
                ],
                if (children.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  ...children,
                ],
              ],
            ),
          ),
          if (trailing != null) ...[
            const SizedBox(width: 12),
            // A status or a control; it yields to the title at large text.
            ConstrainedBox(
              constraints: BoxConstraints(maxWidth: constraints.maxWidth * .45),
              child: trailing,
            ),
          ],
        ],
      ),
    );
  }
}
