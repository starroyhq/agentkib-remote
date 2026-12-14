import 'dart:math' as math;

import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/strings.dart';
import '../files/files_screen.dart';
import '../ui/app_theme.dart';
import '../ui/chrome.dart';
import '../ui/common.dart';
import '../ui/inspector_header.dart';
import '../ui/motion_visibility.dart';
import '../ui/tool_activity.dart';
import 'advanced_screen.dart';
import 'conversation_controller.dart';
import 'conversation_state_store.dart';
import 'tool_details.dart';

enum _Section { files, tools, details }

/// Routes the conversation menu into the existing docked inspector when it
/// fits. In a compact window the same menu opens the normal full-page routes.
class ConversationInspectorNavigation extends InheritedWidget {
  const ConversationInspectorNavigation._({
    required this.available,
    required this.openFiles,
    required this.openDetails,
    required super.child,
  });

  final bool available;
  final bool Function() openFiles;
  final bool Function() openDetails;

  static ConversationInspectorNavigation? maybeOf(BuildContext context) {
    final navigation = context
        .dependOnInheritedWidgetOfExactType<ConversationInspectorNavigation>();
    return navigation?.available == true ? navigation : null;
  }

  @override
  bool updateShouldNotify(ConversationInspectorNavigation oldWidget) =>
      oldWidget.available != available;
}

/// A conversation owns the same page and controller through window changes.
/// The inspector is docked in a wide iPad window and becomes modal when an
/// already open inspector no longer fits.
class ConversationInspector extends ConsumerStatefulWidget {
  const ConversationInspector({
    super.key,
    required this.session,
    required this.child,
  });

  final SessionSummary session;
  final Widget child;

  @override
  ConsumerState<ConversationInspector> createState() =>
      _ConversationInspectorState();
}

class _ConversationInspectorState extends ConsumerState<ConversationInspector> {
  ConversationController? _controller;
  _Section _section = _Section.files;
  int _opening = 0;

  bool _open(_Section section) {
    final controller = ref
        .read(conversationStateProvider)
        .attachedController(widget.session);
    if (controller == null ||
        !controller.valid ||
        section == _Section.files && !_canReadFiles(controller)) {
      return false;
    }
    setState(() {
      _controller = controller;
      _section = section;
      _opening++;
    });
    return true;
  }

  void _close() => setState(() => _controller = null);

  @override
  Widget build(BuildContext context) {
    final window = MediaQuery.sizeOf(context);
    final glass = LiquidGlassTheme.of(context);
    final wideWindow =
        Theme.of(context).platform == TargetPlatform.iOS &&
        window.width >= 1180;
    return LayoutBuilder(
      builder: (context, constraints) {
        final wide = wideWindow && constraints.maxWidth >= 820;
        final controller = _controller;
        final modal = !wide && controller != null;
        final width = wide ? 328.0 : math.min(constraints.maxWidth, 380.0);
        return PopScope(
          canPop: !modal,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop && modal) _close();
          },
          child: Stack(
            fit: StackFit.expand,
            children: [
              Padding(
                padding: EdgeInsetsDirectional.only(
                  end: wide && controller != null ? width : 0,
                ),
                child: MotionPauseScope(
                  paused: modal,
                  child: ExcludeFocus(
                    excluding: modal,
                    child: ExcludeSemantics(
                      excluding: modal,
                      child: LiquidGlassTheme(
                        // Render the conversation under the barrier in Flutter.
                        data: modal && glass.mode != LiquidGlassMode.opaque
                            ? glass.copyWith(mode: LiquidGlassMode.fallback)
                            : glass,
                        child: ConversationInspectorNavigation._(
                          available: wide,
                          openFiles: () => _open(_Section.files),
                          openDetails: () => _open(_Section.details),
                          child: widget.child,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              if (modal)
                ModalBarrier(
                  key: const ValueKey('inspector-barrier'),
                  color: Colors.black.withValues(alpha: .28),
                  semanticsLabel: MaterialLocalizations.of(
                    context,
                  ).modalBarrierDismissLabel,
                  onDismiss: _close,
                ),
              if (controller != null)
                PositionedDirectional(
                  key: const ValueKey('conversation-inspector-pane'),
                  end: 0,
                  width: width,
                  top: 0,
                  bottom: 0,
                  child: _InspectorPane(
                    key: ValueKey(_opening),
                    controller: controller,
                    initialSection: _section,
                    onClose: _close,
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}

bool _canReadFiles(ConversationController controller) =>
    controller.valid && controller.host.access?.device?.files == true;

class _InspectorPane extends StatefulWidget {
  const _InspectorPane({
    super.key,
    required this.controller,
    required this.initialSection,
    required this.onClose,
  });

  final ConversationController controller;
  final _Section initialSection;
  final VoidCallback onClose;

  @override
  State<_InspectorPane> createState() => _InspectorPaneState();
}

class _InspectorPaneState extends State<_InspectorPane> {
  late _Section _selection = widget.initialSection;

  PreferredSizeWidget _header(
    BuildContext context, {
    required Map<_Section, String> sections,
    required _Section section,
    String? title,
    List<LiquidGlassAction> Function(BuildContext anchor)? actions,
    bool showBack = false,
  }) {
    final colors = AppColors.of(context);
    final localizations = MaterialLocalizations.of(context);
    final label = title ?? sections[section]!;
    return PreferredSize(
      preferredSize: const Size.fromHeight(57),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 8, 4),
            child: Row(
              children: [
                if (showBack)
                  LiquidGlassButton(
                    key: const ValueKey('inspector-back'),
                    id: 'inspector-back',
                    icon: Icons.arrow_back_ios_new,
                    sfSymbol: 'chevron.left',
                    semanticLabel: localizations.backButtonTooltip,
                    onPressed: () => Navigator.maybePop(context),
                  ),
                Expanded(
                  child: widget.controller.valid
                      ? Align(
                          alignment: AlignmentDirectional.centerStart,
                          child: LiquidGlassMenuButton<_Section>(
                            key: const ValueKey('inspector-section'),
                            id: 'inspector-section',
                            label: label,
                            icon: null,
                            sfSymbol: null,
                            menuIndicator: true,
                            items: [
                              for (final entry in sections.entries)
                                LiquidGlassMenuItem(
                                  value: entry.key,
                                  label: entry.value,
                                  icon: switch (entry.key) {
                                    _Section.files => Icons.folder_outlined,
                                    _Section.tools => Icons.terminal,
                                    _Section.details => Icons.info_outline,
                                  },
                                  sfSymbol: switch (entry.key) {
                                    _Section.files => 'folder',
                                    _Section.tools => 'terminal',
                                    _Section.details => 'info.circle',
                                  },
                                  selected: entry.key == section,
                                ),
                            ],
                            onSelected: (value) =>
                                setState(() => _selection = value),
                          ),
                        )
                      : Text(context.strings.details),
                ),
                if (actions != null)
                  Builder(
                    builder: (anchor) {
                      final items = actions(anchor);
                      return items.isEmpty
                          ? const SizedBox.shrink()
                          : LiquidGlassButtonGroup(actions: items);
                    },
                  ),
                LiquidGlassButton(
                  key: const ValueKey('inspector-close'),
                  id: 'inspector-close',
                  icon: Icons.close,
                  sfSymbol: 'xmark',
                  semanticLabel: localizations.closeButtonTooltip,
                  onPressed: widget.onClose,
                ),
              ],
            ),
          ),
          Divider(height: 1, color: colors.separator),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.controller,
    builder: (context, _) {
      final controller = widget.controller;
      final colors = AppColors.of(context);
      final s = context.strings;
      final sections = {
        if (_canReadFiles(controller)) _Section.files: s.files,
        _Section.tools: s.toolOutput,
        _Section.details: s.details,
      };
      final section = sections.containsKey(_selection)
          ? _selection
          : sections.keys.first;
      return DecoratedBox(
        decoration: BoxDecoration(
          border: BorderDirectional(start: BorderSide(color: colors.separator)),
        ),
        child: Padding(
          padding: const EdgeInsetsDirectional.only(start: 1),
          child: Material(
            color: Theme.of(context).scaffoldBackgroundColor,
            child: SafeArea(
              bottom: false,
              child: !controller.valid
                  ? Column(
                      children: [
                        _header(context, sections: sections, section: section),
                        const Expanded(child: HostChangedState()),
                      ],
                    )
                  : AppPageHeaderActions(
                      showSidebar: false,
                      child: InspectorHeaderScope(
                        buildHeader:
                            (context, {title, actions, required showBack}) =>
                                _header(
                                  context,
                                  sections: sections,
                                  section: section,
                                  title: title,
                                  actions: actions,
                                  showBack: showBack,
                                ),
                        // Barriers of routes in this Navigator should only
                        // block semantics of pages in this pane.
                        child: MotionPauseScope(
                          paused: ModalRoute.isCurrentOf(context) == false,
                          child: Semantics(
                            container: true,
                            explicitChildNodes: true,
                            child: Navigator(
                              key: ValueKey(section),
                              onGenerateRoute: (_) => MaterialPageRoute<void>(
                                builder: (context) => switch (section) {
                                  _Section.files => FilesScreen(
                                    host: controller.host,
                                    workspaceId: controller.session.workspaceId,
                                    sessionId: controller.session.id,
                                    openDirectory: true,
                                  ),
                                  _Section.tools => Scaffold(
                                    appBar: InspectorHeaderScope.maybeBuild(
                                      context,
                                    ),
                                    body: _InspectorTools(controller),
                                  ),
                                  _Section.details => AdvancedScreen(
                                    controller: controller,
                                  ),
                                },
                              ),
                            ),
                          ),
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

class _InspectorTools extends StatelessWidget {
  const _InspectorTools(this.controller);
  final ConversationController controller;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) {
      if (!controller.valid) return const HostChangedState();
      final items = controller.items.reversed
          .where((item) => item.tool != null || isToolItem(item))
          .toList();
      final s = context.strings;
      if (items.isEmpty) {
        return EmptyState(icon: Icons.terminal, message: s.noToolOutput);
      }
      return ListView.builder(
        padding: const EdgeInsets.all(12),
        itemCount: items.length,
        itemBuilder: (context, index) {
          final item = items[index];
          return ExpansionTile(
            key: ValueKey(item.id),
            title: Text(
              toolLine(item),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            subtitle: item.toolName == null ? null : Text(item.toolName!),
            childrenPadding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
            expandedCrossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (item.tool case final tool?)
                ToolDetailBody(tool: tool)
              else if (item.content.trim().isNotEmpty)
                SelectableText(item.content)
              else
                Text(s.noToolOutput),
              if (item.truncated) Text(s.truncated),
            ],
          );
        },
      );
    },
  );
}
