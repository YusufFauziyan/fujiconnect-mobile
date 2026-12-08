import '../editing.dart' show curveTable;

/// Photo adjustments and presets modeled after Meitu's `colorAdjustParams` and toning pipeline
/// (Light, Comparison/Contrast, Saturation, Temperature, Tone/Tint, HighLight, Shadows, Fade, DarkCorner).
class PhotoAdjustments {
  const PhotoAdjustments({
    this.brightness = 0,
    this.contrast = 0,
    this.saturation = 0,
    this.temperature = 0,
    this.tint = 0,
    this.highlights = 0,
    this.shadows = 0,
    this.fade = 0,
    this.vignette = 0,
    this.smooth = 0,
    this.clarity = 0,
    this.curve = identityCurve,
  });

  /// Five tone-curve points (output level at input 0, ¼, ½, ¾, 1).
  static const identityCurve = [0.0, 0.25, 0.5, 0.75, 1.0];

  final double brightness;
  final double contrast;
  final double saturation;
  final double temperature;
  final double tint;
  final double highlights;
  final double shadows;
  final double fade;
  final double vignette;

  /// Softens skin and fine texture (0..1). Spatial, so not part of [buildColorMatrix]; presets use
  /// it on the detected subject only.
  final double smooth;

  /// Local micro-contrast / object texture pop (0..1). Applied in the native CoreImage pipeline.
  final double clarity;

  /// Master tone curve (see [identityCurve]). Non-linear, so not part of [buildColorMatrix].
  final List<double> curve;

  bool get curveIsIdentity => Iterable.generate(5).every((i) => (curve[i] - identityCurve[i]).abs() < 1e-4);

  bool get isIdentity =>
      brightness == 0 &&
      contrast == 0 &&
      saturation == 0 &&
      temperature == 0 &&
      tint == 0 &&
      highlights == 0 &&
      shadows == 0 &&
      fade == 0 &&
      vignette == 0 &&
      smooth == 0 &&
      clarity == 0 &&
      curveIsIdentity;

  PhotoAdjustments copyWith({
    double? brightness,
    double? contrast,
    double? saturation,
    double? temperature,
    double? tint,
    double? highlights,
    double? shadows,
    double? fade,
    double? vignette,
    double? smooth,
    double? clarity,
    List<double>? curve,
  }) => PhotoAdjustments(
    brightness: brightness ?? this.brightness,
    contrast: contrast ?? this.contrast,
    saturation: saturation ?? this.saturation,
    temperature: temperature ?? this.temperature,
    tint: tint ?? this.tint,
    highlights: highlights ?? this.highlights,
    shadows: shadows ?? this.shadows,
    fade: fade ?? this.fade,
    vignette: vignette ?? this.vignette,
    smooth: smooth ?? this.smooth,
    clarity: clarity ?? this.clarity,
    curve: curve ?? this.curve,
  );

  Map<String, dynamic> toMap() => {
    'brightness': brightness,
    'contrast': contrast,
    'saturation': saturation,
    'temperature': temperature,
    'tint': tint,
    'highlights': highlights,
    'shadows': shadows,
    'fade': fade,
    'vignette': vignette,
    'smooth': smooth,
    'clarity': clarity,
    'curve': curve,
  };

  /// [toMap] plus the curve as the exact 256-entry table the live preview uses, for the native render.
  Map<String, dynamic> toNative() => {...toMap(), if (!curveIsIdentity) 'curveLut': curveTable(curve)};

  /// Stacks two adjustment sets (a global look plus a subject/background offset).
  PhotoAdjustments operator +(PhotoAdjustments o) => PhotoAdjustments(
    brightness: brightness + o.brightness,
    contrast: contrast + o.contrast,
    saturation: saturation + o.saturation,
    temperature: temperature + o.temperature,
    tint: tint + o.tint,
    highlights: highlights + o.highlights,
    shadows: shadows + o.shadows,
    fade: fade + o.fade,
    vignette: vignette + o.vignette,
    smooth: smooth + o.smooth,
    clarity: clarity + o.clarity,
    curve: [for (var i = 0; i < 5; i++) (curve[i] + o.curve[i] - identityCurve[i]).clamp(0.0, 1.0)],
  );

  /// Scales every adjustment, e.g. a preset applied at 80% strength.
  PhotoAdjustments operator *(double k) => PhotoAdjustments(
    brightness: brightness * k,
    contrast: contrast * k,
    saturation: saturation * k,
    temperature: temperature * k,
    tint: tint * k,
    highlights: highlights * k,
    shadows: shadows * k,
    fade: fade * k,
    vignette: vignette * k,
    smooth: smooth * k,
    clarity: clarity * k,
    curve: [for (var i = 0; i < 5; i++) identityCurve[i] + (curve[i] - identityCurve[i]) * k],
  );

  /// The offset that gives this set when stacked on [base] with `+` (the inverse of `+`).
  PhotoAdjustments relativeTo(PhotoAdjustments base) => PhotoAdjustments(
    brightness: brightness - base.brightness,
    contrast: contrast - base.contrast,
    saturation: saturation - base.saturation,
    temperature: temperature - base.temperature,
    tint: tint - base.tint,
    highlights: highlights - base.highlights,
    shadows: shadows - base.shadows,
    fade: fade - base.fade,
    vignette: vignette - base.vignette,
    smooth: smooth - base.smooth,
    clarity: clarity - base.clarity,
    curve: [for (var i = 0; i < 5; i++) identityCurve[i] + curve[i] - base.curve[i]],
  );

  factory PhotoAdjustments.fromMap(Map<String, dynamic> m) {
    double g(String k) => (m[k] as num?)?.toDouble() ?? 0;
    return PhotoAdjustments(
      brightness: g('brightness'),
      contrast: g('contrast'),
      saturation: g('saturation'),
      temperature: g('temperature'),
      tint: g('tint'),
      highlights: g('highlights'),
      shadows: g('shadows'),
      fade: g('fade'),
      vignette: g('vignette'),
      smooth: g('smooth'),
      clarity: g('clarity'),
      curve: m['curve'] is List && (m['curve'] as List).length == 5
          ? [for (final y in m['curve'] as List) (y as num).toDouble()]
          : identityCurve,
    );
  }
}

/// Ricoh portrait look, fitted across real Meitu before/after pairs (`DSCF9770 3.JPG` ->
/// `IMG_4057 2.JPG` plus indoor/night/outdoor bright-face references) and tuned with per-photo
/// adaptive luminance in `Pipeline.render`:
/// - background: crisp S-curve contrast & object micro-clarity without overall darkening;
/// - person: clean fabric/hair definition and soft portrait fill-flash lighting;
/// - skin (face, chin/jaw, neck, arms, legs): natural texture smooth and adaptive tone
///   that lifts underexposed/backlit faces without over-editing, while keeping lips rosy.
const ricohLook = (
  background: PhotoAdjustments(
    curve: [0.0, 0.18, 0.45, 0.77, 0.95],
    saturation: -0.09,
    temperature: -0.08,
    clarity: 0.24,
  ),
  person: PhotoAdjustments(
    curve: [0.0, 0.19, 0.47, 0.76, 0.94],
    saturation: -0.18,
    temperature: -0.07,
    clarity: 0.16,
  ),
  skin: PhotoAdjustments(
    curve: [0.02, 0.34, 0.60, 0.82, 0.945],
    saturation: 0.03,
    temperature: 0.025,
    tint: 0.075,
    smooth: 0.36,
  ),
);

/// The editor's default strength (80%) reproduces [ricohLook] exactly; 100% goes a bit further.
const ricohFitStrength = 0.8;
final _ricoh = PhotoPreset(
  id: 'ricoh',
  name: 'Ricoh',
  adaptive: true,
  lutModel: 'ricoh',
  adjustments: ricohLook.background * (1 / ricohFitStrength),
  subject: ricohLook.person.relativeTo(ricohLook.background) * (1 / ricohFitStrength),
  skin: ricohLook.skin.relativeTo(ricohLook.background) * (1 / ricohFitStrength),
);

final _filmFlash = PhotoPreset(
  id: 'film_flash',
  name: 'Film Flash',
  adaptive: true,
  lutModel: 'film_flash',
  adjustments: const PhotoAdjustments(
    curve: [0.0, 0.19, 0.47, 0.84, 0.99],
    contrast: 0.10,
    saturation: 0.04,
    temperature: -0.05,
  ),
  subject: const PhotoAdjustments(brightness: 0.06),
  skin: const PhotoAdjustments(brightness: 0.10, temperature: 0.04, smooth: 0.36),
);

final _g7x = PhotoPreset(
  id: 'g7x',
  name: 'G7x',
  adaptive: true,
  lutModel: 'g7x',
  adjustments: const PhotoAdjustments(
    curve: [0.0, 0.19, 0.48, 0.86, 0.995],
    contrast: 0.12,
    saturation: 0.05,
    temperature: -0.04,
    highlights: 0.06,
  ),
  subject: const PhotoAdjustments(brightness: 0.07),
  skin: const PhotoAdjustments(brightness: 0.12, temperature: 0.05, smooth: 0.38),
);

final _flashGlow = PhotoPreset(
  id: 'flash_glow',
  name: 'Flash Glow',
  adaptive: true,
  lutModel: 'flash_glow',
  adjustments: const PhotoAdjustments(
    curve: [0.0, 0.26, 0.56, 0.81, 1.0],
    brightness: 0.05,
    temperature: -0.04,
  ),
  subject: const PhotoAdjustments(brightness: 0.05),
  skin: const PhotoAdjustments(brightness: 0.09, tint: 0.04, smooth: 0.36),
);

/// Aceng Flash: on-camera flash portrait. Native render (`renderAcengFlash`) lights the person,
/// darkens the background a little, brightens and smooths skin, with feathered region edges. The
/// adjustments here only drive the instant GPU preview while a slider moves.
final _acengFlash = PhotoPreset(
  id: 'aceng_flash',
  name: 'Aceng Flash',
  adaptive: true,
  lutModel: 'aceng_flash',
  adjustments: const PhotoAdjustments(curve: [0.0, 0.14, 0.35, 0.63, 0.94], vignette: 0.35),
  subject: const PhotoAdjustments(brightness: 0.10, shadows: 0.10),
  skin: const PhotoAdjustments(brightness: 0.08, tint: 0.04, smooth: 0.40),
);

/// Dreamy: soft pastel daydream (milky fade, peach-pink cast, lavender skies, glow). Native render
/// (`renderDreamy`) does the real look; the adjustments here only drive the instant GPU preview.
final _dreamy = PhotoPreset(
  id: 'dreamy',
  name: 'Dreamy',
  adaptive: true,
  lutModel: 'dreamy',
  adjustments: const PhotoAdjustments(
    curve: [0.10, 0.37, 0.61, 0.80, 0.91],
    saturation: -0.15,
    temperature: 0.06,
    tint: 0.08,
  ),
  skin: const PhotoAdjustments(smooth: 0.30),
);

class PhotoPreset {
  const PhotoPreset({
    required this.id,
    required this.name,
    required this.adjustments,
    this.subject = const PhotoAdjustments(),
    this.background = const PhotoAdjustments(),
    this.skin = const PhotoAdjustments(),
    this.adaptive = false,
    this.lutModel,
  });
  final String id;
  final String name;

  /// The look applied everywhere (and the whole look when no person is detected).
  final PhotoAdjustments adjustments;

  /// Extra on top of [adjustments] for the detected person / for everything else (Meitu-style
  /// segmentation first, then edit). Identity for presets that don't split the photo.
  final PhotoAdjustments subject;
  final PhotoAdjustments background;

  /// Extra on top of [adjustments] for the person's skin (face and hands), blended over the person.
  final PhotoAdjustments skin;

  /// Whether native rendering adapts region lift/darkening to the photo's own measured lighting.
  final bool adaptive;

  /// Optional native 3D LUT pipeline identifier (e.g. `'ricoh'`).
  final String? lutModel;

  bool get splits => !subject.isIdentity || !background.isIdentity || !skin.isIdentity;

  /// The native render's arguments for this preset at [strength] (0..1).
  Map<String, Object?> renderArgsAt(double strength) => renderArgs(
    adjustments * strength,
    subject: subject * strength,
    background: background * strength,
    skin: skin * strength,
    adaptive: adaptive,
    strength: strength,
    lutModel: lutModel,
  );
}

/// The native render's arguments for a look: the base set, plus person / background / skin sets
/// when the look splits by region (each region set is the base stacked with its offset). Shared
/// by the editor (preview, thumbnails, save) and `tool/ricoh_args.dart`.
Map<String, Object?> renderArgs(
  PhotoAdjustments adj, {
  PhotoAdjustments subject = const PhotoAdjustments(),
  PhotoAdjustments background = const PhotoAdjustments(),
  PhotoAdjustments skin = const PhotoAdjustments(),
  bool adaptive = false,
  double strength = ricohFitStrength,
  String? lutModel,
}) {
  final split = !subject.isIdentity || !background.isIdentity || !skin.isIdentity;
  return {
    ...adj.toNative(),
    if (adaptive) 'adaptive': true,
    if (adaptive) 'strength': strength,
    'lutModel': ?lutModel,
    if (split) 'subject': (adj + subject).toNative(),
    if (split) 'background': (adj + background).toNative(),
    if (split) 'skin': (adj + skin).toNative(),
  };
}

final kPhotoPresets = [
  PhotoPreset(id: 'original', name: 'Original', adjustments: PhotoAdjustments()),
  _ricoh,
  _filmFlash,
  _g7x,
  _flashGlow,
  _acengFlash,
  _dreamy,
  PhotoPreset(
    id: 'vivid',
    name: 'Vivid',
    adjustments: PhotoAdjustments(contrast: 0.16, saturation: 0.35, shadows: -0.06),
  ),
  PhotoPreset(
    id: 'portrait',
    name: 'Portrait',
    adjustments: PhotoAdjustments(
      brightness: 0.10,
      contrast: 0.06,
      saturation: -0.04,
      shadows: 0.22,
      highlights: -0.12,
      tint: 0.04,
    ),
  ),
  PhotoPreset(
    id: 'warm_film',
    name: 'Warm Film',
    adjustments: PhotoAdjustments(contrast: 0.14, saturation: 0.10, temperature: 0.22, fade: 0.12),
  ),
  PhotoPreset(
    id: 'cool_crisp',
    name: 'Cool Crisp',
    adjustments: PhotoAdjustments(
      contrast: 0.16,
      saturation: 0.08,
      temperature: -0.18,
      highlights: -0.08,
      shadows: 0.10,
    ),
  ),
  PhotoPreset(
    id: 'noir',
    name: 'Noir',
    adjustments: PhotoAdjustments(saturation: -1.0, contrast: 0.28, fade: 0.06),
  ),
];

/// Builds a 4x5 RGBA ColorFilter matrix for real-time 60fps preview.
List<double> buildColorMatrix(PhotoAdjustments a) {
  // Saturation matrix (Rec.709 luminance weights)
  final s = (1.0 + a.saturation).clamp(0.0, 2.0);
  const rw = 0.2126, gw = 0.7152, bw = 0.0722;
  final sr = (1 - s) * rw;
  final sg = (1 - s) * gw;
  final sb = (1 - s) * bw;

  // Contrast + Fade
  final c = (1.0 + a.contrast * 0.65).clamp(0.2, 2.2) * (1.0 - a.fade * 0.18);
  final cOff = 128.0 * (1.0 - c) + a.fade * 28.0;

  // Brightness + Shadows/Highlights approximation for live preview
  final bOff = a.brightness * 58.0 + a.shadows * 16.0 + a.highlights * 12.0;

  // Temperature (warm = +R/-B) and Tint (+R/-G/+B = rosy magenta, - = green)
  final tR = a.temperature * 26.0 + a.tint * 10.0;
  final tG = -a.tint * 22.0;
  final tB = -a.temperature * 26.0 + a.tint * 10.0;

  final r0 = (sr + s) * c;
  final r1 = sg * c;
  final r2 = sb * c;
  final g0 = sr * c;
  final g1 = (sg + s) * c;
  final g2 = sb * c;
  final b0 = sr * c;
  final b1 = sg * c;
  final b2 = (sb + s) * c;

  return <double>[
    r0,
    r1,
    r2,
    0,
    cOff + bOff + tR,
    g0,
    g1,
    g2,
    0,
    cOff + bOff + tG,
    b0,
    b1,
    b2,
    0,
    cOff + bOff + tB,
    0,
    0,
    0,
    1,
    0,
  ];
}
