import 'dart:math' as math;
import 'dart:ui' show BoxHeightStyle;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../core/strings.dart';

/// Folds the rendered body of a user message while preserving its Markdown
/// layout and links. Attachments are laid out separately by the message card.
class UserMessageFold extends StatefulWidget {
  const UserMessageFold({super.key, required this.child});

  final Widget child;

  @override
  State<UserMessageFold> createState() => _UserMessageFoldState();
}

class _UserMessageFoldState extends State<UserMessageFold>
    with AutomaticKeepAliveClientMixin {
  bool _expanded = false;
  bool _overflows = false;

  @override
  bool get wantKeepAlive => _expanded;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final s = context.strings;
    return _FoldLayout(
      expanded: _expanded,
      onOverflowChanged: (value) {
        if (mounted && _overflows != value) {
          setState(() => _overflows = value);
        }
      },
      children: [
        widget.child,
        ExcludeFocus(
          excluding: !_overflows,
          child: Semantics(
            expanded: _expanded,
            child: TextButton(
              onPressed: () {
                setState(() => _expanded = !_expanded);
                updateKeepAlive();
              },
              child: Text(
                _expanded ? s.workerReportCollapseReply : s.messageShowMore,
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _FoldLayout extends MultiChildRenderObjectWidget {
  const _FoldLayout({
    required this.expanded,
    required this.onOverflowChanged,
    required super.children,
  });

  final bool expanded;
  final ValueChanged<bool> onOverflowChanged;

  @override
  _RenderFold createRenderObject(BuildContext context) =>
      _RenderFold(expanded, onOverflowChanged);

  @override
  void updateRenderObject(BuildContext context, _RenderFold renderObject) {
    renderObject
      ..expanded = expanded
      ..onOverflowChanged = onOverflowChanged;
  }
}

class _RenderFold extends RenderBox
    with
        ContainerRenderObjectMixin<
          RenderBox,
          ContainerBoxParentData<RenderBox>
        > {
  _RenderFold(this._expanded, this.onOverflowChanged);

  ValueChanged<bool> onOverflowChanged;

  bool _expanded;
  bool _overflows = false;
  double _bodyHeight = 0;
  RenderBox get _body => firstChild!;
  RenderBox get _toggle => lastChild!;

  set expanded(bool value) {
    if (_expanded == value) return;
    _expanded = value;
    markNeedsLayout();
  }

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! ContainerBoxParentData<RenderBox>) {
      child.parentData = _FoldParentData();
    }
  }

  @override
  void performLayout() {
    final loose = constraints.loosen();
    _body.layout(loose, parentUsesSize: true);
    _toggle.layout(loose, parentUsesSize: true);
    final cutoff = _lineCutoff(_body);
    final overflows = cutoff != null;
    if (_overflows != overflows) {
      _overflows = overflows;
      markNeedsSemanticsUpdate();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (attached) onOverflowChanged(_overflows);
      });
    }
    _bodyHeight = _expanded ? _body.size.height : cutoff ?? _body.size.height;
    size = constraints.constrain(
      Size(
        _overflows
            ? math.max(_body.size.width, _toggle.size.width)
            : _body.size.width,
        _bodyHeight + (_overflows ? _toggle.size.height : 0),
      ),
    );
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (_bodyHeight < _body.size.height) {
      context.pushClipRect(
        needsCompositing,
        offset,
        Offset.zero & Size(size.width, _bodyHeight),
        (context, offset) => context.paintChild(_body, offset),
      );
    } else {
      context.paintChild(_body, offset);
    }
    if (_overflows) {
      context.paintChild(_toggle, offset.translate(0, _bodyHeight));
    }
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    if (position.dy < _bodyHeight) {
      return _body.hitTest(result, position: position);
    }
    return _overflows &&
        result.addWithPaintOffset(
          offset: Offset(0, _bodyHeight),
          position: position,
          hitTest: (result, offset) =>
              _toggle.hitTest(result, position: offset),
        );
  }

  @override
  void applyPaintTransform(RenderBox child, Matrix4 transform) {
    if (identical(child, _toggle)) {
      transform.translateByDouble(0, _bodyHeight, 0, 1);
    }
  }

  @override
  Rect? describeApproximatePaintClip(RenderObject child) =>
      identical(child, _body) && _bodyHeight < _body.size.height
      ? Offset.zero & Size(size.width, _bodyHeight)
      : null;

  @override
  void visitChildrenForSemantics(RenderObjectVisitor visitor) {
    visitor(_body);
    if (_overflows) visitor(_toggle);
  }
}

class _FoldParentData extends ContainerBoxParentData<RenderBox> {}

/// The visual rows can span multiple render objects, for example a list marker
/// or adjoining table cells. Combine their overlapping vertical intervals.
double? _lineCutoff(RenderBox body) {
  const limit = 10;
  final lines = <Rect>[];

  void visit(RenderObject node) {
    if (node is RenderEditable) {
      if (node.plainText.isEmpty) return;
      final transform = node.getTransformTo(body);
      final movement = node.startVerticalCaretMovement(
        const TextPosition(offset: 0),
      );
      for (var i = 0; i <= limit; i++) {
        final position = movement.current;
        final end = node
            .getEndpointsForSelection(
              TextSelection.collapsed(
                offset: position.offset,
                affinity: position.affinity,
              ),
            )
            .single
            .point
            .dy;
        final line = Rect.fromLTRB(0, end - node.preferredLineHeight, 0, end);
        lines.add(MatrixUtils.transformRect(transform, line));
        if (!movement.moveNext()) break;
      }
      return;
    }
    if (node is RenderParagraph) {
      final text = node.text.toPlainText(includeSemanticsLabels: false);
      if (text.isEmpty) return;
      final transform = node.getTransformTo(body);
      final boxes = node.getBoxesForSelection(
        TextSelection(baseOffset: 0, extentOffset: text.length),
        boxHeightStyle: BoxHeightStyle.max,
      );
      for (final box in boxes) {
        lines.add(MatrixUtils.transformRect(transform, box.toRect()));
      }
      return;
    }
    node.visitChildren(visit);
  }

  visit(body);
  lines.sort((a, b) => a.top.compareTo(b.top));
  var rows = 0;
  Rect? anchor;
  var bottom = double.negativeInfinity;
  for (final line in lines) {
    // Parallel text in a list or table can sit slightly above or below the
    // row's first baseline. Compare against that row, not a growing union.
    if (anchor == null ||
        line.top - anchor.top >= math.min(anchor.height, line.height) / 2) {
      if (rows == limit) return bottom.clamp(0.0, body.size.height);
      rows++;
      anchor = line;
      bottom = line.bottom;
    } else {
      bottom = math.max(bottom, line.bottom);
    }
  }
  return null;
}
