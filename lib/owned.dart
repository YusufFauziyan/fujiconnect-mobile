import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Camera and Drive photos already on this phone ("Owned"): the ones this app saved to Photos
/// (remembered by key, compressed copies included), and the ones found in the photo library with
/// the same capture second and file name (e.g. downloaded from Drive in a browser).
///
/// ponytail: a photo deleted from Photos later still shows as owned when this app saved it; check
/// the library each time instead of remembering if that matters.
class OwnedPhotos extends ChangeNotifier {
  OwnedPhotos._();
  static final instance = OwnedPhotos._();

  static const _channel = MethodChannel('dev.fujiconnect/gallery');
  static const _prefsKey = 'owned.saved';

  final _saved = <String>{};
  final _inLibrary = <String>{};
  final _checked = <String>{};
  final _queue = <String, (int, String)>{};
  Timer? _debounce;
  Future<void>? _loading;

  static String driveKey(String id) => 'd:$id';
  static String cameraKey(String name, DateTime? taken) =>
      'c:$name@${taken == null ? '' : taken.millisecondsSinceEpoch ~/ 1000}';

  bool has(String key) => _saved.contains(key) || _inLibrary.contains(key);

  Future<void> _load() => _loading ??= () async {
    final prefs = await SharedPreferences.getInstance();
    _saved.addAll(prefs.getStringList(_prefsKey) ?? const []);
    notifyListeners();
  }();

  /// This app just saved the photo with [key] to Photos.
  Future<void> markSaved(String key) async {
    await _load();
    if (!_saved.add(key)) return;
    await (await SharedPreferences.getInstance()).setStringList(_prefsKey, _saved.toList());
    notifyListeners();
  }

  /// Looks the photo up in the library (once per key; batched). Needs its capture time.
  void check(String key, DateTime? taken, String name) {
    unawaited(_load());
    if (taken == null || !_checked.add(key)) return;
    _queue[key] = (taken.millisecondsSinceEpoch ~/ 1000, name);
    _debounce ??= Timer(const Duration(milliseconds: 400), _flush);
  }

  Future<void> _flush() async {
    _debounce = null;
    final batch = Map.of(_queue);
    _queue.clear();
    try {
      final found =
          await _channel.invokeListMethod<String>('ownedInLibrary', {
            'items': [
              for (final MapEntry(:key, value: (t, name)) in batch.entries) [key, t, name],
            ],
          }) ??
          const [];
      if (found.isEmpty) return;
      _inLibrary.addAll(found);
      notifyListeners();
    } catch (_) {
      // No library access (or not iOS): only the photos this app saved count.
    }
  }
}
