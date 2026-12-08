import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:gal/gal.dart';

import '../editing.dart';
import '../main.dart';
import '../widgets.dart';
import 'curve_editor.dart';
import 'photos_screen.dart' show sharePhotoFiles;

const _channel = MethodChannel('dev.fujiconnect/gallery');

// Preview is decoded at most this big; edits run live on it. The full photo is only decoded on save.
const _previewSide = 2048;
// Largest saved "original" copy: a 40 MP frame as RGBA is ~160 MB, too much for older iPhones.
const _maxExportSide = 6000;

const _tools = <(String, String, IconData)>[
  ('exposure', 'Exposure', Icons.exposure_rounded),
  ('contrast', 'Contrast', Icons.contrast_rounded),
  ('highlights', 'Highlights', Icons.wb_sunny_outlined),
  ('shadows', 'Shadows', Icons.nights_stay_outlined),
  ('saturation', 'Saturation', Icons.palette_outlined),
  ('warmth', 'Warmth', Icons.thermostat_rounded),
  ('tint', 'Tint', Icons.colorize_rounded),
  ('sharpness', 'Sharpness', Icons.details_rounded),
  ('fade', 'Fade', Icons.blur_on_rounded),
  ('vignette', 'Vignette', Icons.vignette_outlined),
  ('face', 'Face light', Icons.face_retouching_natural_rounded),
  ('background', 'Background', Icons.landscape_outlined),
];

/// Edits one JPEG on the GPU and saves the result as a new copy; the original is never changed.
class EditorScreen extends StatefulWidget {
  const EditorScreen({super.key, required this.load, required this.name});

  /// The full-resolution JPEG.
  final Future<Uint8List> Function() load;
  final String name;

  @override
  State<EditorScreen> createState() => _EditorScreenState();
}

class _EditorScreenState extends State<EditorScreen> {
  static Future<ui.FragmentProgram>? _program;

  ui.FragmentShader? _shader;
  Uint8List? _bytes;
  ui.Image? _preview;
  ui.Image? _thumb; // small copy the preset boxes render
  ui.Image? _lut;
  // Face/person mask from on-device detection; a neutral 1×1 one until (or unless) found.
  ui.Image? _mask;
  var _maskStatus = 'Looking for faces…';
  var _maskFound = false;
  String? _error;
  var _values = EditValues();
  String? _preset;
  var _tab = 0;
  var _tool = 'exposure';
  var _showOriginal = false;
  String? _busy;

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    try {
      final program = await (_program ??= ui.FragmentProgram.fromAsset('shaders/adjust.frag'));
      final bytes = await widget.load();
      final preview = await _decode(bytes, _previewSide);
      final thumb = await _decode(bytes, 200);
      final lut = await _lutImage(_values.curve);
      final noMask = await _pixels(Uint8List.fromList([0, 255, 0, 255]), 1, 1);
      if (!mounted) return;
      setState(() {
        _shader = program.fragmentShader();
        _bytes = bytes;
        _preview = preview;
        _thumb = thumb;
        _lut = lut;
        _mask = noMask;
      });
      unawaited(_detect(bytes));
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  /// Runs face and person detection on the phone (Vision) without blocking editing.
  Future<void> _detect(Uint8List bytes) async {
    String status;
    ui.Image? mask;
    try {
      final r = await _channel.invokeMapMethod<String, Object?>('subjectMask', {'bytes': bytes});
      if (r == null) {
        status = 'No face or person found in this photo.';
      } else {
        mask = await _pixels(r['rgba']! as Uint8List, r['width']! as int, r['height']! as int);
        final faces = r['faces']! as int;
        status = faces == 0 ? 'Person found (no face).' : '$faces face${faces == 1 ? '' : 's'} found.';
      }
    } on MissingPluginException {
      status = 'Face detection is not supported on this device.';
    } catch (e) {
      status = 'Face detection failed: $e';
    }
    if (!mounted) return mask?.dispose();
    final old = _mask;
    setState(() {
      _maskStatus = status;
      if (mask != null) {
        _mask = mask;
        _maskFound = true;
      }
    });
    if (mask != null) old?.dispose();
  }

  @override
  void dispose() {
    _mask?.dispose();
    _shader?.dispose();
    _preview?.dispose();
    _thumb?.dispose();
    _lut?.dispose();
    super.dispose();
  }

  /// Decodes [bytes] scaled so the longest side is at most [maxSide]. The decoder applies the
  /// JPEG's orientation tag, so preview and export are upright the same way.
  static Future<ui.Image> _decode(Uint8List bytes, int maxSide, {double scale = 1}) async {
    final codec = await ui.instantiateImageCodecWithSize(
      await ui.ImmutableBuffer.fromUint8List(bytes),
      getTargetSize: (w, h) {
        final s = math.min(1.0, maxSide / math.max(w, h)) * scale;
        return ui.TargetImageSize(width: (w * s).round(), height: (h * s).round());
      },
    );
    final frame = await codec.getNextFrame();
    codec.dispose();
    return frame.image;
  }

  static Future<ui.Image> _lutImage(List<double> curve) {
    final table = curveTable(curve);
    final rgba = Uint8List(256 * 4);
    for (var i = 0; i < 256; i++) {
      rgba[i * 4] = rgba[i * 4 + 1] = rgba[i * 4 + 2] = table[i];
      rgba[i * 4 + 3] = 255;
    }
    return _pixels(rgba, 256, 1);
  }

  static Future<ui.Image> _pixels(Uint8List rgba, int w, int h) {
    final done = Completer<ui.Image>();
    ui.decodeImageFromPixels(rgba, w, h, ui.PixelFormat.rgba8888, done.complete);
    return done.future;
  }

  void _set(EditValues v, {String? preset, bool curveChanged = true}) {
    setState(() {
      _values = v;
      _preset = preset;
    });
    if (curveChanged) {
      _lutImage(v.curve).then((img) {
        // Keep it unless the curve changed again meanwhile (sliders replace _values but not the curve).
        if (!mounted || !listEquals(_values.curve, v.curve)) return img.dispose();
        final old = _lut;
        setState(() => _lut = img);
        old?.dispose();
      });
    }
  }

  void _setValue(String key, double value) {
    final v = _values.copy()..values[key] = value;
    _set(v, curveChanged: false);
  }

  /// Renders the edit onto a decoded copy of the full photo and encodes it as JPEG.
  Future<Uint8List> _render({required bool compressed}) async {
    final s = AppScope.read(context);
    final full = await _decode(_bytes!, _maxExportSide, scale: compressed ? s.compressScale / 100 : 1);
    final w = full.width;
    final h = full.height;
    final shader = (await _program!).fragmentShader();
    final rec = ui.PictureRecorder();
    final canvas = Canvas(rec);
    final rect = Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble());
    _applyUniforms(shader, rect, _texel(_preview!), _values, full, _lut!, _mask!);
    canvas.drawRect(rect, Paint()..shader = shader);
    final out = await rec.endRecording().toImage(w, h);
    full.dispose();
    shader.dispose();
    try {
      final raw = await out.toByteData(format: ui.ImageByteFormat.rawRgba);
      final quality = compressed ? s.compressQuality / 100 : 0.95;
      try {
        final jpeg = await _channel.invokeMethod<Uint8List>('encodeRgba', {
          'bytes': raw!.buffer.asUint8List(),
          'width': w,
          'height': h,
          'quality': quality,
        });
        if (jpeg != null) return jpeg;
      } on MissingPluginException {
        // No native encoder on this platform: fall back to PNG below.
      }
      final png = await out.toByteData(format: ui.ImageByteFormat.png);
      return png!.buffer.asUint8List();
    } finally {
      out.dispose();
    }
  }

  String get _baseName => widget.name.replaceAll(RegExp(r'\.[^.]+$'), '');

  Future<void> _export(String action) async {
    if (_busy != null) return;
    setState(() => _busy = action == 'share' ? 'Preparing…' : 'Saving…');
    try {
      final compressed =
          action == 'compressed' || (action == 'share' && AppScope.read(context).defaultCompressed);
      final out = await _render(compressed: compressed);
      if (!mounted) return;
      if (action == 'share') {
        await sharePhotoFiles(context, [('${_baseName}_edit.jpg', out)]);
      } else {
        if (!await Gal.hasPermission()) await Gal.requestPermission();
        await Gal.putImageBytes(out, name: '${_baseName}_edit');
        if (mounted) showInfo(context, 'Saved an edited copy to Photos. The original is unchanged.');
      }
    } catch (e) {
      if (mounted) showError(context, 'Could not export: $e');
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  Future<void> _savePreset() async {
    final controller = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Save preset'),
        content: TextField(
          controller: controller,
          autofocus: true,
          textCapitalization: TextCapitalization.words,
          decoration: const InputDecoration(hintText: 'Preset name'),
          onSubmitted: (v) => Navigator.of(ctx).pop(v.trim()),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('Cancel')),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(controller.text.trim()),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (name == null || name.isEmpty || !mounted) return;
    AppScope.read(context).savePreset(name, _values.toJson());
    setState(() => _preset = name);
  }

  Future<void> _deletePreset(String name) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Delete “$name”?'),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.of(ctx).pop(true), child: const Text('Delete')),
        ],
      ),
    );
    if (ok == true && mounted) AppScope.read(context).deletePreset(name);
  }

  @override
  Widget build(BuildContext context) {
    final ready = _shader != null && _preview != null && _thumb != null && _lut != null && _mask != null;
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: const Text('Edit', style: TextStyle(color: Colors.white, fontSize: 16)),
        actions: [
          TextButton(
            onPressed: !ready || _values.isIdentity ? null : () => _set(EditValues()),
            child: const Text('Reset'),
          ),
          if (_busy != null)
            const Padding(
              padding: EdgeInsets.all(14),
              child: SizedBox.square(
                dimension: 20,
                child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
              ),
            )
          else
            PopupMenuButton<String>(
              enabled: ready,
              tooltip: 'Save or share',
              icon: const Icon(Icons.ios_share_rounded),
              onSelected: _export,
              itemBuilder: (_) => [
                const PopupMenuItem(value: 'original', child: Text('Save copy · up to $_maxExportSide px')),
                PopupMenuItem(
                  value: 'compressed',
                  child: Text('Save copy · compressed (${AppScope.read(context).compressScale}% size)'),
                ),
                const PopupMenuItem(value: 'share', child: Text('Share…')),
              ],
            ),
        ],
      ),
      body: _error != null
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Muted('Could not open this photo for editing: $_error', align: TextAlign.center),
              ),
            )
          : !ready
          ? const Center(child: CircularProgressIndicator(color: Colors.white))
          : Column(
              children: [
                Expanded(
                  // Press and hold to compare with the original.
                  child: GestureDetector(
                    onLongPressStart: (_) => setState(() => _showOriginal = true),
                    onLongPressEnd: (_) => setState(() => _showOriginal = false),
                    child: CustomPaint(
                      size: Size.infinite,
                      painter: _EditPainter(
                        shader: _shader!,
                        image: _preview!,
                        lut: _lut!,
                        mask: _mask!,
                        values: _values,
                        original: _showOriginal,
                      ),
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                    _showOriginal ? 'Original' : 'Hold the photo to compare',
                    style: const TextStyle(color: Colors.white54, fontSize: 12),
                  ),
                ),
                SafeArea(top: false, child: _panel(context)),
              ],
            ),
    );
  }

  Widget _panel(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Theme(
      data: Theme.of(context).copyWith(brightness: Brightness.dark),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(height: 150, child: [_presets, _adjust, _curve][_tab](context)),
            const SizedBox(height: 8),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                for (final (i, label) in const ['Presets', 'Adjust', 'Curve'].indexed)
                  TextButton(
                    onPressed: () => setState(() => _tab = i),
                    style: TextButton.styleFrom(foregroundColor: _tab == i ? scheme.primary : Colors.white60),
                    child: Text(
                      label,
                      style: TextStyle(fontWeight: _tab == i ? FontWeight.w600 : FontWeight.w400),
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _presets(BuildContext context) {
    final state = AppScope.of(context);
    final user = state.userPresets;
    final scheme = Theme.of(context).colorScheme;
    // A box showing this photo with the preset applied, its name below.
    Widget chip(
      String label,
      VoidCallback onTap, {
      EditValues? look,
      bool on = false,
      VoidCallback? onLongPress,
      IconData? icon,
    }) {
      return Padding(
        padding: const EdgeInsets.only(right: 8),
        child: GestureDetector(
          onTap: onTap,
          onLongPress: onLongPress,
          child: SizedBox(
            width: 72,
            child: Column(
              children: [
                Container(
                  width: 72,
                  height: 72,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(12),
                    color: Colors.white10,
                    border: Border.all(color: on ? scheme.primary : Colors.transparent, width: 2.5),
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(9.5),
                    child: look == null
                        ? Icon(icon ?? Icons.add_rounded, color: Colors.white70)
                        : Stack(
                            fit: StackFit.expand,
                            children: [
                              _PresetThumb(
                                key: ValueKey(look.toJson().toString()),
                                image: _thumb!,
                                mask: _mask!,
                                values: look,
                              ),
                              if (icon != null)
                                Align(
                                  alignment: Alignment.topRight,
                                  child: Padding(
                                    padding: const EdgeInsets.all(3),
                                    child: Icon(icon, size: 14, color: Colors.white),
                                  ),
                                ),
                            ],
                          ),
                  ),
                ),
                const SizedBox(height: 5),
                Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: on ? scheme.primary : Colors.white70,
                    fontSize: 11.5,
                    fontWeight: on ? FontWeight.w600 : FontWeight.w400,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.only(top: 8),
            children: [
              chip('Original', () => _set(EditValues()), look: EditValues(), on: _values.isIdentity),
              for (final e in builtInPresets.entries)
                chip(
                  e.key,
                  () => _set(e.value.copy(), preset: e.key),
                  look: e.value,
                  on: _preset == e.key,
                ),
              for (final e in user.entries)
                chip(
                  e.key,
                  () => _set(EditValues.fromJson(e.value), preset: e.key),
                  look: EditValues.fromJson(e.value),
                  on: _preset == e.key,
                  onLongPress: () => _deletePreset(e.key),
                  icon: Icons.person_outline_rounded,
                ),
              chip(
                'Save current',
                _values.isIdentity
                    ? () => showInfo(context, 'Adjust the photo first, then save it as a preset.')
                    : _savePreset,
                icon: Icons.add_rounded,
              ),
            ],
          ),
        ),
        Text(
          user.isEmpty
              ? 'Adjust a photo, then “Save current” to keep it as your preset.'
              : 'Hold your preset to delete it.',
          style: const TextStyle(color: Colors.white38, fontSize: 11.5),
        ),
      ],
    );
  }

  Widget _adjust(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final min = _tool == 'sharpness' ? 0.0 : -1.0;
    final value = _values[_tool];
    return Column(
      children: [
        Row(
          children: [
            Text(_tools.firstWhere((t) => t.$1 == _tool).$2, style: const TextStyle(color: Colors.white)),
            const Spacer(),
            // Tap the number to reset this slider.
            GestureDetector(
              onTap: () => _setValue(_tool, 0),
              child: Text(
                '${(value * 100).round()}',
                style: const TextStyle(color: Colors.white70, fontFamily: 'Geist Mono'),
              ),
            ),
          ],
        ),
        if (subjectKeys.contains(_tool) && !_maskFound)
          SizedBox(
            height: 48,
            child: Center(
              child: Text(_maskStatus, style: const TextStyle(color: Colors.white54, fontSize: 12.5)),
            ),
          )
        else
          Slider(value: value, min: min, max: 1, onChanged: (v) => _setValue(_tool, v)),
        Expanded(
          child: ListView(
            scrollDirection: Axis.horizontal,
            children: [
              for (final (key, label, icon) in _tools)
                InkWell(
                  borderRadius: BorderRadius.circular(12),
                  onTap: () => setState(() => _tool = key),
                  child: SizedBox(
                    width: 74,
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(icon, color: _tool == key ? scheme.primary : Colors.white70),
                        const SizedBox(height: 4),
                        Text(
                          label,
                          style: TextStyle(
                            fontSize: 11,
                            color: _tool == key ? scheme.primary : Colors.white60,
                          ),
                        ),
                        const SizedBox(height: 3),
                        // A dot marks sliders that are in use.
                        Container(
                          width: 4,
                          height: 4,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: _values[key] != 0 ? scheme.primary : Colors.transparent,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _curve(BuildContext context) {
    return Row(
      children: [
        Expanded(
          child: CurveEditor(
            points: _values.curve,
            color: Theme.of(context).colorScheme.primary,
            onChanged: (i, y) {
              final v = _values.copy()..curve[i] = y;
              _set(v);
            },
          ),
        ),
        const SizedBox(width: 8),
        IconButton(
          tooltip: 'Reset curve',
          onPressed: () => _set(EditValues(_values.values)),
          icon: const Icon(Icons.restart_alt_rounded, color: Colors.white70),
        ),
      ],
    );
  }
}

Size _texel(ui.Image preview) => Size(1 / preview.width, 1 / preview.height);

/// Writes the uniforms in the order adjust.frag declares them.
void _applyUniforms(
  ui.FragmentShader s,
  Rect dst,
  Size texel,
  EditValues v,
  ui.Image image,
  ui.Image lut,
  ui.Image mask,
) {
  var i = 0;
  for (final x in [dst.left, dst.top, dst.width, dst.height, texel.width, texel.height]) {
    s.setFloat(i++, x);
  }
  for (final k in editKeys) {
    s.setFloat(i++, v[k]);
  }
  s.setImageSampler(0, image, filterQuality: FilterQuality.medium);
  s.setImageSampler(1, lut);
  s.setImageSampler(2, mask, filterQuality: FilterQuality.medium);
}

class _EditPainter extends CustomPainter {
  _EditPainter({
    required this.shader,
    required this.image,
    required this.lut,
    required this.mask,
    required this.values,
    required this.original,
    this.cover = false,
  });

  final ui.Image mask;
  final bool cover;
  final ui.FragmentShader shader;
  final ui.Image image;
  final ui.Image lut;
  final EditValues values;
  final bool original;

  @override
  void paint(Canvas canvas, Size size) {
    final src = Size(image.width.toDouble(), image.height.toDouble());
    final scale = cover
        ? math.max(size.width / src.width, size.height / src.height)
        : math.min(size.width / src.width, size.height / src.height);
    final dst = Rect.fromCenter(
      center: size.center(Offset.zero),
      width: src.width * scale,
      height: src.height * scale,
    );
    canvas.clipRect(Offset.zero & size);
    if (original) {
      canvas.drawImageRect(image, Offset.zero & src, dst, Paint()..filterQuality = FilterQuality.medium);
      return;
    }
    _applyUniforms(shader, dst, _texel(image), values, image, lut, mask);
    canvas.drawRect(dst, Paint()..shader = shader);
  }

  @override
  bool shouldRepaint(_EditPainter old) =>
      old.values != values ||
      old.original != original ||
      old.image != image ||
      old.lut != lut ||
      old.mask != mask;
}

/// One preset box: the photo with that preset, rendered by its own shader (uniforms belong to a
/// shader, so boxes can't share one) on a 200 px copy, so a row of them stays cheap.
class _PresetThumb extends StatefulWidget {
  const _PresetThumb({super.key, required this.image, required this.mask, required this.values});
  final ui.Image image;
  final ui.Image mask;
  final EditValues values;

  @override
  State<_PresetThumb> createState() => _PresetThumbState();
}

class _PresetThumbState extends State<_PresetThumb> {
  ui.FragmentShader? _shader;
  ui.Image? _lut;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final program = await (_EditorScreenState._program ??= ui.FragmentProgram.fromAsset(
      'shaders/adjust.frag',
    ));
    final lut = await _EditorScreenState._lutImage(widget.values.curve);
    if (!mounted) return lut.dispose();
    setState(() {
      _shader = program.fragmentShader();
      _lut = lut;
    });
  }

  @override
  void dispose() {
    _shader?.dispose();
    _lut?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final shader = _shader;
    final lut = _lut;
    if (shader == null || lut == null) return const SizedBox.expand();
    return CustomPaint(
      painter: _EditPainter(
        shader: shader,
        image: widget.image,
        lut: lut,
        mask: widget.mask,
        values: widget.values,
        original: false,
        cover: true,
      ),
    );
  }
}
