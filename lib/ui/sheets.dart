import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';

/// Opens [builder] in the shared glass sheet used for every form and detail
/// dialog. A sheet that is not [dismissible] has no drag handle, cannot be
/// dragged away and ignores barrier taps, so only its own actions close it.
Future<T?> showAppSheet<T>(
  BuildContext context, {
  required WidgetBuilder builder,
  String? title,
  bool dismissible = true,
}) => showLiquidGlassSheet<T>(
  context: context,
  semanticLabel: title,
  initialDetent: LiquidGlassSheetDetent.large,
  barrierDismissible: dismissible,
  enableDrag: dismissible,
  showDragHandle: dismissible,
  builder: builder,
);

/// Layout of every app sheet: a title, scrolling content and a glass footer
/// of [actions]. Put the confirming action last. Content that must stay above
/// the keyboard scrolls; the footer never does.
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
        children: [
          Expanded(
            child: ListView(
              primary: true,
              padding: const EdgeInsets.fromLTRB(24, 12, 24, 0),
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
            // A drag can temporarily shrink the sheet below its resting detents.
            // Keep space for the field and let the footer scroll at that size.
            constraints: BoxConstraints(maxHeight: constraints.maxHeight / 2),
            child: SingleChildScrollView(
              primary: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(24, 12, 24, 24),
                child: LiquidGlassToolbar(groups: [actions]),
              ),
            ),
          ),
        ],
      ),
    );
    return formKey == null ? page : Form(key: formKey, child: page);
  }
}
