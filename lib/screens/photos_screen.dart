import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:flutter/foundation.dart' show debugPrint, mergeSort;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart' hide Thumb;
import 'package:flutter/services.dart';
import 'package:gal/gal.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../app_state.dart';
import '../main.dart';
import '../protocol/exif.dart';
import '../protocol/ptpip.dart';
import '../theme.dart';
import '../widgets.dart';
import '../owned.dart';
import '../protocol/gdrive.dart';
import 'drive_screen.dart';
import 'edit_photo_screen.dart';
import 'sort_sheet.dart';

const _galleryChannel = MethodChannel('dev.fujiconnect/gallery');

enum DownloadQuality { original, compressed }

/// Returns [bytes] as is, or a JPEG copy sized by the user's compression settings.
Future<Uint8List> _maybeCompress(Uint8List bytes, DownloadQuality quality, AppState settings) async {
  if (quality == DownloadQuality.original) return bytes;
  try {
    final out = await _galleryChannel.invokeMethod<Uint8List>('compressImage', {
      'bytes': bytes,
      'scale': settings.compressScale / 100,
      'quality': settings.compressQuality / 100,
    });
    return out ?? bytes;
  } catch (_) {
    return bytes;
  }
}

/// Opens the system share sheet (AirDrop, Messages, WhatsApp…) for photos already in memory.
Future<void> sharePhotoFiles(BuildContext context, List<(String, Uint8List)> files) async {
  if (files.isEmpty) return;
  final dir = await Directory.systemTemp.createTemp('share');
  final xfiles = <XFile>[];
  for (final (name, bytes) in files) {
    final f = File('${dir.path}/$name');
    await f.writeAsBytes(bytes);
    xfiles.add(XFile(f.path));
  }
  if (!context.mounted) return;
  final size = MediaQuery.sizeOf(context);
  await SharePlus.instance.share(
    // iPad anchors the sheet to a rect; the screen centre works for every caller.
    ShareParams(
      files: xfiles,
      sharePositionOrigin: Rect.fromCenter(center: size.center(Offset.zero), width: 1, height: 1),
    ),
  );
}

/// Asset names can be HEIC, but the bytes we load are JPEG.
String _jpegName(String? name, String fallback) =>
    '${(name ?? fallback).replaceAll(RegExp(r'\.[^.]+$'), '')}.jpg';

/// Loads phone-gallery thumbnails like Photos does: newest request first (the rows just scrolled
/// into view), a few at a time, skipping tiles that scrolled away before their turn; keeps the
/// most recently used bytes.
class _ThumbLoader {
  _ThumbLoader(this._fetch);
  final Future<Uint8List> Function(String id) _fetch;
  static const _maxCached = 600; // ~12 MB of 300 px JPEGs
  static const _maxRunning = 6;
  final _cache = <String, Uint8List>{};
  final _waiting = <(String, void Function(Uint8List), bool Function())>[];
  var _running = 0;

  Uint8List? cached(String id) {
    final b = _cache.remove(id);
    if (b != null) _cache[id] = b; // mark most recently used
    return b;
  }

  void request(String id, void Function(Uint8List) done, bool Function() wanted) {
    _waiting.add((id, done, wanted));
    _pump();
  }

  void clear() => _cache.clear();

  void forget(String id) => _cache.remove(id);

  void _pump() {
    while (_running < _maxRunning && _waiting.isNotEmpty) {
      final (id, done, wanted) = _waiting.removeLast();
      if (!wanted()) continue;
      final hit = cached(id);
      if (hit != null) {
        done(hit);
        continue;
      }
      _running++;
      _fetch(id)
          .then((b) {
            _cache[id] = b;
            if (_cache.length > _maxCached) _cache.remove(_cache.keys.first);
            if (wanted()) done(b);
          })
          .catchError((Object _) {}) // an empty tile; it retries when it scrolls back in
          .whenComplete(() {
            _running--;
            _pump();
          });
    }
  }
}

/// A phone-gallery grid thumbnail.
class _LocalThumb extends StatefulWidget {
  const _LocalThumb({super.key, required this.id, required this.loader});
  final String id;
  final _ThumbLoader loader;

  @override
  State<_LocalThumb> createState() => _LocalThumbState();
}

class _LocalThumbState extends State<_LocalThumb> {
  Uint8List? _bytes;

  @override
  void initState() {
    super.initState();
    _bytes = widget.loader.cached(widget.id);
    if (_bytes == null) widget.loader.request(widget.id, (b) => setState(() => _bytes = b), () => mounted);
  }

  @override
  Widget build(BuildContext context) {
    final b = _bytes;
    if (b == null) return const SizedBox.expand();
    return Image.memory(b, fit: BoxFit.cover, gaplessPlayback: true, filterQuality: FilterQuality.low);
  }
}

class _LocalEntry {
  const _LocalEntry(this.id, this.ts, this.addedTs, this.recent);
  final String id;
  final int ts; // date taken (seconds)
  final int addedTs; // date saved to the library (seconds), 0 when iOS doesn't provide it
  final int recent; // place in iOS's "Recently Saved": 0 = saved last; -1 = not in it
  DateTime? get date => ts > 0 ? DateTime.fromMillisecondsSinceEpoch(ts * 1000) : null;
  DateTime? get addedDate => addedTs > 0 ? DateTime.fromMillisecondsSinceEpoch(addedTs * 1000) : null;
}

bool _byAdded(LibrarySort s) => s == LibrarySort.recentlyAdded || s == LibrarySort.oldestAdded;

/// The library in the chosen order (stable, so ties keep the library's order). "Recently added"
/// follows the iPhone's Recently Saved order first, then everything else by save (or capture) date.
List<_LocalEntry> _sortLocal(List<_LocalEntry> entries, LibrarySort sort) {
  final out = [...entries];
  int saved(_LocalEntry e) => e.addedTs > 0 ? e.addedTs : e.ts;
  switch (sort) {
    case LibrarySort.newest:
      mergeSort(out, compare: (a, b) => b.ts.compareTo(a.ts));
    case LibrarySort.oldest:
      mergeSort(out, compare: (a, b) => a.ts.compareTo(b.ts));
    case LibrarySort.recentlyAdded || LibrarySort.oldestAdded:
      mergeSort(
        out,
        compare: (a, b) {
          if (a.recent >= 0 && b.recent >= 0) return a.recent.compareTo(b.recent);
          if (a.recent >= 0) return -1;
          if (b.recent >= 0) return 1;
          return saved(b).compareTo(saved(a));
        },
      );
      if (sort == LibrarySort.oldestAdded) return out.reversed.toList();
  }
  return out;
}

/// Day groups for the library. By date added, headers read "Saved today" etc.; photos iOS lists as
/// recently saved but without a save date share one "Recently saved" header.
List<_DayGroup<String>> _groupLocal(List<_LocalEntry> entries, LibrarySort sort) {
  final byAdded = _byAdded(sort);
  final map = <String, _DayGroup<String>>{};
  for (final e in entries) {
    final String key;
    final String label;
    if (byAdded && e.addedTs > 0) {
      final day = _dayLabel(e.addedDate);
      key = 'saved-${_dayKey(e.addedDate)}';
      label = day == 'Today' || day == 'Yesterday' ? 'Saved ${day.toLowerCase()}' : 'Saved $day';
    } else if (byAdded && e.recent >= 0) {
      key = 'recently-saved';
      label = 'Recently saved';
    } else {
      key = _dayKey(e.date);
      label = _dayLabel(e.date);
    }
    (map[key] ??= _DayGroup<String>(key, label, [])).items.add(e.id);
  }
  return map.values.toList();
}

/// Drive photos in the chosen order: date taken (EXIF), or "saved" as the date uploaded to Drive.
List<DriveImage> _sortDrive(List<DriveImage> images, LibrarySort sort) {
  final out = [...images];
  int taken(DriveImage d) => d.taken?.millisecondsSinceEpoch ?? 0;
  int uploaded(DriveImage d) => (d.uploaded ?? d.taken)?.millisecondsSinceEpoch ?? 0;
  mergeSort(
    out,
    compare: switch (sort) {
      LibrarySort.newest => (DriveImage a, DriveImage b) => taken(b).compareTo(taken(a)),
      LibrarySort.oldest => (DriveImage a, DriveImage b) => taken(a).compareTo(taken(b)),
      LibrarySort.recentlyAdded => (DriveImage a, DriveImage b) => uploaded(b).compareTo(uploaded(a)),
      LibrarySort.oldestAdded => (DriveImage a, DriveImage b) => uploaded(a).compareTo(uploaded(b)),
    },
  );
  return out;
}

/// Day groups for Drive photos (ids); by upload date the headers read "Uploaded …".
List<_DayGroup<String>> _groupDrive(List<DriveImage> images, LibrarySort sort) {
  final byAdded = _byAdded(sort);
  final map = <String, _DayGroup<String>>{};
  for (final d in images) {
    final date = byAdded ? (d.uploaded ?? d.taken) : d.taken;
    final day = _dayLabel(date);
    final label = !byAdded
        ? day
        : day == 'Today' || day == 'Yesterday'
        ? 'Uploaded ${day.toLowerCase()}'
        : 'Uploaded $day';
    (map[_dayKey(date)] ??= _DayGroup<String>(_dayKey(date), label, [])).items.add(d.id);
  }
  return map.values.toList();
}

class _DayGroup<T> {
  const _DayGroup(this.key, this.label, this.items);
  final String key;
  final String label;
  final List<T> items;
}

const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

String _dayKey(DateTime? d) {
  if (d == null) return 'unknown';
  return '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
}

String _dayLabel(DateTime? d) {
  if (d == null) return 'Camera photos';
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  final day = DateTime(d.year, d.month, d.day);
  final diff = today.difference(day).inDays;
  if (diff == 0) return 'Today';
  if (diff == 1) return 'Yesterday';
  return '${d.day} ${_months[d.month - 1]} ${d.year}';
}

List<_DayGroup<T>> _groupByDay<T>(List<T> items, DateTime? Function(T) dateOf) {
  final map = <String, _DayGroup<T>>{};
  for (final item in items) {
    final d = dateOf(item);
    final k = _dayKey(d);
    final existing = map[k];
    if (existing != null) {
      existing.items.add(item);
    } else {
      map[k] = _DayGroup<T>(k, _dayLabel(d), [item]);
    }
  }
  return map.values.toList();
}

class PhotosScreen extends StatefulWidget {
  const PhotosScreen({super.key});

  /// Bumped when the Photos tab is tapped while already open: the grid scrolls back to the top.
  static final scrollToTop = ValueNotifier<int>(0);

  @override
  State<PhotosScreen> createState() => _PhotosScreenState();
}

class _PhotosScreenState extends State<PhotosScreen> with SingleTickerProviderStateMixin {
  bool _previewingLocal = false;
  bool _previewingDrive = false;
  final _drive = DriveBrowser();
  final _selectedDriveIds = <String>{};
  bool _loadingLocal = false;
  List<_LocalEntry> _localEntries = [];
  final _localCache = <String, Future<Uint8List>>{};
  final _replaced = <String, int>{}; // re-keys a thumbnail after its original was replaced

  // "People": faces found on the phone (native cache), grouped into people. Off until tapped.
  bool _peopleOnly = false;
  bool _scanningFaces = false;
  bool _faceRescan = false; // the shown photos changed mid-scan
  double? _faceProgress; // 0..1 while scanning
  var _faceCount = (done: 0, total: 0); // photos scanned / shown, for the progress line
  final _faceSkipped = <String>{}; // no thumbnail on the phone (iCloud only); retried next launch
  Set<String> _withFaces = {};
  List<({Uint8List cover, Set<String> ids, String key, bool merged})> _people = [];
  Set<String>? _person; // the picked person's photos; null = every photo with a face

  /// Photos of the shown view (phone library or Drive folder).
  List<String> get _faceIds => _previewingDrive
      ? [...?_drive.current?.images.map((d) => d.id)]
      : _localEntries.map((e) => e.id).toList();

  bool _faceShown(String id) => !_peopleOnly || (_person ?? _withFaces).contains(id);

  Future<void> _togglePeople() async {
    setState(() {
      _peopleOnly = !_peopleOnly;
      _person = null;
    });
    if (_peopleOnly) await _scanFaces();
  }

  /// Scans one batch; returns the ids that were scanned (Drive: from Google's 1024 px thumbnails).
  Future<List<String>> _scanFaceBatch(List<String> ids, {required bool drive}) async {
    if (!drive) return await _galleryChannel.invokeListMethod<String>('scanFaces', {'ids': ids}) ?? [];
    final byId = {for (final d in _drive.current?.images ?? <DriveImage>[]) d.id: d};
    final got = <String, Uint8List>{};
    await Future.wait([
      for (final id in ids)
        if (byId[id] case final img?)
          _drive.client!
              .preview(img, size: 1024)
              .then((b) => got[id] = b)
              .catchError((Object _) => Uint8List(0)),
    ]);
    return await _galleryChannel.invokeListMethod<String>('scanFaces', {'images': got}) ?? [];
  }

  /// Regroups; [method] can first merge people (mergePeople) or undo a merge (unmergePerson).
  Future<void> _refreshFaceGroups(
    List<String> ids, {
    String method = 'faceGroups',
    Map<String, String> extra = const {},
  }) async {
    final m = await _galleryChannel.invokeMapMethod<String, dynamic>(method, {'ids': ids, ...extra}) ?? {};
    final people = [
      for (final p in (m['people'] as List? ?? []).cast<Map>())
        (
          cover: p['cover'] as Uint8List,
          ids: {...(p['ids'] as List).cast<String>()},
          key: p['key'] as String,
          merged: p['merged'] as bool? ?? false,
        ),
    ];
    if (!mounted) return;
    setState(() {
      _withFaces = {...(m['withFaces'] as List? ?? []).cast<String>()};
      _people = people;
      // Groups re-form as more photos are scanned: keep the person with the most photos in common.
      final picked = _person;
      if (picked != null) {
        int overlap(Set<String> ids) => ids.intersection(picked).length;
        final best = people.isEmpty
            ? null
            : people.reduce((a, b) => overlap(a.ids) >= overlap(b.ids) ? a : b);
        _person = best != null && overlap(best.ids) > 0 ? best.ids : null; // gone: back to All
      }
    });
  }

  Future<void> _scanFaces() async {
    if (_scanningFaces) {
      _faceRescan = true;
      return;
    }
    setState(() => _scanningFaces = true);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove('faces.yes'); // the first People version's cache (no face prints)
      await prefs.remove('faces.no');
      var round = 0;
      while (mounted && _peopleOnly) {
        final drive = _previewingDrive;
        final ids = _faceIds;
        final pending = (await _galleryChannel.invokeListMethod<String>('facesPending', {'ids': ids}) ?? [])
            .where((id) => !_faceSkipped.contains(id))
            .toList();
        if (!mounted) return;
        setState(() {
          _faceCount = (done: ids.length - pending.length, total: ids.length);
          _faceProgress = ids.isEmpty ? 1 : _faceCount.done / ids.length;
        });
        // Regrouping (and saving) covers every face so far: every few batches, and when done.
        if (round++ % 3 == 0 || pending.isEmpty) await _refreshFaceGroups(ids);
        if (pending.isEmpty) {
          if (!_faceRescan) break;
          _faceRescan = false;
          continue;
        }
        final batch = pending.take(drive ? 12 : 24).toList();
        final done = await _scanFaceBatch(batch, drive: drive);
        _faceSkipped.addAll(batch.where((id) => !done.contains(id)));
      }
    } catch (e) {
      if (mounted) showError(context, 'Face scan failed: $e');
    } finally {
      _faceRescan = false;
      if (mounted) {
        setState(() {
          _scanningFaces = false;
          _faceProgress = null;
        });
      }
    }
  }

  /// Long-press on a person: merge them with another person (the same face the scan split), or undo
  /// earlier merges. Merges are kept on the phone and survive rescans.
  Future<void> _personMenu(int i) async {
    final p = _people[i];
    final others = [
      for (final (j, o) in _people.indexed)
        if (j != i) (j, o),
    ];
    final action = await showModalBottomSheet<String>(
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
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                child: Text(
                  'Person ${i + 1} · ${p.ids.length} photos',
                  style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
                ),
              ),
              if (others.isNotEmpty) ...[
                const Padding(
                  padding: EdgeInsets.fromLTRB(8, 8, 8, 10),
                  child: Text('Same person as… (tap to merge)'),
                ),
                SizedBox(
                  height: 84,
                  child: ListView(
                    scrollDirection: Axis.horizontal,
                    children: [
                      for (final (j, o) in others)
                        _PersonAvatar(
                          label: 'Person ${j + 1}',
                          count: o.ids.length,
                          cover: o.cover,
                          selected: false,
                          onTap: () => Navigator.of(ctx).pop(o.key),
                        ),
                    ],
                  ),
                ),
              ],
              if (p.merged)
                ListTile(
                  leading: const Icon(Icons.call_split_rounded),
                  title: const Text('Undo merges'),
                  subtitle: const Text('Split this person back as the scan found them'),
                  onTap: () => Navigator.of(ctx).pop(''),
                ),
            ],
          ),
        ),
      ),
    );
    if (action == null || !mounted) return;
    await _refreshFaceGroups(
      _faceIds,
      method: action.isEmpty ? 'unmergePerson' : 'mergePeople',
      extra: action.isEmpty ? {'key': p.key} : {'a': p.key, 'b': action},
    );
  }

  /// Row of people under the toolbar: All, then each person (most photos first).
  Widget _peopleStrip() {
    final t = context.tokens;
    final ids = _faceIds.toSet();
    final picked = _people.indexWhere((p) => identical(_person, p.ids));
    final progress = _faceProgress;
    final small = TextStyle(fontSize: 12, color: t.mutedForeground);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (_scanningFaces && progress != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 2, 14, 6),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Scanning faces · ${_faceCount.done} of ${_faceCount.total} · ${(progress * 100).floor()}%',
                  style: small,
                ),
                const SizedBox(height: 5),
                ClipRRect(
                  borderRadius: BorderRadius.circular(99),
                  child: LinearProgressIndicator(value: progress, minHeight: 4, backgroundColor: t.muted),
                ),
              ],
            ),
          ),
        SizedBox(
          height: 84,
          // Swipe sideways for more people; the right edge fades while more are off screen.
          child: _FadeRightWhenScrollable(
            child: ListView(
              scrollDirection: Axis.horizontal,
              physics: const BouncingScrollPhysics(),
              padding: const EdgeInsets.fromLTRB(10, 2, 28, 2),
              children: [
                _PersonAvatar(
                  label: 'All',
                  count: _withFaces.where(ids.contains).length,
                  selected: _person == null,
                  onTap: () => setState(() => _person = null),
                ),
                for (final (i, p) in _people.indexed)
                  _PersonAvatar(
                    label: 'Person ${i + 1}',
                    count: p.ids.length,
                    cover: p.cover,
                    selected: i == picked,
                    onTap: () => setState(() => _person = i == picked ? null : p.ids),
                    onLongPress: () => _personMenu(i),
                  ),
                if (_people.isEmpty)
                  Center(
                    child: Padding(
                      padding: const EdgeInsets.only(left: 8, bottom: 18),
                      child: Text(
                        _scanningFaces ? 'People show up here as they are found…' : 'No faces found yet.',
                        style: small,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  void _forgetLocal(String id) {
    _localCache.removeWhere((k, _) => k.startsWith('$id:'));
    _thumbs.forget(id);
    setState(() => _replaced[id] = (_replaced[id] ?? 0) + 1);
  }

  late final _thumbs = _ThumbLoader((id) => _fetchLocalAsset(id, 300));
  static const _localCacheMax = 400; // ~12 MB of 300 px JPEGs
  final _cameraDates = <int, DateTime?>{};

  int _columns = 3;
  bool _selectMode = false;
  final _selectedHandles = <int>{};
  final _selectedLocalIds = <String>{};
  final _foldedDays = <String>{};
  // The size chosen in Settings, unless the selection bar switched it for this session.
  DownloadQuality? _qualityPick;
  DownloadQuality get _quality =>
      _qualityPick ??
      (AppScope.read(context).defaultCompressed ? DownloadQuality.compressed : DownloadQuality.original);
  String? _batchStatus;
  double? _batchProgress; // 0..1 over the whole batch while downloading
  bool _batchCancel = false; // Cancel tapped: stop after the photo in flight

  /// After Cancel: says how many were saved; the selection stays so the rest can be saved later.
  void _batchStopped(int saved, bool share) {
    if (!mounted) return;
    showInfo(context, share ? 'Share cancelled.' : 'Stopped. Saved $saved photo${saved == 1 ? '' : 's'}.');
  }

  final _pointers = <int, Offset>{};
  double? _pinchStartDist;

  // Tiles on screen right now (SliverGrid builds only those), for hit-testing a drag.
  final _mountedTiles = <Object?, BuildContext>{};
  // Bumped on every selection change. Only the overlays, headers and bars listen to it, so selecting
  // never rebuilds the grid or the photos themselves.
  final _selTick = ValueNotifier<int>(0);
  Timer? _dateTimer;
  int? _rangeLo;
  int? _rangeHi;
  final _gridScroll = ScrollController();
  final _gridKey = GlobalKey();
  List<Object?> _dragOrder = const [];
  Set<Object?>? _dragSet;
  Set<Object?> _dragBase = const {};
  int? _dragAnchor;
  bool _dragTargetValue = true;
  int? _lastDragHit;
  Offset? _dragPos;
  Timer? _autoScroll;

  /// Column changes ease in: the grid starts at the old tile size around the fingers and settles.
  late final _zoomAnim = AnimationController(vsync: this, duration: const Duration(milliseconds: 240));
  double _zoomFrom = 1;
  Offset _zoomOrigin = Offset.zero; // in the grid's own coordinates

  @override
  void initState() {
    super.initState();
    PhotosScreen.scrollToTop.addListener(_toTop);
    _drive.addListener(_onDrive);
  }

  void _onDrive() {
    if (!mounted) return;
    final ids = {...?_drive.current?.images.map((d) => d.id)};
    _selectedDriveIds.removeWhere((id) => !ids.contains(id)); // another folder: drop stale picks
    setState(() {});
    if (_peopleOnly && _previewingDrive) _scanFaces(); // a newly opened folder
  }

  void _toTop() {
    if (!_gridScroll.hasClients) return;
    _gridScroll.animateTo(0, duration: const Duration(milliseconds: 380), curve: Curves.easeOutCubic);
  }

  void _scheduleDateRegroup() {
    if (_dateTimer?.isActive ?? false) return;
    _dateTimer = Timer(const Duration(milliseconds: 280), () {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    PhotosScreen.scrollToTop.removeListener(_toTop);
    _drive
      ..removeListener(_onDrive)
      ..dispose();
    _autoScroll?.cancel();
    _dateTimer?.cancel();
    _gridScroll.dispose();
    _zoomAnim.dispose();
    _selTick.dispose();
    super.dispose();
  }

  /// Long-press peek, like iOS Photos: the photo bigger over a blurred grid. Tap it to open the
  /// viewer, or tap outside to close.
  void _peek(Widget preview, VoidCallback open) {
    HapticFeedback.mediumImpact();
    final size = MediaQuery.sizeOf(context);
    showGeneralDialog<void>(
      context: context,
      barrierDismissible: true,
      barrierLabel: 'Close preview',
      barrierColor: Colors.transparent,
      transitionDuration: const Duration(milliseconds: 220),
      transitionBuilder: (_, anim, _, child) {
        final a = CurvedAnimation(parent: anim, curve: Curves.easeOutCubic);
        return FadeTransition(
          opacity: a,
          child: ScaleTransition(scale: Tween(begin: 0.92, end: 1.0).animate(a), child: child),
        );
      },
      pageBuilder: (ctx, _, _) => Stack(
        children: [
          Positioned.fill(
            child: GestureDetector(
              onTap: () => Navigator.of(ctx).pop(),
              child: BackdropFilter(
                filter: ImageFilter.blur(sigmaX: 18, sigmaY: 18),
                child: ColoredBox(color: Colors.black.withValues(alpha: 0.35)),
              ),
            ),
          ),
          Center(
            child: GestureDetector(
              onTap: () {
                Navigator.of(ctx).pop();
                open();
              },
              child: ClipRRect(
                borderRadius: BorderRadius.circular(18),
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: size.width * 0.92, maxHeight: size.height * 0.68),
                  child: preview,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// "All" in select mode: every photo not already on the phone (or every photo, if all are).
  static Iterable<T> _fresh<T>(List<T> items, bool Function(T) owned) {
    final fresh = items.where((x) => !owned(x)).toList();
    return fresh.isEmpty ? items : fresh;
  }

  /// Call after changing a selected set; turns select mode on if needed.
  void _selectionChanged() {
    _selTick.value++;
    if (!_selectMode) setState(() => _selectMode = true);
  }

  Object? _hitTestTile(Offset globalPos) {
    for (final entry in _mountedTiles.entries) {
      final ctx = entry.value;
      if (!ctx.mounted) continue;
      final box = ctx.findRenderObject() as RenderBox?;
      if (box == null || !box.hasSize) continue;
      final local = box.globalToLocal(globalPos);
      if (local.dx >= 0 && local.dy >= 0 && local.dx <= box.size.width && local.dy <= box.size.height) {
        return entry.key;
      }
    }
    return null;
  }

  /// The photo under the pinch, where in it the fingers were (0..1 down the tile) and how far
  /// from the grid's top, so the grid can scroll to keep that photo under the fingers.
  ({Object? item, double frac, double viewY})? _zoomAnchor;

  void _stepColumns(int delta, {Offset? focal}) {
    final next = (_columns + delta).clamp(1, 5);
    if (next == _columns) return;
    HapticFeedback.selectionClick();
    final grid = _gridKey.currentContext?.findRenderObject() as RenderBox?;
    if (focal != null && grid != null) {
      // The tile nearest the fingers (they may rest on a gap or a day header).
      (Object?, RenderBox)? best;
      var bestD = double.infinity;
      for (final MapEntry(:key, :value) in _mountedTiles.entries) {
        final box = value.mounted ? value.findRenderObject() as RenderBox? : null;
        if (box == null || !box.hasSize) continue;
        final d = (box.localToGlobal(box.size.center(Offset.zero)) - focal).distance;
        if (d < bestD) (best, bestD) = ((key, box), d);
      }
      if (best case (final item, final box)) {
        _zoomAnchor = (
          item: item,
          frac: (box.globalToLocal(focal).dy / box.size.height).clamp(0.0, 1.0),
          viewY: grid.globalToLocal(focal).dy,
        );
      }
    }
    if (grid != null) {
      _zoomFrom = next / _columns; // new tiles drawn at the old size first
      _zoomOrigin = focal != null ? grid.globalToLocal(focal) : grid.size.center(Offset.zero);
      _zoomAnim.forward(from: 0);
    }
    setState(() => _columns = next);
  }

  void _onGridPointerDown(PointerDownEvent e) {
    _pointers[e.pointer] = e.position;
    if (_pointers.length == 2) {
      final pts = _pointers.values.toList();
      _pinchStartDist = (pts[0] - pts[1]).distance;
    }
  }

  void _onGridPointerMove(PointerMoveEvent e) {
    if (!_pointers.containsKey(e.pointer)) return;
    _pointers[e.pointer] = e.position;
    if (_pointers.length == 2 && _pinchStartDist != null) {
      final pts = _pointers.values.toList();
      final dist = (pts[0] - pts[1]).distance;
      final ratio = dist / _pinchStartDist!;
      final focal = (pts[0] + pts[1]) / 2;
      if (ratio > 1.24) {
        _stepColumns(-1, focal: focal);
        _pinchStartDist = dist;
      } else if (ratio < 0.80) {
        _stepColumns(1, focal: focal);
        _pinchStartDist = dist;
      }
    }
  }

  void _onGridPointerUp(PointerEvent e) {
    _pointers.remove(e.pointer);
    if (_pointers.length < 2) _pinchStartDist = null;
  }

  /// Like iOS Photos: every photo between the first and the current one takes the first photo's
  /// new state; photos the range shrinks away from go back to how they were before the drag.
  void _applyRange(int hitIdx) {
    final anchor = _dragAnchor;
    final set = _dragSet;
    if (anchor == null || set == null || hitIdx < 0 || hitIdx == _lastDragHit) return;
    if (_lastDragHit != null) HapticFeedback.selectionClick();
    _lastDragHit = hitIdx;
    final lo = math.min(anchor, hitIdx);
    final hi = math.max(anchor, hitIdx);
    // Touch only the old and new range, not the whole selection.
    for (var i = math.min(lo, _rangeLo ?? lo); i <= math.max(hi, _rangeHi ?? hi); i++) {
      final x = _dragOrder[i];
      final on = i >= lo && i <= hi ? _dragTargetValue : _dragBase.contains(x);
      on ? set.add(x) : set.remove(x);
    }
    _rangeLo = lo;
    _rangeHi = hi;
    _selectionChanged();
  }

  void _startDragSelect(
    List<Object?> order,
    Set<Object?> selectedSet,
    Object? item,
    Offset pos, {
    bool forceSelect = false,
  }) {
    HapticFeedback.selectionClick();
    _dragOrder = order;
    _dragSet = selectedSet;
    _dragBase = {...selectedSet};
    _dragAnchor = order.indexOf(item);
    _lastDragHit = null;
    _rangeLo = null;
    _rangeHi = null;
    _dragPos = pos;
    _dragTargetValue = forceSelect || !selectedSet.contains(item);
    _applyRange(_dragAnchor!);
    _autoScroll ??= Timer.periodic(const Duration(milliseconds: 16), (_) => _autoScrollTick());
  }

  void _dragMove(Offset pos) {
    _dragPos = pos;
    final hit = _hitTestTile(pos);
    if (hit != null) _applyRange(_dragOrder.indexOf(hit));
  }

  /// Scrolls the grid while the finger rests near its top or bottom edge during a drag.
  void _autoScrollTick() {
    final pos = _dragPos;
    final box = _gridKey.currentContext?.findRenderObject() as RenderBox?;
    if (pos == null || box == null || !_gridScroll.hasClients) return;
    final y = box.globalToLocal(pos).dy;
    const edge = 70.0;
    // The selection bar and tab bar cover the bottom.
    final bottom = box.size.height - MediaQuery.paddingOf(context).bottom - _selectionBarSpace;
    final over = y < edge ? y - edge : math.max(0.0, y - (bottom - edge));
    if (over == 0) return;
    final p = _gridScroll.position;
    final next = (p.pixels + (over / 3).clamp(-22.0, 22.0)).clamp(p.minScrollExtent, p.maxScrollExtent);
    if (next == p.pixels) return;
    _gridScroll.jumpTo(next);
    _dragMove(pos);
  }

  void _endDragSelect() {
    _autoScroll?.cancel();
    _autoScroll = null;
    _dragAnchor = null;
    _lastDragHit = null;
    _dragSet = null;
    _dragPos = null;
  }

  Future<void> _loadLocalGallery() async {
    setState(() {
      _loadingLocal = true;
      _previewingLocal = true;
    });
    try {
      final raw = await _galleryChannel.invokeListMethod<Map<dynamic, dynamic>>('listPhotoEntries');
      _localCache.clear();
      _thumbs.clear();
      final entries = (raw ?? []).map((m) {
        return _LocalEntry(
          m['id'] as String,
          (m['ts'] as num?)?.toInt() ?? 0,
          (m['added'] as num?)?.toInt() ?? 0,
          (m['recent'] as num?)?.toInt() ?? -1,
        );
      }).toList();
      // Shows in the `flutter run` console which "recently added" source this phone provides.
      debugPrint(
        '[photos] ${entries.length} photos; save date for ${entries.where((e) => e.addedTs > 0).length}, '
        'in Recently Saved: ${entries.where((e) => e.recent >= 0).length}',
      );
      if (mounted) {
        setState(() {
          _localEntries = entries;
          final ids = entries.map((e) => e.id).toSet();
          _selectedLocalIds.removeWhere((id) => !ids.contains(id));
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() => _previewingLocal = false);
        showError(context, 'Could not read phone gallery: $e');
      }
    } finally {
      if (mounted) setState(() => _loadingLocal = false);
    }
  }

  Future<Uint8List> _fetchLocalAsset(String id, int maxSize) async {
    final bytes = await _galleryChannel.invokeMethod<Uint8List>('loadImage', {'id': id, 'maxSize': maxSize});
    if (bytes == null) throw StateError('Empty image');
    return bytes;
  }

  /// Thumbnails are cached, newest-used last, up to [_localCacheMax]; full-size loads are not.
  Future<Uint8List> _loadLocalAsset(String id, {int maxSize = 300}) {
    if (maxSize <= 0) return _fetchLocalAsset(id, maxSize);
    final key = '$id:$maxSize';
    final hit = _localCache.remove(key);
    if (hit != null) return _localCache[key] = hit;
    if (_localCache.length >= _localCacheMax) _localCache.remove(_localCache.keys.first);
    final f = _fetchLocalAsset(id, maxSize);
    return _localCache[key] = f.catchError((Object e) {
      _localCache.remove(key); // let a failed thumbnail retry when it scrolls back in
      throw e;
    });
  }

  /// Saves the selected camera photos to Photos, or with [share] opens the share sheet instead.
  Future<void> _saveSelectedCamera(List<int> allHandles, {bool share = false}) async {
    final targets = allHandles.where(_selectedHandles.contains).toList();
    if (targets.isEmpty) return;
    final state = AppScope.read(context);
    setState(() => _batchStatus = '0 / ${targets.length}');
    var saved = 0;
    final files = <(String, Uint8List)>[];
    try {
      if (!share && !await Gal.hasPermission()) await Gal.requestPermission();
      final n = targets.length;
      for (var i = 0; i < n; i++) {
        if (_batchCancel) break;
        void progress(double done) {
          if (!mounted) return;
          setState(() {
            _batchProgress = (i + done) / n;
            _batchStatus = '${i + 1}/$n · ${(_batchProgress! * 100).floor()}%';
          });
        }

        progress(0);
        final info = await state.wifi.photoInfo(targets[i]);
        if (!info.isJpeg && !share) continue; // Photos takes JPEG only; the share sheet takes any file
        final raw = await state.wifi.getPhoto(info.handle, progress: (read, size) => progress(read / size));
        if (_batchCancel) break;
        if (info.isJpeg && _quality == DownloadQuality.compressed && mounted) {
          setState(() => _batchStatus = '${i + 1}/$n · Compressing…');
        }
        if (share) {
          files.add((info.name, info.isJpeg ? await _maybeCompress(raw, _quality, state) : raw));
          continue;
        }
        final out = await _maybeCompress(raw, _quality, state);
        await Gal.putImageBytes(out, name: info.name.replaceAll(RegExp(r'\.[^.]+$'), ''));
        unawaited(OwnedPhotos.instance.markSaved(OwnedPhotos.cameraKey(info.name, info.captureDate)));
        saved++;
      }
      if (_batchCancel) {
        _batchStopped(saved, share);
      } else if (share) {
        if (mounted) await sharePhotoFiles(context, files);
      } else if (mounted) {
        setState(() {
          _selectMode = false;
          _selectedHandles.clear();
        });
        showInfo(
          context,
          'Saved $saved ${_quality == DownloadQuality.compressed ? 'compressed ' : ''}photo${saved == 1 ? '' : 's'} to Photos.',
        );
      }
    } catch (e) {
      if (mounted) showError(context, 'Save failed: $e');
    } finally {
      _batchCancel = false;
      if (mounted) {
        setState(() {
          _batchStatus = null;
          _batchProgress = null;
        });
      }
    }
  }

  /// Saves the selected phone photos as copies, or with [share] opens the share sheet instead.
  Future<void> _saveSelectedLocal({bool share = false}) async {
    final state = AppScope.read(context);
    final targets = _localEntries.map((e) => e.id).where(_selectedLocalIds.contains).toList();
    if (targets.isEmpty) return;
    setState(() => _batchStatus = '0 / ${targets.length}');
    var saved = 0;
    final files = <(String, Uint8List)>[];
    try {
      if (!share && !await Gal.hasPermission()) await Gal.requestPermission();
      for (var i = 0; i < targets.length; i++) {
        if (_batchCancel) break;
        if (mounted) setState(() => _batchStatus = '${i + 1} / ${targets.length}');
        final raw = await _loadLocalAsset(targets[i], maxSize: 0);
        if (_batchCancel) break;
        final out = await _maybeCompress(raw, _quality, state);
        if (share) {
          files.add(('FujiConnect_${i + 1}.jpg', out));
          continue;
        }
        await Gal.putImageBytes(out, name: 'FujiConnect_${DateTime.now().millisecondsSinceEpoch}_$i');
        saved++;
      }
      if (_batchCancel) {
        _batchStopped(saved, share);
      } else if (share) {
        if (mounted) await sharePhotoFiles(context, files);
      } else if (mounted) {
        setState(() {
          _selectMode = false;
          _selectedLocalIds.clear();
        });
        showInfo(
          context,
          'Saved $saved ${_quality == DownloadQuality.compressed ? 'compressed ' : ''}photo${saved == 1 ? '' : 's'} to Photos.',
        );
      }
    } catch (e) {
      if (mounted) showError(context, 'Save failed: $e');
    } finally {
      _batchCancel = false;
      if (mounted) setState(() => _batchStatus = null);
    }
  }

  /// Downloads the selected Drive photos and saves them to Photos, or with [share] shares them.
  /// Drive is read-only here: edits and saves always go to the phone, never back to Drive.
  Future<void> _saveSelectedDrive({bool share = false}) async {
    final state = AppScope.read(context);
    final client = _drive.client;
    final targets = [...?_drive.current?.images.where((d) => _selectedDriveIds.contains(d.id))];
    if (targets.isEmpty || client == null) return;
    setState(() => _batchStatus = '0 / ${targets.length}');
    var saved = 0;
    final files = <(String, Uint8List)>[];
    try {
      if (!share && !await Gal.hasPermission()) await Gal.requestPermission();
      // Four at a time, like a browser: one ~10 MB original takes ~3.4 s alone, four together
      // take about half as long each (measured). Each is saved as soon as it arrives.
      final n = targets.length;
      var next = 0, finished = 0;
      if (mounted) setState(() => _batchProgress = 0);
      Future<void> worker() async {
        while (!_batchCancel && next < n) {
          final img = targets[next++];
          final raw = await client.download(img.id);
          if (_batchCancel) return;
          final out = await _maybeCompress(raw, _quality, state);
          final name = img.name.replaceAll(RegExp(r'\.[^.]+$'), '');
          if (share) {
            files.add(('$name.jpg', out));
          } else {
            await Gal.putImageBytes(out, name: name);
            unawaited(OwnedPhotos.instance.markSaved(OwnedPhotos.driveKey(img.id)));
            saved++;
          }
          finished++;
          if (mounted) {
            setState(() {
              _batchStatus = '$finished / $n';
              _batchProgress = finished / n;
            });
          }
        }
      }

      await Future.wait([for (var w = 0; w < math.min(4, n); w++) worker()]);
      if (_batchCancel) {
        _batchStopped(saved, share);
      } else if (share) {
        if (mounted) await sharePhotoFiles(context, files);
      } else if (mounted) {
        setState(() {
          _selectMode = false;
          _selectedDriveIds.clear();
        });
        showInfo(
          context,
          'Saved $saved ${_quality == DownloadQuality.compressed ? 'compressed ' : ''}photo${saved == 1 ? '' : 's'} to Photos.',
        );
      }
    } catch (e) {
      if (mounted) showError(context, 'Save failed: $e');
    } finally {
      _batchCancel = false;
      if (mounted) {
        setState(() {
          _batchStatus = null;
          _batchProgress = null;
        });
      }
    }
  }

  Widget _toolbar({
    required BuildContext context,
    required int totalCount,
    required int Function() selectedCount,
    required VoidCallback onToggleSelectAll,
    Widget? leading,
    Widget? sort,
  }) {
    final t = context.tokens;
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 6),
      child: Row(
        children: [
          // Select mode keeps the row short: "3 selected", All/Clear and Done only.
          if (_selectMode)
            ListenableBuilder(
              listenable: _selTick,
              builder: (context, _) => Text(
                '${selectedCount()} selected',
                style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
              ),
            )
          else if (leading != null) ...[
            // Gets the free space and ellipsizes a long name instead of overflowing (an overflowed
            // chip drew its × outside the hit area, so it couldn't be tapped).
            Expanded(
              child: Align(alignment: Alignment.centerLeft, child: leading),
            ),
            const SizedBox(width: 8),
          ] else
            Text(
              '$totalCount photo${totalCount == 1 ? '' : 's'}',
              style: TextStyle(fontSize: 13, color: t.mutedForeground, fontWeight: FontWeight.w500),
            ),
          if (_selectMode || leading == null) const Spacer(),
          if (sort != null && !_selectMode) ...[sort, const SizedBox(width: 8)],
          if (_selectMode)
            ListenableBuilder(
              listenable: _selTick,
              builder: (context, _) => TextButton(
                onPressed: _batchStatus != null ? null : onToggleSelectAll,
                style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                child: Text(selectedCount() == totalCount ? 'Clear' : 'All'),
              ),
            ),
          FilledButton.tonal(
            onPressed: _batchStatus != null
                ? null
                : () => setState(() {
                    _selectMode = !_selectMode;
                    if (!_selectMode) {
                      _selectedHandles.clear();
                      _selectedLocalIds.clear();
                      _selectedDriveIds.clear();
                    }
                  }),
            style: FilledButton.styleFrom(
              minimumSize: const Size(0, 34),
              padding: const EdgeInsets.symmetric(horizontal: 12),
              backgroundColor: _selectMode ? scheme.primary.withValues(alpha: 0.16) : null,
            ),
            child: Text(_selectMode ? 'Done' : 'Select', style: const TextStyle(fontSize: 13)),
          ),
        ],
      ),
    );
  }

  /// Space the floating selection bar takes above the tab bar (bar height plus gaps).
  static const _selectionBarSpace = 86.0;

  Widget _selectionBar({
    required BuildContext context,
    required int count,
    required VoidCallback onSave,
    required VoidCallback onShare,
  }) {
    final t = context.tokens;
    final scheme = Theme.of(context).colorScheme;
    final busy = _batchStatus != null;
    final compressed = _quality == DownloadQuality.compressed;
    return Padding(
      // The body's bottom padding is the floating tab bar's full height (safe area included),
      // so the bar always sits just above it on every phone.
      padding: EdgeInsets.fromLTRB(12, 0, 12, MediaQuery.paddingOf(context).bottom + 10),
      child: Container(
        padding: const EdgeInsets.fromLTRB(16, 10, 10, 10),
        decoration: BoxDecoration(
          color: scheme.surface,
          borderRadius: BorderRadius.circular(22),
          border: Border.all(color: t.border),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.12),
              blurRadius: 18,
              offset: const Offset(0, 6),
            ),
          ],
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        count == 0 ? 'Select photos' : '$count selected',
                        style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
                      ),
                      const SizedBox(height: 2),
                      // Tap to switch the size used by Save and Share.
                      InkWell(
                        borderRadius: BorderRadius.circular(6),
                        onTap: busy
                            ? null
                            : () => setState(
                                () => _qualityPick = compressed
                                    ? DownloadQuality.original
                                    : DownloadQuality.compressed,
                              ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              compressed
                                  ? 'Compressed · ${AppScope.of(context).compressScale}% size'
                                  : 'Original size',
                              style: TextStyle(
                                fontSize: 12,
                                color: scheme.primary,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                            Icon(Icons.unfold_more_rounded, size: 14, color: scheme.primary),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                if (busy)
                  IconButton.filledTonal(
                    tooltip: 'Cancel',
                    onPressed: _batchCancel ? null : () => setState(() => _batchCancel = true),
                    icon: const Icon(Icons.close_rounded, size: 20),
                  )
                else
                  IconButton.filledTonal(
                    tooltip: 'Share',
                    onPressed: count == 0 ? null : onShare,
                    icon: Icon(Icons.adaptive.share, size: 20),
                  ),
                const SizedBox(width: 6),
                FilledButton.icon(
                  onPressed: count == 0 || busy ? null : onSave,
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(0, 44),
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                  ),
                  icon: busy
                      ? const SizedBox.square(
                          dimension: 15,
                          child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                        )
                      : const Icon(Icons.download_rounded, size: 18),
                  label: Text(
                    _batchCancel ? 'Stopping…' : _batchStatus ?? 'Save',
                    style: const TextStyle(fontSize: 14),
                  ),
                ),
              ],
            ),
            if (_batchProgress != null) ...[
              const SizedBox(height: 8),
              Padding(
                padding: const EdgeInsets.only(right: 6),
                child: LinearProgressIndicator(
                  value: _batchProgress,
                  minHeight: 4,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildGroupedGrid<T>({
    required BuildContext context,
    required List<T> flatItems,
    required List<_DayGroup<T>> groups,
    required Set<T> selectedSet,
    required Future<void> Function()? onRefresh,
    required Widget Function(T item) tileBuilder,
    required void Function(int flatIndex) onOpenViewer,
    bool Function(T item)? owned, // already on the phone: badged, and skipped by "Select all"
    Widget Function(T item)? previewBuilder, // long-press peek (bigger image); else the tile
  }) {
    final t = context.tokens;
    final scheme = Theme.of(context).colorScheme;
    const spacing = 2.0;
    const radius = 3.0;
    final ratio = _columns == 1 ? 4 / 3 : 1.0;
    // Drag ranges follow what is on screen: day groups in order, folded days left out.
    final order = <Object?>[
      for (final g in groups)
        if (!_foldedDays.contains(g.key)) ...g.items,
    ];

    return Listener(
      onPointerDown: _onGridPointerDown,
      onPointerMove: _onGridPointerMove,
      onPointerUp: _onGridPointerUp,
      onPointerCancel: _onGridPointerUp,
      child: GestureDetector(
        dragStartBehavior: DragStartBehavior.down, // anchor on the photo first touched
        onHorizontalDragStart: _selectMode && _batchStatus == null
            ? (d) {
                final hit = _hitTestTile(d.globalPosition);
                if (hit != null) _startDragSelect(order, selectedSet, hit, d.globalPosition);
              }
            : null,
        onHorizontalDragUpdate: _selectMode ? (d) => _dragMove(d.globalPosition) : null,
        onHorizontalDragEnd: _selectMode ? (_) => _endDragSelect() : null,
        onHorizontalDragCancel: _selectMode ? _endDragSelect : null,
        child: RefreshIndicator.adaptive(
          onRefresh: onRefresh ?? () async {},
          notificationPredicate: onRefresh == null ? (_) => false : defaultScrollNotificationPredicate,
          child: LayoutBuilder(
            builder: (context, box) {
              const headerH = 48.0;
              final tileW = (box.maxWidth - 24 - spacing * (_columns - 1)) / _columns;
              final tileH = tileW / ratio;
              // Like Photos: one flat list of rows (a day header or one row of photos) with known
              // heights, so only what is on screen is built and laid out, even for tens of thousands.
              final rows = <(_DayGroup<T>, int)>[
                for (final g in groups) ...[
                  (g, -1),
                  if (!_foldedDays.contains(g.key))
                    for (var i = 0; i < g.items.length; i += _columns) (g, i),
                ],
              ];
              // After a pinch changed the columns: scroll so the pinched photo stays under the fingers.
              if (_zoomAnchor case final a?) {
                _zoomAnchor = null;
                final g = groups.where((g) => g.items.contains(a.item)).firstOrNull;
                if (g != null) {
                  final j = g.items.indexOf(a.item as T);
                  final rowStart = j - j % _columns;
                  var y = 4.0; // the list's top padding
                  for (final (rg, start) in rows) {
                    if (identical(rg, g) && start == rowStart) break;
                    y += start < 0 ? headerH : tileH + spacing;
                  }
                  final target = y + a.frac * tileH - a.viewY;
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    if (!_gridScroll.hasClients) return;
                    final p = _gridScroll.position;
                    _gridScroll.jumpTo(target.clamp(p.minScrollExtent, p.maxScrollExtent));
                  });
                }
              }
              Widget header(_DayGroup<T> g) {
                final folded = _foldedDays.contains(g.key);
                return Row(
                  children: [
                    Expanded(
                      child: InkWell(
                        borderRadius: BorderRadius.circular(10),
                        onTap: () => setState(() {
                          folded ? _foldedDays.remove(g.key) : _foldedDays.add(g.key);
                        }),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 8),
                          child: Row(
                            children: [
                              AnimatedRotation(
                                turns: folded ? -0.25 : 0,
                                duration: const Duration(milliseconds: 220),
                                child: Icon(
                                  Icons.keyboard_arrow_down_rounded,
                                  size: 20,
                                  color: t.mutedForeground,
                                ),
                              ),
                              const SizedBox(width: 4),
                              Text(
                                g.label,
                                style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                              ),
                              const SizedBox(width: 6),
                              Text(
                                '· ${g.items.length}',
                                style: TextStyle(fontSize: 13, color: t.mutedForeground),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    ListenableBuilder(
                      listenable: _selTick,
                      builder: (context, _) {
                        // "Select all" leaves out photos already on the phone (all of them if that's all).
                        final fresh = owned == null ? g.items : g.items.where((x) => !owned(x)).toList();
                        final targets = fresh.isEmpty ? g.items : fresh;
                        final allOn = targets.isNotEmpty && targets.every(selectedSet.contains);
                        return TextButton(
                          onPressed: _batchStatus != null
                              ? null
                              : () {
                                  if (allOn) {
                                    selectedSet.removeAll(g.items);
                                  } else {
                                    selectedSet.addAll(targets);
                                  }
                                  _selectionChanged();
                                },
                          style: TextButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                            foregroundColor: scheme.primary,
                          ),
                          child: Text(allOn ? 'Deselect' : 'Select all'),
                        );
                      },
                    ),
                  ],
                );
              }

              Widget tileFor(T item) => _SelectableTile(
                key: ValueKey(item),
                item: item,
                registry: _mountedTiles,
                selection: _selTick,
                isSelected: () => selectedSet.contains(item),
                radius: radius,
                selectMode: _selectMode,
                // Long-press peeks at the photo (selecting is the Select button's job).
                onLongPressStart: (_) => _peek(
                  previewBuilder?.call(item) ??
                      SizedBox.square(
                        dimension: MediaQuery.sizeOf(context).width * 0.8,
                        child: tileBuilder(item),
                      ),
                  () => onOpenViewer(flatItems.indexOf(item)),
                ),
                onLongPressMoveUpdate: (_) {},
                onLongPressEnd: (_) {},
                onTap: () {
                  if (_selectMode) {
                    if (_batchStatus != null) return; // the selection is being saved
                    if (!selectedSet.remove(item)) selectedSet.add(item);
                    _selTick.value++;
                  } else {
                    onOpenViewer(flatItems.indexOf(item));
                  }
                },
                child: owned == null
                    ? tileBuilder(item)
                    : Stack(
                        fit: StackFit.expand,
                        children: [
                          tileBuilder(item),
                          ListenableBuilder(
                            listenable: OwnedPhotos.instance,
                            builder: (_, _) => owned(item) ? const _OwnedBadge() : const SizedBox.shrink(),
                          ),
                        ],
                      ),
              );

              return AnimatedBuilder(
                animation: _zoomAnim,
                builder: (context, child) {
                  final t = Curves.easeOutCubic.transform(_zoomAnim.value);
                  final k = _zoomFrom + (1 - _zoomFrom) * t;
                  return Transform(
                    transform: Matrix4.identity()
                      ..translateByDouble(_zoomOrigin.dx * (1 - k), _zoomOrigin.dy * (1 - k), 0, 1)
                      ..scaleByDouble(k, k, 1, 1),
                    child: child,
                  );
                },
                child: CustomScrollView(
                  key: _gridKey,
                  controller: _gridScroll,
                  physics: const AlwaysScrollableScrollPhysics(),
                  slivers: [
                    SliverPadding(
                      padding: EdgeInsets.fromLTRB(
                        12,
                        4,
                        12,
                        _selectMode
                            ? MediaQuery.paddingOf(context).bottom + _selectionBarSpace
                            : tabBarClearance,
                      ),
                      sliver: SliverVariedExtentList.builder(
                        itemCount: rows.length,
                        itemExtentBuilder: (i, _) => i >= rows.length
                            ? null
                            : rows[i].$2 < 0
                            ? headerH
                            : tileH + spacing,
                        itemBuilder: (context, i) {
                          final (g, start) = rows[i];
                          if (start < 0) return Align(alignment: Alignment.bottomCenter, child: header(g));
                          return Padding(
                            padding: const EdgeInsets.only(bottom: spacing),
                            child: Row(
                              children: [
                                for (var k = 0; k < _columns; k++) ...[
                                  if (k > 0) const SizedBox(width: spacing),
                                  SizedBox(
                                    width: tileW,
                                    height: tileH,
                                    child: start + k < g.items.length ? tileFor(g.items[start + k]) : null,
                                  ),
                                ],
                              ],
                            ),
                          );
                        },
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    if (!state.wifiConnected) {
      if (_previewingDrive) return _buildDrivePreview(context);
      if (_previewingLocal) {
        return _buildLocalPreview(context);
      }
      return _Empty(
        icon: Icons.wifi_off_rounded,
        text: 'No photo session. On Connect, connect Bluetooth and tap “Turn on camera Wi-Fi”.',
        action: Column(
          children: [
            FilledButton.tonalIcon(
              onPressed: _loadingLocal ? null : _loadLocalGallery,
              icon: const Icon(Icons.photo_library_outlined, size: 18),
              label: const Text('Preview Phone Gallery'),
            ),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: () {
                setState(() => _previewingDrive = true);
                _drive.start();
              },
              icon: const Icon(Icons.add_to_drive_rounded, size: 18),
              label: const Text('Preview Google Drive'),
            ),
          ],
        ),
      );
    }
    if (state.wifi.remoteActive) {
      return const _Empty(
        icon: Icons.camera_outlined,
        text: 'Photo browsing pauses while remote mode is on. Stop it on the Remote tab.',
      );
    }
    final handles = state.photoHandles;
    if (handles.isEmpty) {
      return const _Empty(icon: Icons.sd_card_outlined, text: 'The card has no photos.');
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        state.prefetchDates(onBatch: _scheduleDateRegroup);
      }
    });
    final orderMap = <int, int>{for (final (i, h) in handles.indexed) h: i};
    bool camOwned(int h) {
      final info = state.wifi.cachedInfo(h);
      if (info == null) return false;
      final key = OwnedPhotos.cameraKey(info.name, info.captureDate);
      OwnedPhotos.instance.check(key, info.captureDate, info.name);
      return OwnedPhotos.instance.has(key);
    }

    final groups = _groupByDay<int>(handles, (h) => state.cachedDate(h) ?? _cameraDates[h]);
    final sortMenu = SortPill<CameraSort>(
      current: state.cameraSort,
      sections: const {
        'On the card': [
          SortOption(
            CameraSort.newest,
            label: 'Newest first',
            short: 'Newest',
            hint: 'Your latest shots on top',
            icon: Icons.arrow_downward_rounded,
          ),
          SortOption(
            CameraSort.cameraOrder,
            label: 'Camera order',
            short: 'As shot',
            hint: 'The same order as on the card',
            icon: Icons.sd_card_outlined,
          ),
        ],
      },
      onPick: (v) {
        state.setSort(camera: v);
        _toTop(); // a new order starts at its beginning
      },
    );
    return Stack(
      children: [
        Column(
          children: [
            _toolbar(
              context: context,
              totalCount: handles.length,
              sort: sortMenu,
              selectedCount: () => _selectedHandles.length,
              onToggleSelectAll: () {
                if (_selectedHandles.length == handles.length) {
                  _selectedHandles.clear();
                } else {
                  _selectedHandles.addAll(_fresh(handles, camOwned));
                }
                _selTick.value++;
              },
            ),
            Expanded(
              child: _buildGroupedGrid<int>(
                context: context,
                flatItems: handles,
                groups: groups,
                selectedSet: _selectedHandles,
                // No pull to refresh on the camera: re-running the gallery setup mid-session
                // stalled the camera (SetDevicePropValue DF28 unanswered, 2026-12-07).
                onRefresh: null,
                owned: camOwned,
                tileBuilder: (h) => ThumbImage(
                  handle: h,
                  order: orderMap[h] ?? 0,
                  key: ValueKey(h),
                  onDateLoaded: (d) {
                    if (d == null || _cameraDates[h] == d) return;
                    _cameraDates[h] = d;
                    _scheduleDateRegroup();
                  },
                ),
                onOpenViewer: (flatIdx) => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => ViewerScreen(handles: handles, initial: flatIdx),
                  ),
                ),
              ),
            ),
          ],
        ),
        if (_selectMode)
          Align(
            alignment: Alignment.bottomCenter,
            child: ListenableBuilder(
              listenable: _selTick,
              builder: (context, _) => _selectionBar(
                context: context,
                count: _selectedHandles.length,
                onSave: () => _saveSelectedCamera(handles),
                onShare: () => _saveSelectedCamera(handles, share: true),
              ),
            ),
          ),
      ],
    );
  }

  /// A public Google Drive folder in the same grid as the phone library: sort, day groups, select,
  /// batch save/share, viewer and editor. Read-only: saving goes to the phone's Photos.
  Widget _buildDrivePreview(BuildContext context) {
    final t = context.tokens;
    final state = AppScope.of(context);
    final sort = state.librarySort;
    final folder = _drive.current;
    final all = folder?.images ?? const <DriveImage>[];
    final images = _sortDrive(all.where((d) => _faceShown(d.id)).toList(), sort);
    final byId = {for (final d in images) d.id: d};
    bool driveOwned(String id) {
      final key = OwnedPhotos.driveKey(id);
      if (byId[id] case final d?) {
        // Only an EXIF capture time can match the library (taken falls back to the upload time).
        OwnedPhotos.instance.check(key, d.taken == d.uploaded ? null : d.taken, d.name);
      }
      return OwnedPhotos.instance.has(key);
    }

    final flatIds = images.map((d) => d.id).toList();
    final groups = _groupDrive(images, sort);
    final sortMenu = SortPill<LibrarySort>(
      current: sort,
      sections: const {
        'Date taken': [
          SortOption(
            LibrarySort.newest,
            label: 'Newest first',
            short: 'Newest',
            hint: 'Latest shots on top',
            icon: Icons.arrow_downward_rounded,
          ),
          SortOption(
            LibrarySort.oldest,
            label: 'Oldest first',
            short: 'Oldest',
            hint: 'Start from the very first shot',
            icon: Icons.arrow_upward_rounded,
          ),
        ],
        'Date uploaded': [
          SortOption(
            LibrarySort.recentlyAdded,
            label: 'Recently uploaded',
            short: 'Uploaded',
            hint: 'Newest uploads to Drive on top',
            icon: Icons.bolt_rounded,
          ),
          SortOption(
            LibrarySort.oldestAdded,
            label: 'Oldest uploaded',
            short: 'First uploaded',
            hint: 'What was uploaded first, on top',
            icon: Icons.history_rounded,
          ),
        ],
      },
      onPick: (v) {
        state.setSort(library: v);
        _toTop();
      },
    );

    Widget message(IconData icon, String text) => _Empty(icon: icon, text: text);

    return Stack(
      children: [
        Column(
          children: [
            _toolbar(
              context: context,
              totalCount: flatIds.length,
              sort: all.isEmpty
                  ? null
                  : Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _PeopleButton(on: _peopleOnly, progress: _faceProgress, onTap: _togglePeople),
                        const SizedBox(width: 6),
                        sortMenu,
                      ],
                    ),
              selectedCount: () => _selectedDriveIds.length,
              onToggleSelectAll: () {
                if (_selectedDriveIds.length == flatIds.length) {
                  _selectedDriveIds.clear();
                } else {
                  _selectedDriveIds.addAll(_fresh(flatIds, driveOwned));
                }
                _selTick.value++;
              },
              leading: Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                decoration: BoxDecoration(
                  color: t.muted,
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(color: t.border),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.add_to_drive_rounded, size: 14, color: t.mutedForeground),
                    const SizedBox(width: 5),
                    Flexible(
                      child: Text(
                        folder?.name ?? 'Drive',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w500),
                      ),
                    ),
                    const SizedBox(width: 6),
                    GestureDetector(
                      onTap: () => setState(() {
                        _previewingDrive = false;
                        _selectMode = false;
                        _selectedDriveIds.clear();
                        _peopleOnly = false; // People re-scans per view
                        _person = null;
                      }),
                      child: Icon(Icons.close_rounded, size: 15, color: t.mutedForeground),
                    ),
                  ],
                ),
              ),
            ),
            if (!_selectMode)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 2, 12, 6),
                child: DriveLinkBar(browser: _drive),
              ),
            DriveFolderStrip(browser: _drive),
            if (_peopleOnly && all.isNotEmpty) _peopleStrip(),
            SizedBox(
              height: 2,
              child: _drive.loading ? LinearProgressIndicator(minHeight: 2, backgroundColor: t.muted) : null,
            ),
            Expanded(
              child: _drive.noKey
                  ? message(
                      Icons.key_off_rounded,
                      'This build has no Google Drive API key. Add assets/secrets/drive_api_key.txt and rebuild.',
                    )
                  : _drive.error != null
                  ? message(Icons.error_outline_rounded, _drive.error!)
                  : folder == null
                  ? message(
                      Icons.add_to_drive_rounded,
                      _drive.loading
                          ? 'Opening…'
                          : 'Paste the link of a folder shared as “Anyone with the link”.',
                    )
                  : flatIds.isEmpty && _peopleOnly && all.isNotEmpty
                  ? message(
                      Icons.face_outlined,
                      _scanningFaces ? 'Looking for faces…' : 'No faces in this folder.',
                    )
                  : flatIds.isEmpty
                  ? message(
                      Icons.photo_outlined,
                      folder.folders.isEmpty ? 'No photos here.' : 'Open a folder above to see its photos.',
                    )
                  : _buildGroupedGrid<String>(
                      context: context,
                      flatItems: flatIds,
                      groups: groups,
                      selectedSet: _selectedDriveIds,
                      onRefresh: _drive.refresh,
                      owned: driveOwned,
                      // About 25% of the original (Google's resized copy, not the file): sharp at
                      // preview size, a few hundred KB. The grid's thumbnail shows until it arrives.
                      previewBuilder: (id) {
                        final d = byId[id];
                        final w = d?.exif.width, h = d?.exif.height;
                        final side = w == null || h == null
                            ? 1200
                            : (math.max(w, h) * 0.25).round().clamp(600, 1600);
                        final small = d?.thumbUrl(400);
                        return Image.network(
                          d?.thumbUrl(side) ?? '',
                          width: MediaQuery.sizeOf(context).width * 0.85,
                          fit: BoxFit.contain,
                          gaplessPlayback: true,
                          loadingBuilder: (_, child, progress) => progress == null || small == null
                              ? child
                              : Image.network(
                                  small,
                                  cacheWidth: 400,
                                  width: MediaQuery.sizeOf(context).width * 0.85,
                                  fit: BoxFit.contain,
                                ),
                          errorBuilder: (_, _, _) =>
                              Icon(Icons.broken_image_outlined, color: t.mutedForeground),
                        );
                      },
                      tileBuilder: (id) {
                        final url = byId[id]?.thumbUrl(400);
                        return ColoredBox(
                          color: t.muted,
                          child: url == null
                              ? Icon(Icons.image_outlined, color: t.mutedForeground)
                              : Image.network(
                                  url,
                                  fit: BoxFit.cover,
                                  cacheWidth: 400,
                                  gaplessPlayback: true,
                                  errorBuilder: (_, _, _) =>
                                      Icon(Icons.broken_image_outlined, color: t.mutedForeground),
                                ),
                        );
                      },
                      onOpenViewer: (flatIdx) => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) =>
                              _DriveViewerScreen(client: _drive.client!, images: images, initial: flatIdx),
                        ),
                      ),
                    ),
            ),
          ],
        ),
        if (_selectMode)
          Align(
            alignment: Alignment.bottomCenter,
            child: ListenableBuilder(
              listenable: _selTick,
              builder: (context, _) => _selectionBar(
                context: context,
                count: _selectedDriveIds.length,
                onSave: _saveSelectedDrive,
                onShare: () => _saveSelectedDrive(share: true),
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildLocalPreview(BuildContext context) {
    final t = context.tokens;
    final state = AppScope.of(context);
    final sort = state.librarySort;
    final entries = _sortLocal(
      _peopleOnly ? _localEntries.where((e) => _faceShown(e.id)).toList() : _localEntries,
      sort,
    );
    final flatIds = entries.map((e) => e.id).toList();
    final groups = _groupLocal(entries, sort);
    final sortMenu = SortPill<LibrarySort>(
      current: sort,
      sections: const {
        'Date taken': [
          SortOption(
            LibrarySort.newest,
            label: 'Newest first',
            short: 'Newest',
            hint: 'Latest shots on top',
            icon: Icons.arrow_downward_rounded,
          ),
          SortOption(
            LibrarySort.oldest,
            label: 'Oldest first',
            short: 'Oldest',
            hint: 'Start from the very first shot',
            icon: Icons.arrow_upward_rounded,
          ),
        ],
        'Date saved': [
          SortOption(
            LibrarySort.recentlyAdded,
            label: 'Recently saved',
            short: 'Saved',
            hint: 'Like “Saved Today” on your iPhone',
            icon: Icons.bolt_rounded,
          ),
          SortOption(
            LibrarySort.oldestAdded,
            label: 'Oldest saved',
            short: 'First saved',
            hint: 'What you saved first, on top',
            icon: Icons.history_rounded,
          ),
        ],
      },
      onPick: (v) {
        state.setSort(library: v);
        _toTop();
      },
    );

    return Stack(
      children: [
        Column(
          children: [
            _toolbar(
              context: context,
              totalCount: flatIds.length,
              sort: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _PeopleButton(on: _peopleOnly, progress: _faceProgress, onTap: _togglePeople),
                  const SizedBox(width: 6),
                  sortMenu,
                ],
              ),
              selectedCount: () => _selectedLocalIds.length,
              onToggleSelectAll: () {
                if (_selectedLocalIds.length == flatIds.length) {
                  _selectedLocalIds.clear();
                } else {
                  _selectedLocalIds.addAll(flatIds);
                }
                _selTick.value++;
              },
              leading: Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                decoration: BoxDecoration(
                  color: t.muted,
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(color: t.border),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.phone_iphone_rounded, size: 14, color: t.mutedForeground),
                    const SizedBox(width: 5),
                    const Text('Phone', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w500)),
                    const SizedBox(width: 6),
                    GestureDetector(
                      onTap: () => setState(() {
                        _previewingLocal = false;
                        _selectMode = false;
                        _selectedLocalIds.clear();
                        _peopleOnly = false; // People re-scans per view
                        _person = null;
                      }),
                      child: Icon(Icons.close_rounded, size: 15, color: t.mutedForeground),
                    ),
                  ],
                ),
              ),
            ),
            if (_peopleOnly) _peopleStrip(),
            Expanded(
              child: _loadingLocal && flatIds.isEmpty
                  ? const Center(child: CircularProgressIndicator())
                  : flatIds.isEmpty
                  ? RefreshIndicator.adaptive(
                      onRefresh: _loadLocalGallery,
                      child: _Empty(
                        icon: _peopleOnly ? Icons.face_outlined : Icons.photo_outlined,
                        text: !_peopleOnly
                            ? 'No photos found in your phone library.'
                            : _scanningFaces
                            ? 'Looking for faces…'
                            : 'No photos with faces found.',
                      ),
                    )
                  : _buildGroupedGrid<String>(
                      context: context,
                      flatItems: flatIds,
                      groups: groups,
                      selectedSet: _selectedLocalIds,
                      onRefresh: _loadLocalGallery,
                      // A 1200 px copy (about 25% of a phone photo), the grid thumbnail until then.
                      previewBuilder: (id) {
                        final width = MediaQuery.sizeOf(context).width * 0.85;
                        final thumb = _thumbs.cached(id);
                        final placeholder = thumb != null
                            ? Image.memory(thumb, width: width, fit: BoxFit.contain)
                            : SizedBox.square(
                                dimension: width,
                                child: _LocalThumb(id: id, loader: _thumbs),
                              );
                        return FutureBuilder<Uint8List>(
                          future: _loadLocalAsset(id, maxSize: 1200),
                          builder: (_, snap) => snap.hasData
                              ? Image.memory(
                                  snap.data!,
                                  width: width,
                                  fit: BoxFit.contain,
                                  gaplessPlayback: true,
                                )
                              : placeholder,
                        );
                      },
                      tileBuilder: (id) => ColoredBox(
                        color: t.muted,
                        child: _LocalThumb(
                          key: ValueKey('$id#${_replaced[id] ?? 0}'),
                          id: id,
                          loader: _thumbs,
                        ),
                      ),
                      onOpenViewer: (flatIdx) => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => _LocalViewerScreen(
                            ids: flatIds,
                            initial: flatIdx,
                            loader: _loadLocalAsset,
                            onReplaced: _forgetLocal,
                          ),
                        ),
                      ),
                    ),
            ),
          ],
        ),
        if (_selectMode)
          Align(
            alignment: Alignment.bottomCenter,
            child: ListenableBuilder(
              listenable: _selTick,
              builder: (context, _) => _selectionBar(
                context: context,
                count: _selectedLocalIds.length,
                onSave: _saveSelectedLocal,
                onShare: () => _saveSelectedLocal(share: true),
              ),
            ),
          ),
      ],
    );
  }
}

/// One grid photo. Registers itself while on screen (for drag hit-testing) and redraws only its
/// selection overlay when [selection] ticks; the photo [child] is never rebuilt by selecting.
class _SelectableTile extends StatefulWidget {
  const _SelectableTile({
    super.key,
    required this.item,
    required this.registry,
    required this.selection,
    required this.isSelected,
    required this.radius,
    required this.selectMode,
    required this.onTap,
    required this.onLongPressStart,
    required this.onLongPressMoveUpdate,
    required this.onLongPressEnd,
    required this.child,
  });

  final Object? item;
  final Map<Object?, BuildContext> registry;
  final Listenable selection;
  final bool Function() isSelected;
  final double radius;
  final bool selectMode;
  final VoidCallback onTap;
  final GestureLongPressStartCallback onLongPressStart;
  final GestureLongPressMoveUpdateCallback onLongPressMoveUpdate;
  final GestureLongPressEndCallback onLongPressEnd;
  final Widget child;

  @override
  State<_SelectableTile> createState() => _SelectableTileState();
}

class _SelectableTileState extends State<_SelectableTile> {
  @override
  void initState() {
    super.initState();
    widget.registry[widget.item] = context;
  }

  @override
  void dispose() {
    if (identical(widget.registry[widget.item], context)) widget.registry.remove(widget.item);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final radius = BorderRadius.circular(widget.radius);
    return GestureDetector(
      onTap: widget.onTap,
      onLongPressStart: widget.onLongPressStart,
      onLongPressMoveUpdate: widget.onLongPressMoveUpdate,
      onLongPressEnd: widget.onLongPressEnd,
      child: Stack(
        fit: StackFit.expand,
        children: [
          // RepaintBoundary: a selection change repaints the overlay, not the photo.
          RepaintBoundary(
            child: ClipRRect(borderRadius: radius, child: widget.child),
          ),
          ListenableBuilder(
            listenable: widget.selection,
            builder: (context, _) {
              final selected = widget.isSelected();
              return Stack(
                fit: StackFit.expand,
                children: [
                  // Drawn over the photo so selecting never resizes it (no relayout, no flicker).
                  if (selected)
                    DecoratedBox(
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.18),
                        border: Border.all(color: scheme.primary, width: 2.5),
                        borderRadius: radius,
                      ),
                    ),
                  if (widget.selectMode)
                    Positioned(
                      top: 6,
                      right: 6,
                      child: Container(
                        width: 22,
                        height: 22,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: selected ? scheme.primary : Colors.black45,
                          border: Border.all(color: Colors.white, width: 1.5),
                        ),
                        child: selected
                            ? const Icon(Icons.check_rounded, size: 14, color: Colors.white)
                            : null,
                      ),
                    ),
                ],
              );
            },
          ),
        ],
      ),
    );
  }
}

class _ZoomStage extends StatefulWidget {
  const _ZoomStage({super.key, required this.child, this.onSwipeUp});
  final Widget child;

  /// Swiping up (when not zoomed) runs this instead of closing — used to open the editor.
  final Future<void> Function()? onSwipeUp;

  @override
  State<_ZoomStage> createState() => _ZoomStageState();
}

class _ZoomStageState extends State<_ZoomStage> with SingleTickerProviderStateMixin {
  final _controller = TransformationController();
  double _scale = 1.0;
  double _dragY = 0; // swipe-to-close offset
  bool _dragging = false;

  @override
  void initState() {
    super.initState();
    _controller.addListener(() {
      final s = _controller.value.getMaxScaleOnAxis();
      if ((s - _scale).abs() > 0.02 && mounted) {
        setState(() => _scale = s);
      }
    });
  }

  @override
  void dispose() {
    _anim.dispose();
    _controller.dispose();
    super.dispose();
  }

  Offset? _tapPos;
  bool _pinched = false; // a second finger joined: this touch is a zoom, not a swipe

  late final AnimationController _anim =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 260))..addListener(
        () => _controller.value = _tween.evaluate(CurveTween(curve: Curves.easeOutCubic).animate(_anim)),
      );
  Matrix4Tween _tween = Matrix4Tween(begin: Matrix4.identity(), end: Matrix4.identity());

  /// Eases to [target], keeping the double-tapped point under the finger.
  void _setScale(double target) {
    final s = target.clamp(1.0, 5.0);
    final p = _tapPos ?? Offset.zero;
    final end = s <= 1
        ? Matrix4.identity()
        : (Matrix4.identity()
            ..translateByDouble(-p.dx * (s - 1), -p.dy * (s - 1), 0, 1)
            ..scaleByDouble(s, s, 1.0, 1.0));
    _tween = Matrix4Tween(begin: _controller.value.clone(), end: end);
    _anim.forward(from: 0);
  }

  void _swipeEnd(double v) {
    final flung = v.abs() > 700;
    final goUp = _dragY < 0 && (_dragY.abs() > 110 || (flung && v < 0));
    final goDown = _dragY > 0 && (_dragY > 110 || (flung && v > 0));
    if (goUp && widget.onSwipeUp != null) {
      HapticFeedback.lightImpact();
      // Leave the photo where the finger let go: it flies from there into the editor
      // (Hero). Once the flight has picked it up, put it back here unseen.
      unawaited(widget.onSwipeUp!());
      Future<void>.delayed(const Duration(milliseconds: 150), () {
        if (!mounted) return;
        setState(() => _dragY = 0); // _dragging is still true: no animation
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) setState(() => _dragging = false);
        });
      });
    } else if (goDown || (goUp && widget.onSwipeUp == null)) {
      HapticFeedback.lightImpact();
      Navigator.of(context).maybePop();
    } else {
      setState(() {
        _dragging = false;
        _dragY = 0; // spring back
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    // One recognizer for everything (the viewer's own): a pinch zooms, one finger pans when zoomed,
    // and at normal size a vertical swipe closes (down) or opens the editor (up). A separate
    // vertical-drag recognizer used to win the touch before the second finger landed, so pinches
    // often failed.
    final shrink = 1 - (_dragY.abs() / 1200).clamp(0.0, 0.25);
    return GestureDetector(
      onDoubleTapDown: (d) => _tapPos = d.localPosition,
      onDoubleTap: () => _setScale(_scale > 1.2 ? 1.0 : 2.5),
      child: AnimatedContainer(
        duration: _dragging ? Duration.zero : const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
        transformAlignment: Alignment.center,
        transform: Matrix4.translationValues(0, _dragY, 0)..scaleByDouble(shrink, shrink, 1.0, 1.0),
        child: InteractiveViewer(
          transformationController: _controller,
          minScale: 1.0,
          maxScale: 5.0,
          onInteractionStart: (d) {
            _anim.stop();
            _pinched = d.pointerCount > 1 || _scale > 1.01;
          },
          onInteractionUpdate: (d) {
            if (d.pointerCount > 1 && !_pinched) {
              _pinched = true;
              setState(() {
                _dragging = false;
                _dragY = 0; // it was the start of a pinch, not a swipe
              });
            }
            if (_pinched) return;
            setState(() {
              _dragging = true;
              _dragY += d.focalPointDelta.dy;
            });
          },
          onInteractionEnd: (d) {
            if (_pinched) return;
            _swipeEnd(d.velocity.pixelsPerSecond.dy);
          },
          child: Center(child: widget.child),
        ),
      ),
    );
  }
}

/// The editor's route: the page fades in while the photo flies into place as a Hero, so going
/// from the viewer to the editor (and back) reads as one continuous move.
Route<T> _editorRoute<T>(Widget page) {
  return PageRouteBuilder<T>(
    transitionDuration: const Duration(milliseconds: 320),
    reverseTransitionDuration: const Duration(milliseconds: 260),
    pageBuilder: (_, _, _) => page,
    transitionsBuilder: (_, anim, _, child) => FadeTransition(
      opacity: CurvedAnimation(parent: anim, curve: Curves.easeOut),
      child: child,
    ),
  );
}

void _showExifSheet(
  BuildContext context, {
  required String title,
  required PhotoExif exif,
  int? sizeBytes,
  String? dateText,
}) {
  showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
    builder: (ctx) {
      final t = ctx.tokens;
      final rows = <(String, String)>[
        if (exif.camera != null) ('Camera', exif.camera!),
        if (exif.lens != null) ('Lens', exif.lens!),
        if (exif.iso != null) ('ISO', '${exif.iso}'),
        if (exif.aperture != null) ('Aperture', 'f/${exif.aperture!.toStringAsFixed(1)}'),
        if (exif.shutter != null) ('Shutter', exif.shutter!),
        if (exif.focalLength != null) ('Focal length', '${exif.focalLength!.round()} mm'),
        if (exif.exposureBias != null)
          (
            'Exposure bias',
            '${exif.exposureBias! >= 0 ? '+' : ''}${exif.exposureBias!.toStringAsFixed(1)} EV',
          ),
        if (exif.width != null && exif.height != null) ('Dimensions', '${exif.width} × ${exif.height}'),
        if (sizeBytes != null) ('File size', formatBytes(sizeBytes)),
        if (dateText != null) ('Captured', dateText),
      ];
      return SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
              const SizedBox(height: 12),
              if (rows.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  child: Text('No EXIF metadata available.', style: TextStyle(color: t.mutedForeground)),
                )
              else
                for (final (k, v) in rows)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    child: Row(
                      children: [
                        Text(k, style: TextStyle(fontSize: 13, color: t.mutedForeground)),
                        const Spacer(),
                        Text(v, style: const TextStyle(fontFamily: 'Geist Mono', fontSize: 13)),
                      ],
                    ),
                  ),
            ],
          ),
        ),
      );
    },
  );
}

Future<DownloadQuality?> _pickDownloadQuality(BuildContext context) {
  final s = AppScope.read(context);
  if (!s.askQuality) {
    return Future.value(s.defaultCompressed ? DownloadQuality.compressed : DownloadQuality.original);
  }
  return showModalBottomSheet<DownloadQuality>(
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
              child: Text('Save to Photos', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600)),
            ),
            ListTile(
              leading: const Icon(Icons.high_quality_outlined),
              title: const Text('Original quality'),
              subtitle: const Text('Full-resolution JPEG'),
              onTap: () => Navigator.of(ctx).pop(DownloadQuality.original),
            ),
            ListTile(
              leading: const Icon(Icons.compress_rounded),
              title: Text('Compressed (${s.compressScale}% size)'),
              subtitle: Text('Smaller file, ${s.compressQuality}% JPEG quality · change in Settings'),
              onTap: () => Navigator.of(ctx).pop(DownloadQuality.compressed),
            ),
          ],
        ),
      ),
    ),
  );
}

class _LocalViewerScreen extends StatefulWidget {
  const _LocalViewerScreen({required this.ids, required this.initial, required this.loader, this.onReplaced});

  final List<String> ids;
  final int initial;
  final Future<Uint8List> Function(String id, {int maxSize}) loader;

  /// Called after the editor replaced a photo's original, so the library drops its cached copies.
  final void Function(String id)? onReplaced;

  @override
  State<_LocalViewerScreen> createState() => _LocalViewerScreenState();
}

class _LocalViewerScreenState extends State<_LocalViewerScreen> {
  late final _pages = PageController(initialPage: widget.initial);
  late int _index = widget.initial;
  final _metaCache = <String, Future<Map<String, dynamic>>>{};
  final _edits = <String, int>{}; // bumped when a photo's original was replaced, to reload it
  bool _saving = false;

  Future<Map<String, dynamic>> _meta(String id) {
    return _metaCache.putIfAbsent(id, () async {
      final res = await _galleryChannel.invokeMapMethod<String, dynamic>('getAssetMeta', {'id': id});
      return res ?? <String, dynamic>{};
    });
  }

  PhotoExif _toExif(Map<String, dynamic> m) => PhotoExif(
    camera: m['camera'] as String?,
    lens: m['lens'] as String?,
    iso: m['iso'] as int?,
    aperture: (m['aperture'] as num?)?.toDouble(),
    shutter: m['shutter'] as String?,
    focalLength: (m['focalLength'] as num?)?.toDouble(),
    width: m['width'] as int?,
    height: m['height'] as int?,
  );

  Future<void> _saveCurrent(String id) async {
    final q = await _pickDownloadQuality(context);
    if (q == null || !mounted) return;
    final state = AppScope.read(context);
    setState(() => _saving = true);
    try {
      if (!await Gal.hasPermission()) await Gal.requestPermission();
      final raw = await widget.loader(id, maxSize: 0);
      final out = await _maybeCompress(raw, q, state);
      await Gal.putImageBytes(out, name: 'FujiConnect_${DateTime.now().millisecondsSinceEpoch}');
      if (mounted) {
        showInfo(
          context,
          'Saved ${q == DownloadQuality.compressed ? 'compressed ' : ''}copy (${formatBytes(out.length)}).',
        );
      }
    } catch (e) {
      if (mounted) showError(context, 'Save failed: $e');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _openEditor(String id) async {
    final nav = Navigator.of(context);
    final preview = await widget.loader(id, maxSize: 1600);
    if (!mounted) return;
    final replaced = await nav.push<bool>(
      _editorRoute(
        EditPhotoScreen(
          previewBytes: preview,
          loadFullBytes: () => widget.loader(id, maxSize: 0),
          fileName: 'FujiConnect_${DateTime.now().millisecondsSinceEpoch}.jpg',
          assetId: id,
          heroTag: 'photo-local-$id',
        ),
      ),
    );
    if (replaced == true && mounted) {
      widget.onReplaced?.call(id); // drop the stale cached copies
      setState(() => _edits[id] = (_edits[id] ?? 0) + 1); // and reload this page
    }
  }

  Future<void> _shareCurrent(String id) async {
    setState(() => _saving = true);
    try {
      final raw = await widget.loader(id, maxSize: 0);
      final name = (await _meta(id))['name'] as String?;
      if (mounted) await sharePhotoFiles(context, [(_jpegName(name, 'FujiConnect'), raw)]);
    } catch (e) {
      if (mounted) showError(context, 'Share failed: $e');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final id = widget.ids[_index];
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: FutureBuilder<Map<String, dynamic>>(
          future: _meta(id),
          builder: (_, snap) {
            final name = snap.data?['name'] as String?;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(name ?? 'Photo', style: const TextStyle(color: Colors.white, fontSize: 15)),
                Text(
                  '${_index + 1} / ${widget.ids.length}',
                  style: const TextStyle(color: Colors.white60, fontSize: 12),
                ),
              ],
            );
          },
        ),
        actions: [
          FutureBuilder<Map<String, dynamic>>(
            future: _meta(id),
            builder: (_, snap) => IconButton(
              tooltip: 'EXIF info',
              onPressed: snap.data == null
                  ? null
                  : () => _showExifSheet(
                      context,
                      title: (snap.data!['name'] as String?) ?? 'Photo details',
                      exif: _toExif(snap.data!),
                      sizeBytes: snap.data!['size'] as int?,
                    ),
              icon: const Icon(Icons.info_outline_rounded),
            ),
          ),
          IconButton(
            tooltip: 'Edit & presets',
            onPressed: () => _openEditor(id),
            icon: const Icon(Icons.tune_rounded),
          ),
          if (_saving)
            const Padding(
              padding: EdgeInsets.all(14),
              child: SizedBox.square(
                dimension: 20,
                child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
              ),
            )
          else ...[
            IconButton(
              tooltip: 'Share',
              onPressed: () => _shareCurrent(id),
              icon: Icon(Icons.adaptive.share),
            ),
            IconButton(
              tooltip: 'Save to Photos',
              onPressed: () => _saveCurrent(id),
              icon: const Icon(Icons.download_rounded),
            ),
          ],
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: PageView.builder(
              controller: _pages,
              itemCount: widget.ids.length,
              onPageChanged: (i) => setState(() => _index = i),
              itemBuilder: (_, i) => _ZoomStage(
                key: ValueKey('${widget.ids[i]}#${_edits[widget.ids[i]] ?? 0}'),
                onSwipeUp: () => _openEditor(widget.ids[i]),
                child: FutureBuilder<Uint8List>(
                  future: widget.loader(widget.ids[i], maxSize: 1600),
                  builder: (_, snap) {
                    if (!snap.hasData) return const CircularProgressIndicator(color: Colors.white54);
                    return Hero(
                      tag: 'photo-local-${widget.ids[i]}',
                      child: Image.memory(snap.data!, fit: BoxFit.contain),
                    );
                  },
                ),
              ),
            ),
          ),
          FutureBuilder<Map<String, dynamic>>(
            future: _meta(id),
            builder: (_, snap) {
              final m = snap.data;
              if (m == null) return const SizedBox(height: 36);
              final exif = _toExif(m);
              final sz = m['size'] as int?;
              final text = [
                if (exif.exposureSummary.isNotEmpty) exif.exposureSummary,
                if (sz != null) formatBytes(sz),
              ].join(' · ');
              return Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                child: Text(
                  text.isEmpty ? 'Tap i for details' : text,
                  style: const TextStyle(fontFamily: 'Geist Mono', fontSize: 12, color: Colors.white70),
                ),
              );
            },
          ),
          _ThumbStrip(
            count: widget.ids.length,
            index: _index,
            onTap: _pages.jumpToPage,
            thumb: (i) => FutureBuilder<Uint8List>(
              future: widget.loader(widget.ids[i]), // the grid's cached thumbnail
              builder: (_, snap) => snap.hasData
                  ? Image.memory(snap.data!, fit: BoxFit.cover, gaplessPlayback: true)
                  : const ColoredBox(color: Colors.white10),
            ),
          ),
        ],
      ),
    );
  }
}

/// Drive photos, same viewer as the library's: swipe up to edit, down to close, EXIF, share, save.
/// Saving only downloads to the phone; nothing is written back to Drive.
class _DriveViewerScreen extends StatefulWidget {
  const _DriveViewerScreen({required this.client, required this.images, required this.initial});
  final DriveClient client;
  final List<DriveImage> images;
  final int initial;

  @override
  State<_DriveViewerScreen> createState() => _DriveViewerScreenState();
}

class _DriveViewerScreenState extends State<_DriveViewerScreen> {
  late final _pages = PageController(initialPage: widget.initial);
  late int _index = widget.initial;
  final _previews = <String, Future<Uint8List>>{};
  bool _saving = false;

  Future<Uint8List> _preview(DriveImage img) =>
      _previews.putIfAbsent(img.id, () => widget.client.preview(img));

  Future<void> _busy(String what, Future<void> Function() work) async {
    setState(() => _saving = true);
    try {
      await work();
    } catch (e) {
      if (mounted) showError(context, '$what failed: $e');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _save(DriveImage img) async {
    final q = await _pickDownloadQuality(context);
    if (q == null || !mounted) return;
    final state = AppScope.read(context);
    await _busy('Save', () async {
      if (!await Gal.hasPermission()) await Gal.requestPermission();
      final out = await _maybeCompress(await widget.client.download(img.id), q, state);
      // The Drive file's own name, so the library match (OwnedPhotos) also finds it later.
      await Gal.putImageBytes(out, name: img.name.replaceAll(RegExp(r'\.[^.]+$'), ''));
      unawaited(OwnedPhotos.instance.markSaved(OwnedPhotos.driveKey(img.id)));
      if (mounted) {
        showInfo(
          context,
          'Saved ${q == DownloadQuality.compressed ? 'compressed ' : ''}copy (${formatBytes(out.length)}).',
        );
      }
    });
  }

  Future<void> _share(DriveImage img) => _busy('Share', () async {
    final raw = await widget.client.download(img.id);
    if (mounted) await sharePhotoFiles(context, [(_jpegName(img.name, 'FujiConnect'), raw)]);
  });

  Future<void> _openEditor(DriveImage img) async {
    final nav = Navigator.of(context);
    final preview = await _preview(img);
    if (!mounted) return;
    await nav.push<bool>(
      _editorRoute(
        EditPhotoScreen(
          previewBytes: preview,
          loadFullBytes: () => widget.client.download(img.id),
          fileName: _jpegName(img.name, 'FujiConnect'),
          heroTag: 'photo-drive-${img.id}',
        ),
      ),
    );
  }

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final img = widget.images[_index];
    final summary = [
      if (img.exif.exposureSummary.isNotEmpty) img.exif.exposureSummary,
      if (img.size != null) formatBytes(img.size!),
    ].join(' · ');
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(img.name, style: const TextStyle(color: Colors.white, fontSize: 15)),
            Text(
              '${_index + 1} / ${widget.images.length}',
              style: const TextStyle(color: Colors.white60, fontSize: 12),
            ),
          ],
        ),
        actions: [
          IconButton(
            tooltip: 'EXIF info',
            onPressed: () => _showExifSheet(context, title: img.name, exif: img.exif, sizeBytes: img.size),
            icon: const Icon(Icons.info_outline_rounded),
          ),
          IconButton(
            tooltip: 'Edit & presets',
            onPressed: () => _openEditor(img),
            icon: const Icon(Icons.tune_rounded),
          ),
          if (_saving)
            const Padding(
              padding: EdgeInsets.all(14),
              child: SizedBox.square(
                dimension: 20,
                child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
              ),
            )
          else ...[
            IconButton(tooltip: 'Share', onPressed: () => _share(img), icon: Icon(Icons.adaptive.share)),
            IconButton(
              tooltip: 'Save to Photos',
              onPressed: () => _save(img),
              icon: const Icon(Icons.download_rounded),
            ),
          ],
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: PageView.builder(
              controller: _pages,
              itemCount: widget.images.length,
              onPageChanged: (i) => setState(() => _index = i),
              itemBuilder: (_, i) {
                final im = widget.images[i];
                return _ZoomStage(
                  key: ValueKey(im.id),
                  onSwipeUp: () => _openEditor(im),
                  child: FutureBuilder<Uint8List>(
                    future: _preview(im),
                    builder: (_, snap) {
                      if (snap.hasError) {
                        return const Icon(Icons.broken_image_outlined, color: Colors.white54, size: 40);
                      }
                      if (!snap.hasData) return const CircularProgressIndicator(color: Colors.white54);
                      return Hero(
                        tag: 'photo-drive-${im.id}',
                        child: Image.memory(snap.data!, fit: BoxFit.contain),
                      );
                    },
                  ),
                );
              },
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: Text(
              summary.isEmpty ? 'Tap i for details' : summary,
              style: const TextStyle(fontFamily: 'Geist Mono', fontSize: 12, color: Colors.white70),
            ),
          ),
          _ThumbStrip(
            count: widget.images.length,
            index: _index,
            onTap: _pages.jumpToPage,
            thumb: (i) {
              final url = widget.images[i].thumbUrl(200);
              return url == null
                  ? const ColoredBox(color: Colors.white10)
                  : Image.network(url, fit: BoxFit.cover, cacheWidth: 200, gaplessPlayback: true);
            },
          ),
        ],
      ),
    );
  }
}

/// Filmstrip under a full-screen viewer: the current photo is outlined and kept centred.
class _ThumbStrip extends StatefulWidget {
  const _ThumbStrip({required this.count, required this.index, required this.onTap, required this.thumb});
  final int count;
  final int index;
  final ValueChanged<int> onTap;
  final Widget Function(int i) thumb;

  @override
  State<_ThumbStrip> createState() => _ThumbStripState();
}

class _ThumbStripState extends State<_ThumbStrip> {
  static const _item = 56.0;
  late final _scroll = ScrollController(initialScrollOffset: _offset(widget.index));

  double _offset(int i) => (i * _item - 150).clamp(0, double.infinity);

  @override
  void didUpdateWidget(_ThumbStrip old) {
    super.didUpdateWidget(old);
    if (old.index != widget.index && _scroll.hasClients) {
      _scroll.animateTo(
        _offset(widget.index).clamp(0, _scroll.position.maxScrollExtent),
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOut,
      );
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    return SafeArea(
      top: false,
      child: SizedBox(
        height: 64,
        child: ListView.builder(
          controller: _scroll,
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          itemExtent: _item,
          itemCount: widget.count,
          itemBuilder: (_, i) => GestureDetector(
            onTap: () => widget.onTap(i),
            child: Container(
              margin: const EdgeInsets.symmetric(horizontal: 3),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(6),
                border: Border.all(color: i == widget.index ? accent : Colors.transparent, width: 2),
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: Opacity(opacity: i == widget.index ? 1 : 0.6, child: widget.thumb(i)),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Round face button in the toolbar: People on/off, with the scan's progress as a ring.
/// Fades the right edge of a horizontal list while it can still scroll right (a "there's more" hint).
class _FadeRightWhenScrollable extends StatefulWidget {
  const _FadeRightWhenScrollable({required this.child});
  final Widget child;

  @override
  State<_FadeRightWhenScrollable> createState() => _FadeRightWhenScrollableState();
}

class _FadeRightWhenScrollableState extends State<_FadeRightWhenScrollable> {
  bool _more = false;

  bool _onMetrics(ScrollMetrics m) {
    final more = m.extentAfter > 1;
    if (more != _more) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() => _more = more);
      });
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    // Always the same tree (only the gradient changes), so the list keeps its scroll position.
    return ShaderMask(
      blendMode: BlendMode.dstIn,
      shaderCallback: (r) => LinearGradient(
        colors: [Colors.black, Colors.black, _more ? Colors.transparent : Colors.black],
        stops: const [0, 0.82, 1],
      ).createShader(r),
      child: NotificationListener<ScrollMetricsNotification>(
        onNotification: (n) => _onMetrics(n.metrics),
        child: NotificationListener<ScrollNotification>(
          onNotification: (n) => _onMetrics(n.metrics),
          child: widget.child,
        ),
      ),
    );
  }
}

class _PeopleButton extends StatelessWidget {
  const _PeopleButton({required this.on, required this.progress, required this.onTap});
  final bool on;
  final double? progress; // 0..1 while scanning
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final scheme = Theme.of(context).colorScheme;
    return Semantics(
      button: true,
      toggled: on,
      label: 'People',
      child: GestureDetector(
        onTap: onTap,
        child: SizedBox.square(
          dimension: 32,
          child: Stack(
            alignment: Alignment.center,
            children: [
              Container(
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: on ? scheme.primary : t.muted,
                  border: Border.all(color: on ? scheme.primary : t.border),
                ),
                child: Center(
                  child: Icon(Icons.face_rounded, size: 17, color: on ? scheme.onPrimary : t.mutedForeground),
                ),
              ),
              if (progress != null)
                Positioned.fill(
                  child: CircularProgressIndicator(
                    value: progress,
                    strokeWidth: 2,
                    color: on ? scheme.onPrimary : scheme.primary,
                    backgroundColor: Colors.transparent,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// One round avatar in the people row.
/// "Downloaded" on a camera or Drive thumbnail: this photo is already in the phone's library.
class _OwnedBadge extends StatelessWidget {
  const _OwnedBadge();

  @override
  Widget build(BuildContext context) => Align(
    alignment: Alignment.bottomLeft,
    child: Container(
      margin: const EdgeInsets.all(4),
      padding: const EdgeInsets.fromLTRB(4, 2, 6, 2),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(99),
      ),
      child: const Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.check_circle_rounded, size: 11, color: Colors.white),
          SizedBox(width: 3),
          Text(
            'Downloaded',
            style: TextStyle(fontSize: 9.5, fontWeight: FontWeight.w600, color: Colors.white),
          ),
        ],
      ),
    ),
  );
}

class _PersonAvatar extends StatelessWidget {
  const _PersonAvatar({
    required this.label,
    required this.count,
    required this.selected,
    required this.onTap,
    this.onLongPress,
    this.cover,
  });
  final String label;
  final int count;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final Uint8List? cover; // null: the "All" bubble

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final scheme = Theme.of(context).colorScheme;
    return GestureDetector(
      onTap: onTap,
      onLongPress: onLongPress,
      child: SizedBox(
        width: 64,
        child: Column(
          children: [
            Container(
              width: 50,
              height: 50,
              padding: const EdgeInsets.all(2),
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                border: Border.all(color: selected ? scheme.primary : Colors.transparent, width: 2),
              ),
              child: ClipOval(
                child: cover == null
                    ? ColoredBox(
                        color: t.muted,
                        child: Icon(Icons.groups_rounded, size: 22, color: t.mutedForeground),
                      )
                    : Image.memory(cover!, fit: BoxFit.cover, gaplessPlayback: true),
              ),
            ),
            const SizedBox(height: 3),
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                color: selected ? scheme.primary : null,
              ),
            ),
            Text('$count', style: TextStyle(fontSize: 10.5, color: t.mutedForeground)),
          ],
        ),
      ),
    );
  }
}

class _Empty extends StatelessWidget {
  const _Empty({required this.icon, required this.text, this.action});
  final IconData icon;
  final String text;
  final Widget? action;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) => SingleChildScrollView(
      physics: const AlwaysScrollableScrollPhysics(),
      child: ConstrainedBox(
        constraints: BoxConstraints(minHeight: constraints.maxHeight),
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(32),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 36, color: context.tokens.mutedForeground),
                const SizedBox(height: 12),
                Muted(text, align: TextAlign.center),
                if (action != null) ...[const SizedBox(height: 16), action!],
              ],
            ),
          ),
        ),
      ),
    ),
  );
}

/// The camera's 160×120 thumbnail, rendered top-to-bottom (newest first), then rotated upright as
/// soon as visible thumbnails finish loading. Skips off-screen tiles automatically.
class ThumbImage extends StatefulWidget {
  const ThumbImage({
    super.key,
    required this.handle,
    this.order = 0,
    this.fit = BoxFit.cover,
    this.onDateLoaded,
  });
  final int handle;
  final int order;
  final BoxFit fit;
  final ValueChanged<DateTime?>? onDateLoaded;

  @override
  State<ThumbImage> createState() => _ThumbImageState();
}

class _ThumbImageState extends State<ThumbImage> {
  late AppState _state;
  late Future<Thumb> _future;

  @override
  void initState() {
    super.initState();
    _state = AppScope.read(context);
    _start(widget.handle);
  }

  @override
  void didUpdateWidget(ThumbImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.handle != widget.handle) {
      _state.releaseThumb(oldWidget.handle);
      _start(widget.handle);
    } else if (oldWidget.order != widget.order) {
      _state.retainThumb(widget.handle, order: widget.order);
      _state.releaseThumb(widget.handle); // keep refcount unchanged while updating order
    }
  }

  void _start(int handle) {
    _state.retainThumb(handle, order: widget.order);
    _future = _state.thumb(handle, order: widget.order).then((t) {
      if (mounted && t.date != null) widget.onDateLoaded?.call(t.date);
      return t;
    });
    _ensureOrientation(handle); // queued with the thumbnail, so the tile appears already upright
  }

  void _ensureOrientation(int handle) {
    // Paused gallery (remote mode) cancels at once: asking again would loop rebuilds.
    if (_state.resolvedTurns(handle) != null || _state.wifi.galleryPaused) return;
    _state
        .turns(
          handle,
          priority: false,
          order: widget.order,
          shouldRun: () => mounted && _state.isThumbActive(handle),
        )
        .then((_) {
          if (mounted) setState(() {});
        })
        .catchError((Object e) {
          if (mounted && e is! CancelledPtpJob) setState(() {});
        });
  }

  @override
  void dispose() {
    _state.releaseThumb(widget.handle);
    super.dispose();
  }

  Widget _renderThumb(Thumb t) {
    // Hold the tile until its orientation is known, so a portrait never shows sideways first.
    if (!_state.turnsSettled(widget.handle)) return const SizedBox.expand();
    final q = uprightTurns(t.bytes, _state.resolvedTurns(widget.handle) ?? t.turns);
    return SizedBox.expand(
      child: FittedBox(
        fit: widget.fit,
        clipBehavior: Clip.hardEdge,
        child: RotatedBox(
          quarterTurns: q,
          child: Image.memory(t.bytes, gaplessPlayback: true, filterQuality: FilterQuality.low),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cached = _state.cachedThumb(widget.handle);
    if (cached != null) {
      if (cached.date != null) widget.onDateLoaded?.call(cached.date);
      _ensureOrientation(widget.handle);
      return ColoredBox(color: context.tokens.muted, child: _renderThumb(cached));
    }
    return ColoredBox(
      color: context.tokens.muted,
      child: FutureBuilder<Thumb>(
        future: _future,
        builder: (context, snap) {
          final t = snap.data;
          if (t != null) return _renderThumb(t);
          if (snap.hasError && snap.error is! CancelledPtpJob) {
            return Icon(Icons.broken_image_outlined, color: context.tokens.mutedForeground);
          }
          // Cancelled while remote mode held the camera: load again once the gallery is back.
          if (snap.error is CancelledPtpJob && !_state.wifi.galleryPaused) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (!mounted) return;
              setState(() {
                _state.releaseThumb(widget.handle); // _start retains it again
                _start(widget.handle);
              });
            });
          }
          return const SizedBox.expand();
        },
      ),
    );
  }
}

class ViewerScreen extends StatefulWidget {
  const ViewerScreen({super.key, required this.handles, required this.initial});
  final List<int> handles;
  final int initial;

  @override
  State<ViewerScreen> createState() => _ViewerScreenState();
}

class _ViewerScreenState extends State<ViewerScreen> {
  late final _pages = PageController(initialPage: widget.initial);
  late int _index = widget.initial;
  final _previews = <int, Future<Uint8List>>{};
  final _exifs = <int, Future<PhotoExif>>{};
  double? _saving;

  Future<Uint8List> _preview(int handle) {
    final state = AppScope.read(context);
    // Decoded before the page swaps the thumbnail for it: a fresh Image.memory paints nothing until
    // it has decoded, which flashed an empty frame when a photo opened. Same bytes object, so
    // Image.memory finds it in the image cache.
    final f =
        _previews.remove(handle) ??
        state.wifi.getResized(handle).then((b) async {
          if (b.isNotEmpty && mounted) await precacheImage(MemoryImage(b), context).catchError((_) {});
          return b;
        });
    _previews[handle] = f;
    f.catchError((_) {
      _previews.remove(handle);
      return Uint8List(0);
    });
    while (_previews.length > 8) {
      _previews.remove(_previews.keys.first);
    }
    return f;
  }

  Future<PhotoExif> _exif(int handle) {
    final state = AppScope.read(context);
    return _exifs.putIfAbsent(handle, () => state.wifi.getExif(handle).catchError((_) => const PhotoExif()));
  }

  void _go(int i) => setState(() => _index = i);

  Future<void> _save(FujiWifiPhoto info) async {
    final q = await _pickDownloadQuality(context);
    if (q == null || !mounted) return;
    final state = AppScope.read(context);
    setState(() => _saving = 0);
    try {
      if (!await Gal.hasPermission()) await Gal.requestPermission();
      final raw = await state.wifi.getPhoto(
        info.handle,
        progress: (read, size) => mounted ? setState(() => _saving = read / size) : null,
      );
      final out = await _maybeCompress(raw, q, state);
      await Gal.putImageBytes(out, name: info.name.replaceAll(RegExp(r'\.[^.]+$'), ''));
      unawaited(OwnedPhotos.instance.markSaved(OwnedPhotos.cameraKey(info.name, info.captureDate)));
      if (mounted) {
        showInfo(context, '${info.name} saved (${formatBytes(out.length)}).');
      }
    } catch (e) {
      if (mounted) showError(context, 'Save failed: $e');
    } finally {
      if (mounted) setState(() => _saving = null);
    }
  }

  Future<void> _openEditor(int handle) async {
    final state = AppScope.read(context);
    final info = await state.wifi.photoInfo(handle);
    if (!mounted) return;
    if (!info.isJpeg) {
      showInfo(context, 'Only JPEG photos can be edited.');
      return;
    }
    final preview = await _preview(handle);
    final turns = await state.turns(handle);
    if (!mounted || preview.isEmpty) return;
    await Navigator.of(context).push(
      _editorRoute(
        EditPhotoScreen(
          previewBytes: preview,
          loadFullBytes: () => state.wifi.getPhoto(info.handle),
          fileName: info.name,
          quarterTurns: uprightTurns(preview, turns),
          heroTag: 'photo-wifi-$handle',
        ),
      ),
    );
  }

  /// Shares the original file (JPEG or RAF) straight from the camera.
  Future<void> _share(FujiWifiPhoto info) async {
    final state = AppScope.read(context);
    setState(() => _saving = 0);
    try {
      final raw = await state.wifi.getPhoto(
        info.handle,
        progress: (read, size) => mounted ? setState(() => _saving = read / size) : null,
      );
      if (mounted) await sharePhotoFiles(context, [(info.name, raw)]);
    } catch (e) {
      if (mounted) showError(context, 'Share failed: $e');
    } finally {
      if (mounted) setState(() => _saving = null);
    }
  }

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final handle = widget.handles[_index];
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: FutureBuilder(
          future: state.wifi.photoInfo(handle),
          builder: (context, snap) => Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(snap.data?.name ?? '', style: const TextStyle(color: Colors.white, fontSize: 16)),
              Text(
                '${_index + 1} of ${widget.handles.length}'
                '${snap.data?.captureDate != null ? ' · ${_date(snap.data!.captureDate!)}' : ''}',
                style: const TextStyle(color: Colors.white60, fontSize: 12),
              ),
            ],
          ),
        ),
        actions: [
          FutureBuilder(
            future: Future.wait<dynamic>([state.wifi.photoInfo(handle), _exif(handle)]),
            builder: (context, snap) {
              final info = snap.data?[0] as FujiWifiPhoto?;
              final exif = snap.data?[1] as PhotoExif?;
              return IconButton(
                tooltip: 'EXIF info',
                onPressed: info == null
                    ? null
                    : () => _showExifSheet(
                        context,
                        title: info.name,
                        exif: exif ?? const PhotoExif(),
                        sizeBytes: info.size,
                        dateText: info.captureDate != null ? _date(info.captureDate!) : null,
                      ),
                icon: const Icon(Icons.info_outline_rounded),
                color: Colors.white,
              );
            },
          ),
          FutureBuilder(
            future: Future.wait<dynamic>([
              state.wifi.photoInfo(handle),
              _preview(handle),
              state.turns(handle),
            ]),
            builder: (_, snap) {
              final info = snap.data?[0] as FujiWifiPhoto?;
              final preview = snap.data?[1] as Uint8List?;
              final turns = (snap.data?[2] as int?) ?? 0;
              return IconButton(
                tooltip: info != null && !info.isJpeg ? 'Only JPEG photos can be edited' : 'Edit & presets',
                onPressed: info != null && info.isJpeg && preview != null && preview.isNotEmpty
                    ? () => Navigator.of(context).push(
                        _editorRoute(
                          EditPhotoScreen(
                            previewBytes: preview,
                            loadFullBytes: () => state.wifi.getPhoto(info.handle),
                            fileName: info.name,
                            quarterTurns: uprightTurns(preview, turns),
                            heroTag: 'photo-wifi-$handle',
                          ),
                        ),
                      )
                    : null,
                icon: const Icon(Icons.tune_rounded),
                color: Colors.white,
                disabledColor: Colors.white30,
              );
            },
          ),
          FutureBuilder(
            future: state.wifi.photoInfo(handle),
            builder: (context, snap) {
              final info = snap.data;
              if (_saving != null) {
                return Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  child: Center(
                    child: Text(
                      _saving! >= 1 ? 'Saving…' : '${(_saving! * 100).floor()}%',
                      style: const TextStyle(
                        fontFamily: 'Geist Mono',
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: Colors.white,
                      ),
                    ),
                  ),
                );
              }
              return Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    tooltip: 'Share',
                    onPressed: info == null ? null : () => _share(info),
                    icon: Icon(Icons.adaptive.share),
                    color: Colors.white,
                    disabledColor: Colors.white30,
                  ),
                  IconButton(
                    tooltip: info == null
                        ? 'Loading…'
                        : info.isJpeg
                        ? 'Save to Photos'
                        : 'Only JPEG files can be saved to Photos',
                    onPressed: info != null && info.isJpeg ? () => _save(info) : null,
                    icon: const Icon(Icons.download_rounded),
                    color: Colors.white,
                    disabledColor: Colors.white30,
                  ),
                ],
              );
            },
          ),
        ],
      ),
      body: Column(
        children: [
          if (_saving != null)
            LinearProgressIndicator(
              value: _saving,
              minHeight: 3,
              backgroundColor: Colors.white12,
              color: Theme.of(context).colorScheme.primary,
            ),
          Expanded(
            child: PageView.builder(
              controller: _pages,
              itemCount: widget.handles.length,
              onPageChanged: _go,
              itemBuilder: (context, i) => _Page(
                handle: widget.handles[i],
                preview: _preview(widget.handles[i]),
                onSwipeUp: () => _openEditor(widget.handles[i]),
              ),
            ),
          ),
          FutureBuilder(
            future: Future.wait<dynamic>([state.wifi.photoInfo(handle), _exif(handle)]),
            builder: (_, snap) {
              final info = snap.data?[0] as FujiWifiPhoto?;
              final exif = snap.data?[1] as PhotoExif?;
              final parts = [
                if (exif != null && exif.exposureSummary.isNotEmpty) exif.exposureSummary,
                if (info != null) formatBytes(info.size),
              ];
              if (parts.isEmpty) return const SizedBox.shrink();
              return Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Text(
                  parts.join(' · '),
                  style: const TextStyle(fontFamily: 'Geist Mono', fontSize: 11.5, color: Colors.white70),
                ),
              );
            },
          ),
          _ThumbStrip(
            count: widget.handles.length,
            index: _index,
            onTap: _pages.jumpToPage,
            thumb: (i) => ThumbImage(handle: widget.handles[i], key: ValueKey(widget.handles[i])),
          ),
        ],
      ),
    );
  }

  static String _date(DateTime d) =>
      '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')} '
      '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
}

class _Page extends StatelessWidget {
  const _Page({required this.handle, required this.preview, this.onSwipeUp});
  final int handle;
  final Future<Uint8List> preview;
  final Future<void> Function()? onSwipeUp;

  @override
  Widget build(BuildContext context) {
    final state = AppScope.read(context);
    return FutureBuilder(
      future: Future.wait([preview, state.turns(handle)]),
      builder: (context, snap) {
        if (snap.hasError) {
          return Center(child: Muted('Could not load this photo: ${snap.error}', align: TextAlign.center));
        }
        final data = snap.data;
        if (data == null || (data[0] as Uint8List).isEmpty) {
          return Stack(
            alignment: Alignment.center,
            children: [
              ThumbImage(handle: handle, fit: BoxFit.contain),
              const CircularProgressIndicator(color: Colors.white),
            ],
          );
        }
        return _ZoomStage(
          onSwipeUp: onSwipeUp,
          child: Hero(
            tag: 'photo-wifi-$handle',
            child: RotatedBox(
              quarterTurns: uprightTurns(data[0] as Uint8List, data[1] as int),
              child: Image.memory(data[0] as Uint8List, gaplessPlayback: true),
            ),
          ),
        );
      },
    );
  }
}
