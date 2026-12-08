import 'dart:math' as math;
import 'dart:typed_data';

/// Slider adjustments in the order the shader reads them. Each runs -1..1 except sharpness (0..1).
const editKeys = [
  'exposure',
  'contrast',
  'highlights',
  'shadows',
  'saturation',
  'warmth',
  'tint',
  'sharpness',
  'fade',
  'vignette',
  'face',
  'background',
];

/// Keys that need a detected face or person in the photo.
const subjectKeys = {'face', 'background'};

/// A photo edit: slider values plus a master tone curve through five points at x = 0, ¼, ½, ¾, 1.
class EditValues {
  EditValues([Map<String, double>? values, List<double>? curve])
    : values = {...?values},
      curve = List.of(curve ?? identityCurve);

  static const identityCurve = [0.0, 0.25, 0.5, 0.75, 1.0];

  final Map<String, double> values;
  final List<double> curve;

  double operator [](String key) => values[key] ?? 0;

  EditValues copy() => EditValues(values, curve);

  bool get isIdentity =>
      editKeys.every((k) => this[k] == 0) && Iterable.generate(5).every((i) => curve[i] == identityCurve[i]);

  Map<String, Object> toJson() => {...values, 'curve': curve};

  factory EditValues.fromJson(Map<String, dynamic> json) => EditValues({
    for (final k in editKeys) k: (json[k] as num?)?.toDouble() ?? 0,
  }, (json['curve'] as List?)?.map((e) => (e as num).toDouble()).toList());
}

/// Built-in looks, in the styles popular photo apps offer (fresh, film, mono…). The names and
/// values are this app's own: generic on purpose, not another app's filters or camera film modes.
final builtInPresets = <String, EditValues>{
  // Fresh & bright
  'Fresh': EditValues({
    'exposure': 0.12,
    'contrast': -0.1,
    'highlights': -0.15,
    'shadows': 0.2,
    'warmth': -0.05,
  }),
  'Airy': EditValues({'exposure': 0.2, 'contrast': -0.2, 'saturation': -0.15, 'warmth': -0.08, 'fade': 0.15}),
  'Clear': EditValues({
    'contrast': 0.1,
    'highlights': -0.2,
    'shadows': 0.15,
    'saturation': 0.1,
    'sharpness': 0.4,
  }),
  'Vivid': EditValues({'contrast': 0.15, 'saturation': 0.35, 'sharpness': 0.2}),
  // Warm
  'Peach': EditValues({'exposure': 0.1, 'warmth': 0.15, 'tint': 0.15, 'saturation': 0.05, 'fade': 0.1}),
  'Milk Tea': EditValues({'warmth': 0.25, 'saturation': -0.25, 'fade': 0.2, 'contrast': -0.05}),
  'Warm': EditValues({'warmth': 0.4, 'saturation': 0.1, 'fade': 0.1}),
  'Sunset': EditValues({'warmth': 0.5, 'tint': 0.1, 'saturation': 0.2, 'contrast': 0.1}),
  // Cool & moody
  'Cool': EditValues({'warmth': -0.35, 'tint': -0.05, 'contrast': 0.05}),
  'Moody': EditValues({
    'exposure': -0.15,
    'contrast': 0.2,
    'shadows': -0.1,
    'saturation': -0.3,
    'warmth': -0.1,
  }),
  'Punchy': EditValues(
    {'contrast': 0.3, 'shadows': -0.15, 'saturation': 0.2},
    [0, 0.2, 0.5, 0.8, 1],
  ),
  // Film & vintage
  'Film': EditValues(
    {'contrast': 0.1, 'warmth': 0.1, 'saturation': -0.1},
    [0.06, 0.26, 0.5, 0.74, 0.96],
  ),
  'Retro': EditValues(
    {'warmth': 0.3, 'tint': 0.08, 'saturation': -0.2, 'fade': 0.3},
    [0.05, 0.25, 0.52, 0.77, 0.94],
  ),
  'Faded': EditValues({'fade': 0.5, 'contrast': -0.15, 'saturation': -0.2}),
  'Matte': EditValues({'fade': 0.25, 'saturation': -0.05}, [0.08, 0.27, 0.5, 0.73, 0.95]),
  // Portrait: needs a face or person in the photo; elsewhere these only change color and tone.
  'Portrait': EditValues({'face': 0.4, 'background': -0.35, 'warmth': 0.05}),
  'Spotlight': EditValues({'face': 0.3, 'background': -0.6, 'contrast': 0.1}),
  'Soft Glow': EditValues({'face': 0.45, 'background': -0.15, 'exposure': 0.05, 'fade': 0.15, 'warmth': 0.1}),
  // Black & white
  'Mono': EditValues({'saturation': -1, 'contrast': 0.15}),
  'Mono Soft': EditValues({'saturation': -1, 'fade': 0.35, 'contrast': -0.1}),
  'Noir': EditValues(
    {'saturation': -1, 'contrast': 0.4, 'shadows': -0.2},
    [0, 0.18, 0.5, 0.82, 1],
  ),
};

/// The tone curve as a 256-entry lookup table (input level → output level), using monotone cubic
/// interpolation (Fritsch–Carlson) so the curve never overshoots between its points.
Uint8List curveTable(List<double> ys) {
  final n = ys.length;
  final h = 1 / (n - 1);
  final d = [for (var i = 0; i < n - 1; i++) (ys[i + 1] - ys[i]) / h];
  final m = List<double>.filled(n, 0);
  m[0] = d[0];
  m[n - 1] = d[n - 2];
  for (var i = 1; i < n - 1; i++) {
    m[i] = d[i - 1] * d[i] <= 0 ? 0 : (d[i - 1] + d[i]) / 2;
  }
  for (var i = 0; i < n - 1; i++) {
    if (d[i] == 0) {
      m[i] = 0;
      m[i + 1] = 0;
      continue;
    }
    final a = m[i] / d[i];
    final b = m[i + 1] / d[i];
    final s = a * a + b * b;
    if (s > 9) {
      final t = 3 / math.sqrt(s);
      m[i] = t * a * d[i];
      m[i + 1] = t * b * d[i];
    }
  }
  final out = Uint8List(256);
  for (var x = 0; x < 256; x++) {
    final t = x / 255;
    final i = math.min((t / h).floor(), n - 2);
    final u = (t - i * h) / h;
    final u2 = u * u;
    final u3 = u2 * u;
    final y =
        (2 * u3 - 3 * u2 + 1) * ys[i] +
        (u3 - 2 * u2 + u) * h * m[i] +
        (-2 * u3 + 3 * u2) * ys[i + 1] +
        (u3 - u2) * h * m[i + 1];
    out[x] = (y.clamp(0.0, 1.0) * 255).round();
  }
  return out;
}
