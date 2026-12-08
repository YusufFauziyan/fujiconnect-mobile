import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../editing.dart' show curveTable;

/// The master tone curve: five points at fixed input levels (0, ¼, ½, ¾, 1); drag each up or down.
class CurveEditor extends StatefulWidget {
  const CurveEditor({
    super.key,
    required this.points,
    required this.onChanged,
    required this.color,
    this.onStart,
  });

  final List<double> points;
  final void Function(int index, double y) onChanged;
  final Color color;

  /// Called once when a drag or tap begins (e.g. to record an undo step).
  final VoidCallback? onStart;

  @override
  State<CurveEditor> createState() => _CurveEditorState();
}

class _CurveEditorState extends State<CurveEditor> {
  int? _active; // the point being dragged
  bool _began = false; // onStart already sent for this touch (tap-down and drag-start both fire)

  void _begin() {
    if (_began) return;
    _began = true;
    widget.onStart?.call();
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, box) {
        final size = Size(box.maxWidth, box.maxHeight);
        int nearest(Offset p) => (p.dx / size.width * 4).round().clamp(0, 4);
        void move(Offset p, int i) => widget.onChanged(i, (1 - p.dy / size.height).clamp(0.0, 1.0));
        return GestureDetector(
          onPanStart: (d) {
            _begin();
            move(d.localPosition, _active = nearest(d.localPosition));
          },
          onPanUpdate: (d) => move(d.localPosition, _active ?? nearest(d.localPosition)),
          onPanEnd: (_) {
            _active = null;
            _began = false;
          },
          onPanCancel: () => _began = false,
          onTapUp: (_) => _began = false,
          onTapDown: (d) {
            _begin();
            move(d.localPosition, nearest(d.localPosition));
          },
          child: CustomPaint(size: size, painter: _CurvePainter(widget.points, widget.color)),
        );
      },
    );
  }
}

class _CurvePainter extends CustomPainter {
  _CurvePainter(this.points, this.color) : table = curveTable(points);
  final List<double> points;
  final Color color;
  final Uint8List table;

  @override
  void paint(Canvas canvas, Size size) {
    final grid = Paint()
      ..color = Colors.white12
      ..strokeWidth = 1;
    for (var i = 0; i <= 4; i++) {
      final x = size.width * i / 4;
      final y = size.height * i / 4;
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), grid);
      canvas.drawLine(Offset(0, y), Offset(size.width, y), grid);
    }
    canvas.drawLine(Offset(0, size.height), Offset(size.width, 0), grid..color = Colors.white24);
    final path = Path();
    for (var x = 0; x < 256; x++) {
      final p = Offset(size.width * x / 255, size.height * (1 - table[x] / 255));
      x == 0 ? path.moveTo(p.dx, p.dy) : path.lineTo(p.dx, p.dy);
    }
    canvas.drawPath(
      path,
      Paint()
        ..color = Colors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2,
    );
    for (var i = 0; i < 5; i++) {
      final c = Offset(size.width * i / 4, size.height * (1 - points[i]));
      canvas.drawCircle(c, 7, Paint()..color = color);
      canvas.drawCircle(
        c,
        7,
        Paint()
          ..color = Colors.white
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2,
      );
    }
  }

  @override
  bool shouldRepaint(_CurvePainter old) => old.table != table;
}
