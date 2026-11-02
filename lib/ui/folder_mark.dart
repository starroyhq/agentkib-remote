import 'package:flutter/widgets.dart';

/// A folder drawn open or closed, the same shapes as the desktop directory's
/// Lucide `Folder` and `FolderOpen` icons (Lucide, ISC license): a 24-unit
/// outline with a 2-unit round stroke, scaled to [size].
class FolderMark extends StatelessWidget {
  const FolderMark({
    super.key,
    required this.open,
    required this.color,
    this.size = 18,
  });
  final bool open;
  final Color color;
  final double size;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: CustomPaint(
      size: Size.square(size),
      painter: _FolderPainter(open: open, color: color),
    ),
  );
}

class _FolderPainter extends CustomPainter {
  const _FolderPainter({required this.open, required this.color});
  final bool open;
  final Color color;

  static const _corner = Radius.circular(2);

  // M20 20a2 2 0 0 0 2-2V8a2 2 0 0 0-2-2h-7.9a2 2 0 0 1-1.69-.9L9.6 3.9
  // A2 2 0 0 0 7.93 3H4a2 2 0 0 0-2 2v13a2 2 0 0 0 2 2Z
  static Path _closed() => Path()
    ..moveTo(20, 20)
    ..relativeArcToPoint(const Offset(2, -2), radius: _corner, clockwise: false)
    ..lineTo(22, 8)
    ..relativeArcToPoint(
      const Offset(-2, -2),
      radius: _corner,
      clockwise: false,
    )
    ..relativeLineTo(-7.9, 0)
    ..relativeArcToPoint(const Offset(-1.69, -.9), radius: _corner)
    ..lineTo(9.6, 3.9)
    ..arcToPoint(const Offset(7.93, 3), radius: _corner, clockwise: false)
    ..lineTo(4, 3)
    ..relativeArcToPoint(const Offset(-2, 2), radius: _corner, clockwise: false)
    ..relativeLineTo(0, 13)
    ..relativeArcToPoint(const Offset(2, 2), radius: _corner, clockwise: false)
    ..close();

  // m6 14 1.5-2.9A2 2 0 0 1 9.24 10H20a2 2 0 0 1 1.94 2.5l-1.54 6
  // a2 2 0 0 1-1.95 1.5H4a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2h3.9
  // a2 2 0 0 1 1.69.9l.81 1.2a2 2 0 0 0 1.67.9H18a2 2 0 0 1 2 2v2
  static Path _open() => Path()
    ..moveTo(6, 14)
    ..relativeLineTo(1.5, -2.9)
    ..arcToPoint(const Offset(9.24, 10), radius: _corner)
    ..lineTo(20, 10)
    ..relativeArcToPoint(const Offset(1.94, 2.5), radius: _corner)
    ..relativeLineTo(-1.54, 6)
    ..relativeArcToPoint(const Offset(-1.95, 1.5), radius: _corner)
    ..lineTo(4, 20)
    ..relativeArcToPoint(const Offset(-2, -2), radius: _corner)
    ..lineTo(2, 5)
    ..relativeArcToPoint(const Offset(2, -2), radius: _corner)
    ..relativeLineTo(3.9, 0)
    ..relativeArcToPoint(const Offset(1.69, .9), radius: _corner)
    ..relativeLineTo(.81, 1.2)
    ..relativeArcToPoint(
      const Offset(1.67, .9),
      radius: _corner,
      clockwise: false,
    )
    ..lineTo(18, 6)
    ..relativeArcToPoint(const Offset(2, 2), radius: _corner)
    ..relativeLineTo(0, 2);

  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / 24, size.height / 24);
    canvas.drawPath(
      open ? _open() : _closed(),
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );
  }

  @override
  bool shouldRepaint(_FolderPainter old) =>
      old.open != open || old.color != color;
}
