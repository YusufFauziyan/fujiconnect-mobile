import 'package:flutter/material.dart';

/// One erase stroke: display-normalized points (0..1, top-left origin) and the brush radius as a
/// fraction of the photo's longest side.
typedef EraseStrokeInput = ({List<Offset> points, double radius});

/// Brush over the photo for the object eraser. The photo is laid out like the crop editor (whole,
/// fitted). One finger paints; two fingers pinch-zoom and pan to reach small objects. The brush
/// keeps its size on screen, so zoomed-in strokes are finer on the photo.
class EraseEditor extends StatefulWidget {
  const EraseEditor({
    super.key,
    required this.imageSize,
    required this.radius,
    required this.onStroke,
    required this.child,
    this.pending,
  });

  final Size imageSize; // as displayed (after quarter turns), in pixels
  final double radius; // brush radius at 1×, as a fraction of the photo's longest side
  final ValueChanged<EraseStrokeInput> onStroke;
  final Widget child;

  /// A stroke already sent but not rendered yet: kept painted so the brush doesn't vanish.
  final EraseStrokeInput? pending;

  @override
  State<EraseEditor> createState() => _EraseEditorState();
}

class _EraseEditorState extends State<EraseEditor> {
  static const _maxZoom = 6.0;
  final _points = <Offset>[];
  double _scale = 1;
  Offset _offset = Offset.zero; // screen = local * scale + offset

  // Pinch state.
  int _pointers = 0;
  bool _zooming = false; // set by a second finger; painting waits until every finger is up
  double _startScale = 1;
  Offset _startOffset = Offset.zero;
  Offset _startFocal = Offset.zero;

  Offset _clampOffset(Offset o, Size box) =>
      Offset(o.dx.clamp(box.width * (1 - _scale), 0.0), o.dy.clamp(box.height * (1 - _scale), 0.0));

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, box) {
        final size = box.biggest;
        final area = Offset.zero & size;
        final fitted = applyBoxFit(BoxFit.contain, widget.imageSize, area.size).destination;
        final img = Alignment.center.inscribe(fitted, area);
        final longSide = img.width > img.height ? img.width : img.height;
        Offset toNorm(Offset screen) {
          final p = (screen - _offset) / _scale;
          return Offset(
            ((p.dx - img.left) / img.width).clamp(0.0, 1.0),
            ((p.dy - img.top) / img.height).clamp(0.0, 1.0),
          );
        }

        final radius = widget.radius / _scale; // same size on screen at any zoom
        return Listener(
          onPointerDown: (_) => _pointers++,
          onPointerUp: (_) => _onPointerGone(),
          onPointerCancel: (_) => _onPointerGone(),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapUp: (d) => widget.onStroke((points: [toNorm(d.localPosition)], radius: radius)),
            onScaleStart: (d) {
              if (d.pointerCount >= 2 || _zooming) {
                _beginZoom(d.localFocalPoint);
              } else {
                setState(
                  () => _points
                    ..clear()
                    ..add(toNorm(d.localFocalPoint)),
                );
              }
            },
            onScaleUpdate: (d) {
              if (d.pointerCount >= 2 && !_zooming) _beginZoom(d.localFocalPoint);
              if (_zooming) {
                setState(() {
                  _scale = (_startScale * d.scale).clamp(1.0, _maxZoom);
                  final local = (_startFocal - _startOffset) / _startScale; // point under the fingers
                  _offset = _clampOffset(d.localFocalPoint - local * _scale, size);
                });
              } else if (_points.isNotEmpty) {
                setState(() => _points.add(toNorm(d.localFocalPoint)));
              }
            },
            onScaleEnd: (_) {
              if (!_zooming && _points.isNotEmpty) {
                widget.onStroke((points: List.of(_points), radius: radius));
              }
              setState(_points.clear);
            },
            child: ClipRect(
              child: Stack(
                children: [
                  Transform(
                    transform: Matrix4.identity()
                      ..translateByDouble(_offset.dx, _offset.dy, 0, 1)
                      ..scaleByDouble(_scale, _scale, 1, 1),
                    child: SizedBox.fromSize(
                      size: size,
                      child: Stack(
                        children: [
                          Positioned.fromRect(rect: img, child: widget.child),
                          Positioned.fromRect(
                            rect: img,
                            child: IgnorePointer(
                              child: CustomPaint(
                                painter: _StrokePainter([
                                  if (widget.pending case final p?) (p.points, p.radius * longSide),
                                  if (_points.isNotEmpty && !_zooming) (_points, radius * longSide),
                                ]),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  if (_scale > 1.01)
                    Positioned(
                      top: 10,
                      right: 10,
                      child: GestureDetector(
                        onTap: () => setState(() {
                          _scale = 1;
                          _offset = Offset.zero;
                        }),
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                          decoration: BoxDecoration(
                            color: Colors.black54,
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: const Text('1×', style: TextStyle(color: Colors.white, fontSize: 12)),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  void _beginZoom(Offset focal) => setState(() {
    _zooming = true;
    _points.clear(); // a second finger turns a started stroke into a pinch
    _startScale = _scale;
    _startOffset = _offset;
    _startFocal = focal;
  });

  void _onPointerGone() {
    _pointers = (_pointers - 1).clamp(0, 10);
    if (_pointers == 0) _zooming = false;
  }
}

class _StrokePainter extends CustomPainter {
  _StrokePainter(this.strokes);
  final List<(List<Offset>, double)> strokes; // points (normalized) and radius in local pixels

  @override
  void paint(Canvas canvas, Size size) {
    for (final (pts0, radius) in strokes) {
      final paint = Paint()
        ..color = const Color(0x88FF3B5C)
        ..strokeWidth = radius * 2
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round;
      final pts = [for (final p in pts0) Offset(p.dx * size.width, p.dy * size.height)];
      if (pts.length == 1) {
        canvas.drawCircle(pts.first, radius, paint);
      } else {
        canvas.drawPath(Path()..addPolygon(pts, false), paint..style = PaintingStyle.stroke);
      }
    }
  }

  @override
  bool shouldRepaint(_StrokePainter old) => true;
}
