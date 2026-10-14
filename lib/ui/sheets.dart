import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';

/// Opens [builder] in the shared glass sheet used for every form and detail
/// dialog. The sheet is as tall as its content, up to 92% of the space the
/// keyboard and the system bars leave, and rides above the keyboard. A sheet
/// that is not [dismissible] has no drag handle, cannot be dragged away and
/// ignores barrier taps, so only its own actions close it.
Future<T?> showAppSheet<T>(
  BuildContext context, {
  required WidgetBuilder builder,
  String? title,
  bool dismissible = true,
}) => showLiquidGlassSheet<T>(
  context: context,
  semanticLabel: title,
  fitContent: true,
  barrierDismissible: dismissible,
  enableDrag: dismissible,
  showDragHandle: dismissible,
  builder: builder,
);

/// Layout of every app sheet: a title, scrolling content and a footer of
/// [actions]. Put the confirming action last: it becomes the prominent button,
/// and any earlier actions share one quieter glass capsule. Content that must
/// stay above the keyboard scrolls; the footer stays put unless the window is
/// too short for both.
class AppSheetPage extends StatelessWidget {
  const AppSheetPage({
    super.key,
    this.title,
    required this.children,
    required this.actions,
    this.formKey,
  });
  final String? title;
  final List<Widget> children;
  final List<LiquidGlassAction> actions;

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
              child: LiquidGlassActionBar(
                padding: const EdgeInsets.fromLTRB(24, 12, 24, 24),
                actions: actions,
              ),
            ),
          ),
        ],
      ),
    );
    return formKey == null ? page : Form(key: formKey, child: page);
  }
}
