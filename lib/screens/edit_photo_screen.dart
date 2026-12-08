import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:gal/gal.dart';

import '../app_state.dart';
import '../main.dart';
import '../protocol/exif.dart';
import '../protocol/photo_editor.dart';
import '../widgets.dart';
import 'crop_editor.dart';
import 'curve_editor.dart';
import 'erase_editor.dart';
import 'photos_screen.dart' show sharePhotoFiles;

const _galleryChannel = MethodChannel('dev.fujiconnect/gallery');

enum _EditorTab { presets, adjust, crop, erase }

enum _SaveTarget { share, copy, compressedCopy, original }

/// Everything an undo step restores.
typedef _Snap = ({
  PhotoAdjustments adj,
  PhotoAdjustments subject,
  PhotoAdjustments background,
  PhotoAdjustments skin,
  String active,
  PhotoPreset? preset,
  double strength,
  Rect crop,
  double? aspect,
  String aspectLabel,
  List<Map<String, Object>> erase,
});

class _AdjustParam {
  const _AdjustParam({
    required this.key,
    required this.label,
    required this.icon,
    required this.min,
    required this.max,
    required this.get,
    required this.set,
  });

  final String key;
  final String label;
  final IconData icon;
  final double min;
  final double max;
  final double Function(PhotoAdjustments) get;
  final PhotoAdjustments Function(PhotoAdjustments, double) set;
}

final _params = [
  _AdjustParam(
    key: 'brightness',
    label: 'Light',
    icon: Icons.wb_sunny_outlined,
    min: -1,
    max: 1,
    get: (a) => a.brightness,
    set: (a, v) => a.copyWith(brightness: v),
  ),
  _AdjustParam(
    key: 'contrast',
    label: 'Contrast',
    icon: Icons.contrast_rounded,
    min: -1,
    max: 1,
    get: (a) => a.contrast,
    set: (a, v) => a.copyWith(contrast: v),
  ),
  _AdjustParam(
    key: 'saturation',
    label: 'Saturation',
    icon: Icons.palette_outlined,
    min: -1,
    max: 1,
    get: (a) => a.saturation,
    set: (a, v) => a.copyWith(saturation: v),
  ),
  _AdjustParam(
    key: 'temperature',
    label: 'Temp',
    icon: Icons.thermostat_outlined,
    min: -1,
    max: 1,
    get: (a) => a.temperature,
    set: (a, v) => a.copyWith(temperature: v),
  ),
  _AdjustParam(
    key: 'tint',
    label: 'Tint',
    icon: Icons.gradient_rounded,
    min: -1,
    max: 1,
    get: (a) => a.tint,
    set: (a, v) => a.copyWith(tint: v),
  ),
  _AdjustParam(
    key: 'highlights',
    label: 'Highlights',
    icon: Icons.brightness_high_outlined,
    min: -1,
    max: 1,
    get: (a) => a.highlights,
    set: (a, v) => a.copyWith(highlights: v),
  ),
  _AdjustParam(
    key: 'shadows',
    label: 'Shadows',
    icon: Icons.brightness_2_outlined,
    min: -1,
    max: 1,
    get: (a) => a.shadows,
    set: (a, v) => a.copyWith(shadows: v),
  ),
  _AdjustParam(
    key: 'fade',
    label: 'Fade',
    icon: Icons.blur_on_rounded,
    min: 0,
    max: 1,
    get: (a) => a.fade,
    set: (a, v) => a.copyWith(fade: v),
  ),
  _AdjustParam(
    key: 'vignette',
    label: 'Vignette',
    icon: Icons.vignette_outlined,
    min: 0,
    max: 1,
    get: (a) => a.vignette,
    set: (a, v) => a.copyWith(vignette: v),
  ),
];

class EditPhotoScreen extends StatefulWidget {
  const EditPhotoScreen({
    super.key,
    required this.previewBytes,
    required this.loadFullBytes,
    required this.fileName,
    this.quarterTurns = 0,
    this.assetId,
    this.heroTag,
  });

  final Uint8List previewBytes;
  final Future<Uint8List> Function() loadFullBytes;
  final String fileName;
  final int quarterTurns;

  /// The Photos library asset being edited, if any: enables "Replace original" (camera photos can
  /// only be saved as a copy). The editor pops `true` after replacing it.
  final String? assetId;

  /// Hero tag shared with the photo in the viewer, so the photo flies into the editor.
  final Object? heroTag;

  @override
  State<EditPhotoScreen> createState() => _EditPhotoScreenState();
}

class _EditPhotoScreenState extends State<EditPhotoScreen> {
  PhotoAdjustments _adj = const PhotoAdjustments(); // global look (what the Adjust sliders edit)
  // Per-region offsets from the chosen preset, stacked on _adj for the person / the rest.
  PhotoAdjustments _subjectAdj = const PhotoAdjustments();
  PhotoAdjustments _backgroundAdj = const PhotoAdjustments();
  PhotoAdjustments _skinAdj = const PhotoAdjustments();
  String _activePreset = 'original';

  bool get _isIdentity =>
      _adj.isIdentity && _subjectAdj.isIdentity && _backgroundAdj.isIdentity && _skinAdj.isIdentity;

  /// Anything to render natively: a look, or erased objects.
  bool get _hasEdits => !_isIdentity || _erase.isNotEmpty;
  bool get _split => !_subjectAdj.isIdentity || !_backgroundAdj.isIdentity || !_skinAdj.isIdentity;

  // The chosen preset and how strongly it applies (0..1). Picking a new preset starts at the default.
  static const _defaultStrength = 0.75;
  PhotoPreset? _preset;
  double _strength = _defaultStrength;

  /// Strength slider shows while a real preset (not Original, not hand-edited) is active.
  bool get _showStrength => _preset != null && _preset!.id != 'original' && _activePreset == _preset!.id;

  void _apply(PhotoPreset p) {
    if (_preset?.id != p.id) _strength = _defaultStrength;
    _preset = p;
    _activePreset = p.id;
    _applyStrength();
  }

  void _applyStrength() {
    final p = _preset!;
    _adj = p.adjustments * _strength;
    _subjectAdj = p.subject * _strength;
    _backgroundAdj = p.background * _strength;
    _skinAdj = p.skin * _strength;
  }

  _EditorTab _tab = _EditorTab.presets;

  // Crop: a normalized rect in the upright photo, and the locked aspect (null = free).
  Rect _crop = fullCrop;
  double? _cropAspect;
  String _cropAspectLabel = 'Free';
  bool get _cropped => _crop != fullCrop;

  // Object eraser: brush strokes in the upright photo (normalized points + radius as a fraction of
  // the longest side), replayed natively by MI-GAN on the preview and again on the full-size save.
  // A new list on every change, so its identity tells renders and undo steps apart.
  List<Map<String, Object>> _erase = const [];
  double _brush = 0.03;
  EraseStrokeInput? _pendingStroke; // the last stroke (display coords), shown until it renders
  bool _eraseAvailable = false;

  /// A display-normalized point (after the quarter turns) back in the upright photo.
  Offset _toUpright(Offset p) => switch (widget.quarterTurns % 4) {
    1 => Offset(p.dy, 1 - p.dx),
    2 => Offset(1 - p.dx, 1 - p.dy),
    3 => Offset(1 - p.dy, p.dx),
    _ => p,
  };

  /// The crop as shown in the erase tab, in display pixels.
  Size get _croppedSize => Size(_displaySize!.width * _crop.width, _displaySize!.height * _crop.height);

  /// Strokes come normalized to the cropped view; the pipeline wants them on the whole photo.
  void _addStroke(EraseStrokeInput stroke) => setState(() {
    _checkpoint();
    final full = _displaySize!, cut = _croppedSize;
    final r = _crop;
    _erase = [
      ..._erase,
      {
        'points': [
          for (final p in stroke.points.map(
            (p) => Offset(r.left + p.dx * r.width, r.top + p.dy * r.height),
          )) ...[_toUpright(p).dx, _toUpright(p).dy],
        ],
        'r': stroke.radius * cut.longestSide / full.longestSide,
      },
    ];
    _pendingStroke = stroke;
  });

  Widget _erasePanel() => SizedBox(
    height: 54,
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 18),
      child: Row(
        children: [
          const Text('Brush', style: TextStyle(color: Colors.white70, fontSize: 12.5)),
          Expanded(
            child: Slider(value: _brush, min: 0.01, max: 0.08, onChanged: (v) => setState(() => _brush = v)),
          ),
          TextButton(
            onPressed: _erase.isEmpty
                ? null
                : () => setState(() {
                    _checkpoint();
                    _erase = const [];
                    _pendingStroke = null;
                  }),
            child: const Text('Clear'),
          ),
        ],
      ),
    ),
  );

  // Undo/redo for this editor session only: kept in memory and dropped when the editor closes, so
  // opening another photo always starts clean.
  static const _maxHistory = 50;
  final _undo = <_Snap>[];
  final _redo = <_Snap>[];

  _Snap _snap() => (
    adj: _adj,
    subject: _subjectAdj,
    background: _backgroundAdj,
    skin: _skinAdj,
    active: _activePreset,
    preset: _preset,
    strength: _strength,
    crop: _crop,
    aspect: _cropAspect,
    aspectLabel: _cropAspectLabel,
    erase: _erase,
  );

  void _restore(_Snap s) {
    _adj = s.adj;
    _subjectAdj = s.subject;
    _backgroundAdj = s.background;
    _skinAdj = s.skin;
    _activePreset = s.active;
    _preset = s.preset;
    _strength = s.strength;
    _crop = s.crop;
    _cropAspect = s.aspect;
    _cropAspectLabel = s.aspectLabel;
    _erase = s.erase;
    _pendingStroke = null;
  }

  /// Records the current state as one undo step. Call once before a change: at the start of a
  /// drag (not on every frame of it) or just before a tap's edit.
  void _checkpoint() {
    final s = _snap();
    if (_undo.isNotEmpty && _undo.last == s) return; // nothing changed since the last step
    _undo.add(s);
    if (_undo.length > _maxHistory) _undo.removeAt(0);
    _redo.clear();
  }

  void _step(List<_Snap> from, List<_Snap> to) {
    final current = _snap();
    while (from.isNotEmpty && from.last == current) {
      from.removeLast(); // skip steps where a gesture changed nothing
    }
    if (from.isEmpty) return setState(() {});
    setState(() {
      to.add(current);
      _restore(from.removeLast());
    });
  }

  /// The preview's size as shown (after the camera's quarter turns).
  Size? get _displaySize {
    final s = _previewSize;
    if (s == null) return null;
    return widget.quarterTurns.isOdd ? Size(s.height, s.width) : s;
  }

  /// Shows only the cropped part of [child] (the full photo, filling its own aspect ratio).
  Widget _withCrop(Widget child) {
    final size = _displaySize;
    if (!_cropped || size == null) return child;
    final r = _crop;
    return FittedBox(
      child: ClipRect(
        child: Align(
          alignment: Alignment(
            r.width < 1 ? 2 * r.left / (1 - r.width) - 1 : 0,
            r.height < 1 ? 2 * r.top / (1 - r.height) - 1 : 0,
          ),
          widthFactor: r.width,
          heightFactor: r.height,
          child: SizedBox.fromSize(size: size, child: child),
        ),
      ),
    );
  }

  Widget _cropPanel(ColorScheme scheme) {
    final size = _displaySize;
    final ratios = <(String, double?)>[
      ('Free', null),
      ('Original', size == null ? null : size.width / size.height),
      ('1:1', 1),
      ('4:5', 4 / 5),
      ('3:4', 3 / 4),
      ('16:9', 16 / 9),
      ('9:16', 9 / 16),
    ];
    return SizedBox(
      height: 54,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 14),
        itemCount: ratios.length + 1,
        separatorBuilder: (_, _) => const SizedBox(width: 8),
        itemBuilder: (_, i) {
          if (i == ratios.length) {
            return IconButton(
              tooltip: 'Reset crop',
              onPressed: _cropped
                  ? () => setState(() {
                      _checkpoint();
                      _crop = fullCrop;
                      _cropAspect = null;
                      _cropAspectLabel = 'Free';
                    })
                  : null,
              icon: const Icon(Icons.restart_alt_rounded, color: Colors.white70),
            );
          }
          final (label, aspect) = ratios[i];
          final on = _cropAspectLabel == label;
          return GestureDetector(
            onTap: size == null
                ? null
                : () => setState(() {
                    _checkpoint();
                    _cropAspectLabel = label;
                    _cropAspect = aspect;
                    if (aspect != null) _crop = cropForAspect(size, aspect);
                  }),
            child: Container(
              alignment: Alignment.center,
              padding: const EdgeInsets.symmetric(horizontal: 14),
              decoration: BoxDecoration(
                color: on ? scheme.primary.withValues(alpha: 0.22) : Colors.white10,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: on ? scheme.primary : Colors.transparent),
              ),
              child: Text(label, style: TextStyle(fontSize: 12.5, color: on ? Colors.white : Colors.white70)),
            ),
          );
        },
      ),
    );
  }

  int _selectedParam = 1; // Contrast default
  bool _comparing = false;
  bool _saving = false;

  // The preview is the real render: the same native pipeline as Save, so what you see is what you
  // get. Detection runs once when the editor opens; renders run a moment after each change.
  Size? _previewSize;
  bool _detecting = true;
  late final Future<void> _detection;
  late final String _maskKey = 'preview-${identityHashCode(widget.previewBytes)}';
  Uint8List? _rendered; // the last finished render of the preview
  String? _renderedSig; // the look it shows
  bool _rendering = false;
  bool _inFlight = false;
  PhotoAdjustments _renderedAdj = const PhotoAdjustments(); // the base look [_rendered] shows
  bool _dragging = false; // a slider is held: no native renders, the GPU previews the change
  Timer? _renderTimer;
  final _thumbs = <String, Future<Uint8List?>>{};

  @override
  void initState() {
    super.initState();
    ui.decodeImageFromList(widget.previewBytes, (img) {
      if (mounted) setState(() => _previewSize = Size(img.width.toDouble(), img.height.toDouble()));
      img.dispose();
    });
    _detection = _detect();
    _galleryChannel
        .invokeMethod<bool>('eraseAvailable')
        .then(
          (ok) => mounted && ok == true ? setState(() => _eraseAvailable = true) : null,
          onError: (_) {}, // no native eraser (Android, iOS < 15): no Erase tab
        );
  }

  @override
  void dispose() {
    _renderTimer?.cancel();
    super.dispose();
  }

  /// Stage 1: find the person and faces on-device (Vision) before any region edit. The native side
  /// caches the mask under [_maskKey], so every render after this reuses it.
  Future<void> _detect() async {
    try {
      await _galleryChannel.invokeMethod<Object?>('subjectMask', {
        'bytes': widget.previewBytes,
        'maskKey': _maskKey,
      });
    } catch (_) {
      // No detection (unsupported / failed): region presets fall back to the whole-photo look.
    }
    if (mounted) setState(() => _detecting = false);
  }

  Map<String, Object?> get _currentArgs => {
    ...renderArgs(
      _adj,
      subject: _subjectAdj,
      background: _backgroundAdj,
      skin: _skinAdj,
      adaptive: _preset?.adaptive ?? false,
      strength: _strength,
      lutModel: _preset?.lutModel,
    ),
    if (_erase.isNotEmpty) 'erase': _erase,
    // Signature filters (Ricoh, Dreamy, ...) render their own look natively; Adjust changes on top
    // of them go along as the difference from the filter's own settings.
    if (_extraOverPreset case final extra?) 'extra': extra.toNative(),
  };

  PhotoAdjustments? get _extraOverPreset {
    final p = _preset;
    if (p == null || p.lutModel == null) return null;
    final extra = _adj.relativeTo(p.adjustments * _strength);
    return extra.isIdentity ? null : extra;
  }

  /// The render the screen wants: while a slider is held, a quick smaller one ('@live').
  String get _wantSig => _dragging ? '$_lookSig@live' : _lookSig;

  /// Identifies the current look, to tell whether the shown render is up to date.
  String get _lookSig =>
      '${[_adj, _subjectAdj, _backgroundAdj, _skinAdj].map((a) => a.toMap()).join('|')}|${identityHashCode(_erase)}';

  void _scheduleRender() {
    _renderTimer?.cancel();
    _renderTimer = Timer(const Duration(milliseconds: 50), _pump);
  }

  /// Stage 2: renders the preview with the current look. One render at a time; if the look changed
  /// while it ran, the newest look renders next (never a queue of stale ones). While a slider is
  /// held it keeps rendering a smaller copy, so the colour you see while dragging is the real one
  /// and letting go only sharpens it (no colour jump from the GPU approximation).
  Future<void> _pump() async {
    if (_inFlight || !mounted) return;
    final sig = _wantSig;
    final live = _dragging;
    if (!_hasEdits || sig == _renderedSig) {
      if (_rendering) setState(() => _rendering = false);
      return;
    }
    final args = _currentArgs;
    final adj = _adj;
    final split = _split;
    _inFlight = true;
    if (!_rendering) setState(() => _rendering = true);
    try {
      if (split) await _detection; // region looks need the mask first
      final out = await _galleryChannel.invokeMethod<Uint8List>('applyAdjustments', {
        'bytes': widget.previewBytes,
        ...args,
        'maskKey': _maskKey,
        'quality': 0.9,
        if (live) 'workSide': 900,
      });
      if (mounted && out != null) {
        // Decode first, then swap image and colour state in one frame: swapping before the decode
        // showed the old image with the new state for a few frames (a colour flash on release).
        await precacheImage(MemoryImage(out), context);
        if (mounted) {
          setState(() {
            _rendered = out;
            _renderedAdj = adj;
          });
        }
      }
    } catch (_) {
      // Keep the last good render; the next change tries again.
    } finally {
      _renderedSig = sig;
      _inFlight = false;
    }
    if (mounted) unawaited(_pump());
  }

  /// A preset's thumbnail, rendered natively at the default strength (region presets wait for
  /// detection). Null for Original and until it's ready; the tile shows the plain photo meanwhile.
  Future<Uint8List?> _thumb(PhotoPreset p) {
    final args = p.renderArgsAt(_defaultStrength);
    final key = '${p.id}|${[p.adjustments, p.subject, p.background, p.skin].map((a) => a.toMap()).join('|')}';
    return _thumbs.putIfAbsent(key, () async {
      if (!p.splits && p.adjustments.isIdentity) return null;
      try {
        if (p.splits) await _detection;
        return await _galleryChannel.invokeMethod<Uint8List>('applyAdjustments', {
          'bytes': widget.previewBytes,
          ...args,
          'maskKey': _maskKey,
          'maxSide': 240,
          'quality': 0.8,
        });
      } catch (_) {
        return null;
      }
    });
  }

  /// The photo as shown. The latest native render, with any change made since (a slider still
  /// moving, or a render on its way) previewed instantly on the GPU as a colour matrix, so edits
  /// feel live; renders keep landing while a slider moves. The original for Compare / Original.
  Widget _photoView({required bool original}) {
    final rendered = _rendered;
    final useRendered = !original && _hasEdits && rendered != null;
    final bytes = useRendered ? rendered : widget.previewBytes;
    final delta = _linearDelta(
      original ? const PhotoAdjustments() : _adj,
      useRendered ? _renderedAdj : const PhotoAdjustments(),
    );
    Widget photo = Image.memory(bytes, fit: BoxFit.contain, gaplessPlayback: true);
    if (!delta.isIdentity) {
      photo = ColorFiltered(colorFilter: ColorFilter.matrix(buildColorMatrix(delta)), child: photo);
    }
    // Swapped in place (renders are decoded before they're shown): a crossfade dimmed the photo
    // halfway, since both images were half transparent.
    photo = RotatedBox(quarterTurns: widget.quarterTurns, child: photo);
    final tag = widget.heroTag;
    return tag == null ? photo : Hero(tag: tag, child: photo);
  }

  /// What the colour matrix can show of `to` relative to `from` (curves and smoothing excluded).
  static PhotoAdjustments _linearDelta(PhotoAdjustments to, PhotoAdjustments from) => PhotoAdjustments(
    brightness: to.brightness - from.brightness,
    contrast: to.contrast - from.contrast,
    saturation: to.saturation - from.saturation,
    temperature: to.temperature - from.temperature,
    tint: to.tint - from.tint,
    highlights: to.highlights - from.highlights,
    shadows: to.shadows - from.shadows,
    fade: to.fade - from.fade,
  );

  void _dragStart() {
    _checkpoint();
    setState(() => _dragging = true);
  }

  void _dragEnd() => setState(() => _dragging = false); // the build schedules the render

  Widget _statusChip(String text) => Positioned(
    top: 12,
    child: Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(999)),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const SizedBox.square(
            dimension: 12,
            child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
          ),
          const SizedBox(width: 8),
          Text(text, style: const TextStyle(color: Colors.white, fontSize: 12)),
        ],
      ),
    ),
  );

  /// Saves the current adjustments as a named custom preset (marked with a star in the strip).
  Future<void> _savePreset(AppState state) async {
    final ctrl = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Save preset'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          maxLength: 24,
          decoration: const InputDecoration(hintText: 'Preset name'),
          onSubmitted: (v) => Navigator.pop(ctx, v.trim()),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(ctx, ctrl.text.trim()), child: const Text('Save')),
        ],
      ),
    );
    if (name == null || name.isEmpty) return;
    state.savePreset(name, {
      ..._adj.toMap().map((k, v) => MapEntry(k, v as Object)),
      'subject': _subjectAdj.toMap(),
      'background': _backgroundAdj.toMap(),
      'skin': _skinAdj.toMap(),
    });
    if (mounted) setState(() => _activePreset = 'custom:$name');
  }

  Future<void> _deletePreset(AppState state, PhotoPreset preset) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Delete “${preset.name}”?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Delete')),
        ],
      ),
    );
    if (ok != true) return;
    state.deletePreset(preset.name);
    if (mounted && _activePreset == preset.id) {
      setState(() {
        _checkpoint();
        _apply(kPhotoPresets.first);
      });
    }
  }

  /// One preset thumbnail. Custom (user-saved) presets carry a small star; built-ins don't.
  Widget _presetTile(
    PhotoPreset preset, {
    required bool custom,
    required ColorScheme scheme,
    required AppState state,
  }) {
    final on = _activePreset == preset.id;
    return GestureDetector(
      onTap: () {
        HapticFeedback.selectionClick();
        setState(() {
          _checkpoint();
          _apply(preset);
        });
      },
      onLongPress: custom ? () => _deletePreset(state, preset) : null,
      child: Column(
        children: [
          Stack(
            children: [
              Container(
                width: 62,
                height: 62,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: on ? scheme.primary : Colors.white24, width: on ? 2 : 1),
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: FutureBuilder<Uint8List?>(
                    future: _thumb(preset),
                    builder: (_, snap) => RotatedBox(
                      quarterTurns: widget.quarterTurns,
                      child: snap.data != null
                          ? Image.memory(snap.data!, fit: BoxFit.cover, gaplessPlayback: true)
                          : Image.memory(widget.previewBytes, fit: BoxFit.cover, cacheWidth: 160),
                    ),
                  ),
                ),
              ),
              if (custom)
                Positioned(
                  top: 3,
                  right: 3,
                  child: Container(
                    padding: const EdgeInsets.all(2),
                    decoration: BoxDecoration(color: scheme.primary, shape: BoxShape.circle),
                    child: const Icon(Icons.star_rounded, size: 10, color: Colors.white),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 5),
          SizedBox(
            width: 62,
            child: Text(
              preset.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: on ? FontWeight.w600 : FontWeight.w400,
                color: on ? scheme.primary : Colors.white70,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _saveTile(ColorScheme scheme, AppState state) {
    final enabled = !_isIdentity;
    return GestureDetector(
      onTap: enabled ? () => _savePreset(state) : null,
      child: Column(
        children: [
          Container(
            width: 62,
            height: 62,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: Colors.white24),
              color: Colors.white10,
            ),
            child: Icon(Icons.add_rounded, color: enabled ? Colors.white : Colors.white24),
          ),
          const SizedBox(height: 5),
          Text('Save', style: TextStyle(fontSize: 11.5, color: enabled ? Colors.white70 : Colors.white24)),
        ],
      ),
    );
  }

  /// The edited photo at full resolution (or the compressed size), as JPEG bytes.
  Future<Uint8List> _renderFull({bool compressed = false}) async {
    final full = await widget.loadFullBytes();
    if (!_hasEdits && !compressed && !_cropped) return full;
    final rendered = await _galleryChannel.invokeMethod<Uint8List>('applyAdjustments', {
      'bytes': full,
      ..._currentArgs,
      if (_cropped) 'crop': [_crop.left, _crop.top, _crop.width, _crop.height],
      'maxSide': compressed ? 4096 : 0,
      'quality': compressed ? 0.80 : 0.95,
    });
    return rendered ?? full;
  }

  Future<void> _share() async {
    setState(() => _saving = true);
    try {
      final out = await _renderFull();
      final base = widget.fileName.replaceAll(RegExp(r'\.[^.]+$'), '');
      if (mounted) await sharePhotoFiles(context, [('${base}_edited.jpg', out)]);
    } catch (e) {
      if (mounted) showError(context, 'Share failed: $e');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _save(_SaveTarget target) async {
    final compressed = target == _SaveTarget.compressedCopy;
    setState(() => _saving = true);
    try {
      if (!await Gal.hasPermission()) await Gal.requestPermission();
      final result = await _renderFull(compressed: compressed);
      if (target == _SaveTarget.original) {
        // iOS asks the user to allow the change; Photos keeps the original for Revert.
        await _galleryChannel.invokeMethod<bool>('saveToOriginal', {'id': widget.assetId, 'bytes': result});
        if (mounted) {
          showInfo(context, 'Original replaced. You can revert it in the Photos app.');
          Navigator.of(context).pop(true);
        }
        return;
      }
      final base = widget.fileName.replaceAll(RegExp(r'\.[^.]+$'), '');
      await Gal.putImageBytes(result, name: '${base}_edited');
      if (mounted) {
        showInfo(context, 'Saved a copy (${formatBytes(result.length)}) to Photos.');
        Navigator.of(context).pop();
      }
    } catch (e) {
      if (mounted) showError(context, 'Save failed: $e');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _pickSave() async {
    final choice = await showModalBottomSheet<_SaveTarget>(
      context: context,
      showDragHandle: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                child: Text('Save Edited Photo', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600)),
              ),
              ListTile(
                leading: Icon(Icons.adaptive.share),
                title: const Text('Share'),
                subtitle: const Text('Send the edited photo to another app, full resolution'),
                onTap: () => Navigator.of(ctx).pop(_SaveTarget.share),
              ),
              ListTile(
                leading: const Icon(Icons.copy_rounded),
                title: const Text('Save as copy'),
                subtitle: const Text('New photo at full resolution; the original stays as it is'),
                onTap: () => Navigator.of(ctx).pop(_SaveTarget.copy),
              ),
              ListTile(
                leading: const Icon(Icons.compress_rounded),
                title: const Text('Save as compressed copy'),
                subtitle: const Text('New photo, ≤ 4096 px at ~80% JPEG quality'),
                onTap: () => Navigator.of(ctx).pop(_SaveTarget.compressedCopy),
              ),
              ListTile(
                enabled: widget.assetId != null,
                leading: const Icon(Icons.save_as_rounded),
                title: const Text('Replace original'),
                subtitle: Text(
                  widget.assetId != null
                      ? 'Overwrites this photo in Photos (you can revert it there)'
                      : 'Only photos from your library can be replaced; this one is saved as a copy',
                ),
                onTap: () => Navigator.of(ctx).pop(_SaveTarget.original),
              ),
            ],
          ),
        ),
      ),
    );
    if (choice == null || !mounted) return;
    await (choice == _SaveTarget.share ? _share() : _save(choice));
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final curveTool = _selectedParam == _params.length; // the last Adjust chip
    final param = _params[curveTool ? 0 : _selectedParam];
    final val = param.get(_adj);
    if (_wantSig != _renderedSig && !_inFlight) _scheduleRender();
    final state = AppScope.of(context);
    final customPresets = state.userPresets.entries.map((e) {
      PhotoAdjustments region(String k) => e.value[k] is Map
          ? PhotoAdjustments.fromMap(Map<String, dynamic>.from(e.value[k] as Map))
          : const PhotoAdjustments();
      return PhotoPreset(
        id: 'custom:${e.key}',
        name: e.key,
        adjustments: PhotoAdjustments.fromMap(e.value),
        subject: region('subject'),
        background: region('background'),
        skin: region('skin'),
      );
    }).toList();
    final allPresets = [...kPhotoPresets, ...customPresets];

    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: const Text('Edit & Filters', style: TextStyle(color: Colors.white, fontSize: 16)),
        actions: [
          IconButton(
            tooltip: 'Undo',
            onPressed: _undo.isEmpty || _saving ? null : () => _step(_undo, _redo),
            icon: const Icon(Icons.undo_rounded),
            color: Colors.white,
            disabledColor: Colors.white30,
          ),
          IconButton(
            tooltip: 'Redo',
            onPressed: _redo.isEmpty || _saving ? null : () => _step(_redo, _undo),
            icon: const Icon(Icons.redo_rounded),
            color: Colors.white,
            disabledColor: Colors.white30,
          ),
          TextButton(
            onPressed: (!_hasEdits && !_cropped) || _saving
                ? null
                : () => setState(() {
                    _checkpoint();
                    _apply(kPhotoPresets.first);
                    _crop = fullCrop;
                    _cropAspect = null;
                    _cropAspectLabel = 'Free';
                    _erase = const [];
                  }),
            child: Text('Reset', style: TextStyle(color: _hasEdits ? Colors.white70 : Colors.white30)),
          ),
          if (_saving)
            const Padding(
              padding: EdgeInsets.all(14),
              child: SizedBox.square(
                dimension: 20,
                child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
              ),
            )
          else
            TextButton(
              onPressed: _pickSave,
              child: Text(
                'Save',
                style: TextStyle(color: scheme.primary, fontWeight: FontWeight.w600, fontSize: 15),
              ),
            ),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: GestureDetector(
              onLongPressStart: (_) => setState(() => _comparing = true),
              onLongPressEnd: (_) => setState(() => _comparing = false),
              onLongPressCancel: () => setState(() => _comparing = false),
              child: Stack(
                alignment: Alignment.center,
                children: [
                  if (_tab == _EditorTab.crop && _displaySize != null)
                    Positioned.fill(
                      child: CropEditor(
                        imageSize: _displaySize!,
                        rect: _crop,
                        aspect: _cropAspect,
                        onStart: _checkpoint,
                        onChanged: (r) => setState(() => _crop = r),
                        child: _photoView(original: false),
                      ),
                    )
                  else if (_tab == _EditorTab.erase && _displaySize != null)
                    Positioned.fill(
                      child: EraseEditor(
                        imageSize: _croppedSize,
                        radius: _brush,
                        pending: _lookSig != _renderedSig ? _pendingStroke : null,
                        onStroke: _addStroke,
                        child: _withCrop(_photoView(original: false)),
                      ),
                    )
                  else
                    InteractiveViewer(
                      minScale: 1,
                      maxScale: 5,
                      child: _withCrop(_photoView(original: _comparing)),
                    ),
                  if (_comparing)
                    Positioned(
                      top: 12,
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                        decoration: BoxDecoration(
                          color: Colors.black54,
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: const Text('Original', style: TextStyle(color: Colors.white, fontSize: 12)),
                      ),
                    ),
                  if (_split && _detecting)
                    _statusChip('Detecting subject…')
                  else if (_rendering && !_comparing && _rendered == null)
                    _statusChip('Rendering…'),
                  if (_rendering && _rendered != null && !_dragging)
                    const Positioned(
                      top: 0,
                      left: 0,
                      right: 0,
                      child: LinearProgressIndicator(minHeight: 2, backgroundColor: Colors.transparent),
                    ),
                ],
              ),
            ),
          ),
          Container(
            color: const Color(0xFF101318),
            padding: const EdgeInsets.only(top: 10),
            child: SafeArea(
              top: false,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (_tab == _EditorTab.presets && _showStrength)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(18, 0, 18, 0),
                      child: Row(
                        children: [
                          const Text('Strength', style: TextStyle(color: Colors.white70, fontSize: 12.5)),
                          Expanded(
                            child: Slider(
                              value: _strength,
                              onChangeStart: (_) => _dragStart(),
                              onChangeEnd: (_) => _dragEnd(),
                              onChanged: (v) => setState(() {
                                _strength = v;
                                _applyStrength();
                              }),
                            ),
                          ),
                          GestureDetector(
                            // Double-tap the number to go back to the default strength.
                            onDoubleTap: () => setState(() {
                              _checkpoint();
                              _strength = _defaultStrength;
                              _applyStrength();
                            }),
                            child: SizedBox(
                              width: 36,
                              child: Text(
                                '${(_strength * 100).round()}',
                                textAlign: TextAlign.right,
                                style: const TextStyle(
                                  fontFamily: 'Geist Mono',
                                  color: Colors.white,
                                  fontSize: 13,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  if (_tab == _EditorTab.presets)
                    SizedBox(
                      height: 92,
                      child: ListView.separated(
                        scrollDirection: Axis.horizontal,
                        padding: const EdgeInsets.symmetric(horizontal: 14),
                        itemCount: allPresets.length + 1,
                        separatorBuilder: (_, _) => const SizedBox(width: 10),
                        itemBuilder: (_, i) {
                          if (i == allPresets.length) return _saveTile(scheme, state);
                          return _presetTile(
                            allPresets[i],
                            custom: i >= kPhotoPresets.length,
                            scheme: scheme,
                            state: state,
                          );
                        },
                      ),
                    )
                  else if (_tab == _EditorTab.crop)
                    _cropPanel(scheme)
                  else if (_tab == _EditorTab.erase)
                    _erasePanel()
                  else ...[
                    if (curveTool)
                      SizedBox(
                        height: 220, // tall enough to place points precisely
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(22, 4, 6, 4),
                          child: Row(
                            children: [
                              Expanded(
                                child: CurveEditor(
                                  points: _adj.curve,
                                  color: scheme.primary,
                                  onStart: _checkpoint,
                                  onChanged: (i, y) => setState(() {
                                    _adj = _adj.copyWith(curve: [..._adj.curve]..[i] = y);
                                    _activePreset = 'custom';
                                  }),
                                ),
                              ),
                              IconButton(
                                tooltip: 'Reset curve',
                                onPressed: _adj.curveIsIdentity
                                    ? null
                                    : () => setState(() {
                                        _checkpoint();
                                        _adj = _adj.copyWith(curve: PhotoAdjustments.identityCurve);
                                      }),
                                icon: const Icon(Icons.restart_alt_rounded, color: Colors.white70),
                              ),
                            ],
                          ),
                        ),
                      )
                    else ...[
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 18),
                        child: Row(
                          children: [
                            Text(param.label, style: const TextStyle(color: Colors.white70, fontSize: 12.5)),
                            const Spacer(),
                            GestureDetector(
                              onDoubleTap: () => setState(() {
                                _checkpoint();
                                _adj = param.set(_adj, 0);
                                _activePreset = 'custom';
                              }),
                              child: Text(
                                '${(val * 100).round()}',
                                style: const TextStyle(
                                  fontFamily: 'Geist Mono',
                                  color: Colors.white,
                                  fontSize: 13,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      Slider(
                        value: val.clamp(param.min, param.max),
                        min: param.min,
                        max: param.max,
                        onChangeStart: (_) => _dragStart(),
                        onChangeEnd: (_) => _dragEnd(),
                        onChanged: (v) {
                          // Detent at 0: within 3% of the range it sticks there, with a tick.
                          if (v.abs() < (param.max - param.min) * 0.03) v = 0;
                          if (v == 0 && param.get(_adj) != 0) HapticFeedback.selectionClick();
                          setState(() {
                            _adj = param.set(_adj, v);
                            _activePreset = 'custom';
                          });
                        },
                      ),
                    ],
                    SizedBox(
                      height: 54,
                      child: ListView.separated(
                        scrollDirection: Axis.horizontal,
                        padding: const EdgeInsets.symmetric(horizontal: 14),
                        itemCount: _params.length + 1,
                        separatorBuilder: (_, _) => const SizedBox(width: 8),
                        itemBuilder: (_, i) {
                          final isCurve = i == _params.length;
                          final on = _selectedParam == i;
                          final modified = isCurve
                              ? !_adj.curveIsIdentity
                              : _params[i].get(_adj).abs() > 0.001;
                          final icon = isCurve ? Icons.show_chart_rounded : _params[i].icon;
                          final label = isCurve ? 'Curve' : _params[i].label;
                          return GestureDetector(
                            onTap: () => setState(() => _selectedParam = i),
                            child: Container(
                              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                              decoration: BoxDecoration(
                                color: on ? scheme.primary.withValues(alpha: 0.22) : Colors.white10,
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(color: on ? scheme.primary : Colors.transparent),
                              ),
                              child: Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  Icon(icon, size: 17, color: on ? scheme.primary : Colors.white70),
                                  const SizedBox(height: 2),
                                  Text(
                                    label,
                                    style: TextStyle(
                                      fontSize: 10.5,
                                      color: modified || on ? Colors.white : Colors.white60,
                                      fontWeight: modified ? FontWeight.w600 : FontWeight.w400,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                  ],
                  const SizedBox(height: 8),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      _ModePill(
                        label: 'Filters',
                        active: _tab == _EditorTab.presets,
                        onTap: () => setState(() => _tab = _EditorTab.presets),
                      ),
                      const SizedBox(width: 10),
                      _ModePill(
                        label: 'Adjust',
                        active: _tab == _EditorTab.adjust,
                        onTap: () => setState(() => _tab = _EditorTab.adjust),
                      ),
                      const SizedBox(width: 10),
                      _ModePill(
                        label: 'Crop',
                        active: _tab == _EditorTab.crop,
                        onTap: () => setState(() => _tab = _EditorTab.crop),
                      ),
                      if (_eraseAvailable) ...[
                        const SizedBox(width: 10),
                        _ModePill(
                          label: 'Erase',
                          active: _tab == _EditorTab.erase,
                          onTap: () => setState(() => _tab = _EditorTab.erase),
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 8),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ModePill extends StatelessWidget {
  const _ModePill({required this.label, required this.active, required this.onTap});
  final String label;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 7),
        decoration: BoxDecoration(
          color: active ? Colors.white24 : Colors.transparent,
          borderRadius: BorderRadius.circular(999),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: active ? Colors.white : Colors.white60,
            fontSize: 13,
            fontWeight: active ? FontWeight.w600 : FontWeight.w400,
          ),
        ),
      ),
    );
  }
}
