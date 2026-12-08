import 'package:flutter/material.dart';

/// The whole photo is [Rect.fromLTWH(0, 0, 1, 1)]; a crop is a normalized rect inside it.
const fullCrop = Rect.fromLTWH(0, 0, 1, 1);
const _minSide = 0.05;

/// The largest centred crop with [aspect] (width / height in pixels) for a photo of [image] size.
Rect cropForAspect(Size image, double? aspect) {
  if (aspect == null) return fullCrop;
  final imageAspect = image.width / image.height;
  final w = aspect > imageAspect ? 1.0 : aspect / imageAspect;
  final h = aspect > imageAspect ? imageAspect / aspect : 1.0;
  return Rect.fromLTWH((1 - w) / 2, (1 - h) / 2, w, h);
}

/// A crop frame over the photo: drag inside to move it, drag a corner to resize (keeping
/// [aspect] when set), or pinch anywhere with two fingers to resize and move it (keeps its shape). [child] is the full photo, drawn to fill the photo's own aspect ratio.
class CropEditor extends StatefulWidget {
  const CropEditor({
    super.key,
    required this.imageSize,
    required this.rect,
    required this.aspect,
    required this.onChanged,
    required this.child,
    this.onStart,
  });

  final Size imageSize; // upright, in pixels
  final Rect rect;
  final double? aspect;
  final ValueChanged<Rect> onChanged;
  final Widget child;

  /// Called once when a move or resize begins (e.g. to record an undo step).
  final VoidCallback? onStart;

  @override
  State<CropEditor> createState() => _CropEditorState();
}

class _CropEditorState extends State<CropEditor> {
  int? _corner; // 0 top-left, 1 top-right, 2 bottom-right, 3 bottom-left
  bool _moving = false;
  bool _pinching = false; // stays set until every finger is up, so a leftover finger can't jump a corner
  Rect _pinchStart = fullCrop;
  Offset _pinchAnchor = Offset.zero; // focal point relative to the crop at pinch start (0..1)

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, box) {
        // Inset so the corner handles stay reachable at the edges.
        final area = Rect.fromLTWH(16, 16, box.maxWidth - 32, box.maxHeight - 32);
        final fitted = applyBoxFit(BoxFit.contain, widget.imageSize, area.size).destination;
        final img = Alignment.center.inscribe(fitted, area);
        Rect toScreen(Rect r) => Rect.fromLTWH(
          img.left + r.left * img.width,
          img.top + r.top * img.height,
          r.width * img.width,
          r.height * img.height,
        );
        Offset toNorm(Offset p) => Offset(
          ((p.dx - img.left) / img.width).clamp(0.0, 1.0),
          ((p.dy - img.top) / img.height).clamp(0.0, 1.0),
        );

        void start(Offset p) {
          final s = toScreen(widget.rect);
          final corners = [s.topLeft, s.topRight, s.bottomRight, s.bottomLeft];
          var best = -1;
          var bestDist = 36.0;
          for (var i = 0; i < 4; i++) {
            final d = (corners[i] - p).distance;
            if (d < bestDist) {
              best = i;
              bestDist = d;
            }
          }
          _corner = best >= 0 ? best : null;
          _moving = _corner == null && s.contains(p);
          if (_corner != null || _moving) widget.onStart?.call();
        }

        void beginPinch(Offset focal) {
          if (!_pinching) widget.onStart?.call();
          _pinching = true;
          _corner = null;
          _moving = false;
          final r = _pinchStart = widget.rect;
          final f = toNorm(focal);
          _pinchAnchor = Offset((f.dx - r.left) / r.width, (f.dy - r.top) / r.height);
        }

        void pinch(ScaleUpdateDetails d) {
          final r = _pinchStart;
          // Uniform scale in normalized space keeps the pixel aspect, so presets stay exact.
          final maxK = [1 / r.width, 1 / r.height].reduce((a, b) => a < b ? a : b);
          final minK = [_minSide / r.width, _minSide / r.height].reduce((a, b) => a > b ? a : b);
          final k = d.scale.clamp(minK, maxK);
          final w = r.width * k, h = r.height * k;
          final f = toNorm(d.localFocalPoint);
          widget.onChanged(
            Rect.fromLTWH(
              (f.dx - _pinchAnchor.dx * w).clamp(0.0, 1 - w),
              (f.dy - _pinchAnchor.dy * h).clamp(0.0, 1 - h),
              w,
              h,
            ),
          );
        }

        void update(ScaleUpdateDetails d) {
          if (d.pointerCount >= 2 && !_pinching) beginPinch(d.localFocalPoint);
          if (_pinching) {
            if (d.pointerCount >= 2) pinch(d);
            return;
          }
          final r = widget.rect;
          if (_moving) {
            final dx = d.focalPointDelta.dx / img.width;
            final dy = d.focalPointDelta.dy / img.height;
            widget.onChanged(
              Rect.fromLTWH(
                (r.left + dx).clamp(0.0, 1 - r.width),
                (r.top + dy).clamp(0.0, 1 - r.height),
                r.width,
                r.height,
              ),
            );
            return;
          }
          final c = _corner;
          if (c == null) return;
          // The opposite corner stays put; the dragged one follows the finger.
          final anchor = [r.bottomRight, r.bottomLeft, r.topLeft, r.topRight][c];
          final m = toNorm(d.localFocalPoint);
          final sx = c == 1 || c == 2 ? 1.0 : -1.0; // direction from the anchor
          final sy = c == 2 || c == 3 ? 1.0 : -1.0;
          final roomX = sx > 0 ? 1 - anchor.dx : anchor.dx;
          final roomY = sy > 0 ? 1 - anchor.dy : anchor.dy;
          var w = ((m.dx - anchor.dx) * sx).clamp(_minSide, roomX);
          var h = ((m.dy - anchor.dy) * sy).clamp(_minSide, roomY);
          final a = widget.aspect;
          if (a != null) {
            // Keep the pixel aspect: h = w * W / (a * H); shrink both if that runs out of room.
            final k = widget.imageSize.width / (a * widget.imageSize.height);
            h = w * k;
            if (h > roomY) {
              h = roomY;
              w = h / k;
            }
          }
          widget.onChanged(
            Rect.fromLTWH(sx > 0 ? anchor.dx : anchor.dx - w, sy > 0 ? anchor.dy : anchor.dy - h, w, h),
          );
        }

        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onScaleStart: (d) {
            if (d.pointerCount >= 2 || _pinching) {
              if (d.pointerCount >= 2) beginPinch(d.localFocalPoint);
            } else {
              start(d.localFocalPoint);
            }
          },
          onScaleUpdate: update,
          onScaleEnd: (d) {
            _corner = null;
            _moving = false;
            if (d.pointerCount == 0) _pinching = false;
          },
          child: Stack(
            children: [
              Positioned.fromRect(rect: img, child: widget.child),
              Positioned.fill(child: CustomPaint(painter: _CropPainter(toScreen(widget.rect)))),
            ],
          ),
        );
      },
    );
  }
}

class _CropPainter extends CustomPainter {
  _CropPainter(this.crop);
  final Rect crop;

  @override
  void paint(Canvas canvas, Size size) {
    final dim = Paint()..color = Colors.black.withValues(alpha: 0.55);
    canvas.drawPath(
      Path.combine(PathOperation.difference, Path()..addRect(Offset.zero & size), Path()..addRect(crop)),
      dim,
    );
    final line = Paint()
      ..color = Colors.white30
      ..strokeWidth = 1;
    for (var i = 1; i < 3; i++) {
      final x = crop.left + crop.width * i / 3;
      final y = crop.top + crop.height * i / 3;
      canvas.drawLine(Offset(x, crop.top), Offset(x, crop.bottom), line);
      canvas.drawLine(Offset(crop.left, y), Offset(crop.right, y), line);
    }
    canvas.drawRect(
      crop,
      Paint()
        ..color = Colors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5,
    );
    final handle = Paint()
      ..color = Colors.white
      ..strokeWidth = 4
      ..strokeCap = StrokeCap.round;
    const l = 18.0;
    for (final (c, dx, dy) in [
      (crop.topLeft, 1.0, 1.0),
      (crop.topRight, -1.0, 1.0),
      (crop.bottomRight, -1.0, -1.0),
      (crop.bottomLeft, 1.0, -1.0),
    ]) {
      canvas.drawLine(c, c + Offset(l * dx, 0), handle);
      canvas.drawLine(c, c + Offset(0, l * dy), handle);
    }
  }

  @override
  bool shouldRepaint(_CropPainter old) => old.crop != crop;
}
