import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wifi_iot/wifi_iot.dart';

import 'protocol/ble_fuji.dart';
import 'protocol/ptpip.dart';

class LogEntry {
  LogEntry(this.level, this.scope, this.message) : time = DateTime.now();
  final DateTime time;
  final String level;
  final String scope;
  final String message;
}

/// A thumbnail, the quarter turns known so far, and capture date from ObjectInfo.
typedef Thumb = ({Uint8List bytes, int turns, DateTime? date});

/// Everything the screens share: the Bluetooth link, the Wi-Fi photo session and the log.
/// Nothing here is written to disk except the Bluetooth identity, the last camera's id and the
/// user's settings; the camera's Wi-Fi password only lives for the duration of the join call.
/// Phone library order: by date taken or by date added to the library.
enum LibrarySort { newest, oldest, recentlyAdded, oldestAdded }

/// Camera card order: newest first, or the card's own order (as shot).
enum CameraSort { newest, cameraOrder }

/// What to try when Bluetooth pairing keeps failing (an old pairing on either side blocks it).
const bleForgetHint =
    'If it keeps failing: on the iPhone open Settings → Bluetooth, tap ⓘ next to the camera and choose '
    '“Forget This Device”. On the camera, delete the phone from its Bluetooth pairing list too, then pair '
    'again here.';

class AppState extends ChangeNotifier {
  AppState(this._prefs) {
    identity = _prefs.getString(_idKey) ?? _newIdentity();
    lastCameraId = _prefs.getString(_lastKey);
    dark = _prefs.getBool(_darkKey) ?? false;
    compressScale = _prefs.getInt(_scaleKey) ?? defaultScale;
    compressQuality = _prefs.getInt(_qualityKey) ?? defaultQuality;
    defaultCompressed = _prefs.getBool(_defCompressedKey) ?? true;
    askQuality = _prefs.getBool(_askQualityKey) ?? true;
    librarySort = LibrarySort.values.asNameMap()[_prefs.getString(_librarySortKey)] ?? LibrarySort.newest;
    cameraSort = CameraSort.values.asNameMap()[_prefs.getString(_cameraSortKey)] ?? CameraSort.newest;
    try {
      final raw = jsonDecode(_prefs.getString(_presetsKey) ?? '{}') as Map<String, dynamic>;
      userPresets = {for (final e in raw.entries) e.key: e.value as Map<String, dynamic>};
    } catch (_) {
      userPresets = {}; // unreadable: start empty rather than fail to launch
    }
    wifi = FujiPtpIpClient(
      log: (m) => _add('debug', 'wifi', m, notify: false),
      note: (m) {
        if (!_quietWifi) _add('info', 'wifi', m, notify: false);
      },
      onClosed: (why) {
        // The camera dropped the link: show it as disconnected instead of failing every action.
        _resetPhotoCaches();
        _add(
          'warn',
          'wifi',
          '$why${ble == null ? ' (Bluetooth is off too: the camera ends Wi-Fi without it)' : ''}',
        );
        _autoReconnect();
      },
    );
    // Fuji Bridge (DEVELOPMENT.md "Kept session"): an idle session gets one event poll every 15 s,
    // so it stays alive and a dead one is noticed (and reopened) before the next tap.
    _keepAlive = Timer.periodic(const Duration(seconds: 15), (_) {
      if (wifi.connected && !wifiBusy && !remoteSwitching) {
        unawaited(wifi.ping().then((_) {}, onError: (_) {}));
      }
    });
    unawaited(_warmPermissions());
  }

  /// Requests Bluetooth & Local Network OS permissions right on startup rather than interrupting
  /// the camera Wi-Fi handshake later.
  Future<void> _warmPermissions() async {
    try {
      await FlutterBluePlus.adapterState.first.timeout(const Duration(seconds: 2));
    } catch (_) {}
    if (Platform.isIOS || Platform.isMacOS) {
      try {
        final udp = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
        udp.send(const [0], InternetAddress('224.0.0.251'), 5353);
        udp.close();
      } catch (_) {}
      try {
        final sock = await Socket.connect(fujiPtpIp, fujiCmdPort, timeout: const Duration(milliseconds: 200));
        sock.destroy();
      } catch (_) {}
    }
  }

  static const _idKey = 'ble-identity';
  static const _lastKey = 'last-camera';
  static const _darkKey = 'dark-mode';
  static const _scaleKey = 'compress-scale-percent'; // new key: the old one stored pixels
  static const _qualityKey = 'compress-quality';
  static const _defCompressedKey = 'default-compressed-v2'; // v2: default changed to compressed
  static const _askQualityKey = 'ask-quality';
  static const _presetsKey = 'edit-presets';
  static const _librarySortKey = 'library-sort';
  static const _cameraSortKey = 'camera-sort';
  static const defaultScale = 25;
  static const defaultQuality = 80;
  final SharedPreferences _prefs;

  /// The name the camera shows for this phone; also the Wi-Fi client name (they must match).
  late final String identity;
  String? lastCameraId;
  late bool dark;

  /// Compressed copies: width and height as a percent of the original, and JPEG quality in percent.
  late int compressScale;
  late int compressQuality;

  /// Size picked first for Save and Share; and whether saving one photo asks every time.
  late bool defaultCompressed;
  late bool askQuality;

  /// How the phone library and the camera card are ordered on the Photos tab.
  late LibrarySort librarySort;
  late CameraSort cameraSort;

  void setSort({LibrarySort? library, CameraSort? camera}) {
    if (library != null) _prefs.setString(_librarySortKey, (librarySort = library).name);
    if (camera != null) _prefs.setString(_cameraSortKey, (cameraSort = camera).name);
    notifyListeners();
  }

  /// Photo-edit presets the user saved, by name (values as EditValues JSON).
  late Map<String, Map<String, dynamic>> userPresets;

  void savePreset(String name, Map<String, Object> values) {
    userPresets[name] = values;
    _prefs.setString(_presetsKey, jsonEncode(userPresets));
    notifyListeners();
  }

  void deletePreset(String name) {
    userPresets.remove(name);
    _prefs.setString(_presetsKey, jsonEncode(userPresets));
    notifyListeners();
  }

  FujiBleCamera? ble;
  StreamSubscription<BluetoothConnectionState>? _bleWatch;
  bool bleBusy = false;

  late final FujiPtpIpClient wifi;

  /// In-memory only (never persisted): SSID and password from the camera's BLE AP characteristics.
  ({String ssid, String password})? wifiAp;
  String? wifiSsid;
  bool wifiBusy = false;
  String wifiStep = '';

  final logs = <LogEntry>[];

  String _newIdentity() {
    // Same shape as the web app: fujicn- and five hex digits.
    final id = 'fujicn-${Random.secure().nextInt(0x100000).toRadixString(16).padLeft(5, '0')}';
    _prefs.setString(_idKey, id);
    return id;
  }

  void toggleDark() {
    dark = !dark;
    _prefs.setBool(_darkKey, dark);
    notifyListeners();
  }

  void setPhotoSettings({int? scale, int? quality, bool? compressedByDefault, bool? ask}) {
    if (scale != null) _prefs.setInt(_scaleKey, compressScale = scale);
    if (quality != null) _prefs.setInt(_qualityKey, compressQuality = quality);
    if (compressedByDefault != null) {
      _prefs.setBool(_defCompressedKey, defaultCompressed = compressedByDefault);
    }
    if (ask != null) _prefs.setBool(_askQualityKey, askQuality = ask);
    notifyListeners();
  }

  void _add(String level, String scope, String message, {bool notify = true}) {
    // To the console too (flutter run / flutter logs). Debug lines go there as well, for diagnosis;
    // the in-app log list hides them.
    {
      debugPrint('[log] ${level.toUpperCase().padRight(5)} $scope: $message');
    }
    logs.add(LogEntry(level, scope, message));
    if (logs.length > 500) logs.removeRange(0, logs.length - 500);
    if (notify) notifyListeners();
  }

  void log(String level, String message) => _add(level, 'bluetooth', message);

  void logAppError(String scope, Object error) => _add('error', scope, '$error');

  // ---------- Bluetooth ----------

  Future<void> connectBle(BluetoothDevice device, {List<int>? token}) async {
    bleBusy = true;
    notifyListeners();
    try {
      await FlutterBluePlus.stopScan();
      final cam = await connectFujifilm(device, identity: identity, token: token, log: log);
      ble = cam;
      lastCameraId = device.remoteId.str;
      await _prefs.setString(_lastKey, lastCameraId!);
      _bleWatch?.cancel();
      _bleWatch = device.connectionState.listen((s) {
        if (s == BluetoothConnectionState.disconnected && ble == cam) {
          ble = null;
          wifiAp = null;
          unawaited(cam.disposeSubscriptions());
          _add('warn', 'connection', 'The camera closed the Bluetooth link.');
          notifyListeners();
        }
      });
    } catch (e) {
      _add('error', 'bluetooth', 'Connect failed: $e');
      _add('info', 'bluetooth', bleForgetHint);
      await device.disconnect().catchError((_) {});
      rethrow;
    } finally {
      bleBusy = false;
      notifyListeners();
    }
  }

  /// Reconnects to the last camera; checks OS-bonded system devices and falls back to a brief
  /// advertisement scan if the cached iOS CoreBluetooth identifier times out.
  Future<void> reconnectBle() async {
    final targetId = lastCameraId;
    if (targetId == null) return;
    try {
      final sys = await FlutterBluePlus.systemDevices(fujifilmBleServiceIds);
      final match = sys.where((d) => d.remoteId.str == targetId).firstOrNull;
      if (match != null) {
        await connectBle(match);
        return;
      }
    } catch (_) {}
    try {
      await connectBle(BluetoothDevice.fromId(targetId));
    } catch (e) {
      if (e is! FlutterBluePlusException || e.code != 1) rethrow;
      // Direct connect timed out: scan briefly to refresh CoreBluetooth's peripheral reference.
      bleBusy = true;
      notifyListeners();
      try {
        await FlutterBluePlus.startScan(
          withMsd: [MsdFilter(fujifilmCompanyId)],
          timeout: const Duration(seconds: 4),
        );
        await FlutterBluePlus.isScanning.where((s) => !s).first;
      } finally {
        bleBusy = false;
        notifyListeners();
      }
      final results = FlutterBluePlus.lastScanResults;
      final picked =
          results.where((r) => r.device.remoteId.str == targetId).firstOrNull ?? results.firstOrNull;
      if (picked == null) rethrow;
      await connectBle(
        picked.device,
        token: tokenFromManufacturerData(picked.advertisementData.manufacturerData),
      );
    }
  }

  Future<void> disconnectBle() async {
    final cam = ble;
    ble = null;
    wifiAp = null;
    notifyListeners();
    await cam?.disconnect();
  }

  // ---------- Wi-Fi photo session ----------

  bool get wifiConnected => wifi.connected;

  /// Step 1 (matches web CameraWifi.svelte `start`): asks the camera over Bluetooth to turn on its
  /// Wi-Fi access point, stores SSID/password in memory, then tries to join and open the session.
  /// If automatic Wi-Fi joining is unavailable (iOS without HotspotConfiguration), `wifiAp` stays
  /// populated so the UI displays the SSID/password without re-toggling the camera's Wi-Fi.
  Future<void> startCameraWifi() async {
    final cam = ble;
    if (cam == null || wifiBusy) return;
    wifiBusy = true;
    await _cancelBackground(); // the user's tap wins over any background retry
    wifiAp = null; // the old network stays hidden until the camera reports a new one ready
    wifiStep = 'Asking the camera to turn on Wi-Fi…';
    _add('info', 'wifi', wifiStep);
    notifyListeners();

    try {
      final ap = await cam.startWifi(log);
      wifiAp = ap;
      notifyListeners();
    } catch (e) {
      _add('error', 'wifi', 'Wi-Fi start failed: $e');
      wifiBusy = false;
      wifiStep = '';
      notifyListeners();
      rethrow;
    }

    wifiBusy = false;
    wifiStep = '';
    // Try joining & connecting right away; if iOS requires manual Settings -> Wi-Fi join, keep
    // `wifiAp` visible instead of failing the whole step.
    await connectWifiSession(silent: true);
  }

  /// Step 2 (matches web CameraWifi.svelte `joinAndConnect`): joins `wifiAp` if possible and opens
  /// the PTP/IP photo session WITHOUT sending the BLE Wi-Fi toggle command again.
  Future<void> connectWifiSession({bool silent = false}) async {
    final ap = wifiAp;
    if (ap == null || wifiBusy || wifiConnected) return;
    wifiBusy = true;
    await _cancelBackground();
    void step(String s) {
      wifiStep = s;
      _add('info', 'wifi', s);
      notifyListeners();
    }

    try {
      step('Joining ${ap.ssid}…');
      var joined = false;
      try {
        joined = await WiFiForIoTPlugin.connect(
          ap.ssid,
          password: ap.password,
          security: NetworkSecurity.WPA,
          joinOnce: true,
          withInternet: false,
          timeoutInSeconds: 15,
        );
      } catch (_) {
        joined = false;
      }
      if (joined) {
        // The camera network has no internet: bind this app's sockets to it (Android).
        await WiFiForIoTPlugin.forceWifiUsage(true);
        wifiSsid = ap.ssid;
      } else {
        // Without the hotspot entitlement (iOS) the phone may already be on it, joined by hand.
        _add('warn', 'wifi', 'Could not join ${ap.ssid} automatically; trying the current network.');
      }
      step('Opening the photo session (press OK on the camera if asked)…');
      try {
        await wifi.connect(clientName: identity);
      } catch (e) {
        unawaited(_retryInBackground(ap));
        if (silent) {
          _add(
            'info',
            'wifi',
            'Waiting for ${ap.ssid} — join it in Settings → Wi-Fi. The app connects on its own.',
          );
          return;
        }
        if (joined) rethrow;
        throw StateError('Join ${ap.ssid} in Settings → Wi-Fi first, then tap Connect.');
      }
      _resetPhotoCaches();
      wifiSsid = ap.ssid;
      step('Connected to ${wifi.cameraName}: ${wifi.handles.length} photos.');
    } catch (e) {
      _add('error', 'wifi', 'Wi-Fi failed: $e');
      if (!silent) rethrow;
    } finally {
      wifiBusy = false;
      wifiStep = '';
      notifyListeners();
    }
  }

  Timer? _keepAlive;
  bool _quietWifi = false;
  int _bgGen = 0; // bumped to cancel the background retry loop
  Future<void>? _bgAttempt; // its connect in flight

  /// Stops background retries so a tap by the user runs at once instead of queueing behind them.
  Future<void> _cancelBackground() async {
    _bgGen++;
    final attempt = _bgAttempt;
    if (attempt == null) return;
    await wifi.disconnect(); // fails the in-flight try right away
    await attempt.catchError((Object _) {});
  }

  /// Quiet retries every 2 s for up to 3 minutes: until the user has joined the camera network in
  /// Settings (iOS cannot join it for us), or after the camera dropped the session. Never holds
  /// `wifiBusy`, so the Wi-Fi buttons stay usable, and any tap cancels it.
  Future<void> _retryInBackground(({String ssid, String password}) ap) async {
    final gen = ++_bgGen;
    final until = DateTime.now().add(const Duration(minutes: 3));
    while (DateTime.now().isBefore(until)) {
      await Future<void>.delayed(const Duration(seconds: 2));
      if (gen != _bgGen || wifiAp != ap || ble == null || wifi.connected) return;
      if (wifiBusy || remoteSwitching) continue;
      _quietWifi = true;
      final attempt = wifi.connect(clientName: identity, retryDelaysMs: const [0]);
      _bgAttempt = attempt;
      try {
        await attempt;
      } catch (_) {
        continue; // not on the camera network yet, or the camera is not ready
      } finally {
        _quietWifi = false;
        _bgAttempt = null;
      }
      _resetPhotoCaches();
      wifiSsid = ap.ssid;
      _add('info', 'wifi', 'Connected to ${wifi.cameraName}: ${wifi.handles.length} photos.');
      notifyListeners();
      return;
    }
    if (gen == _bgGen) {
      _add('warn', 'wifi', 'Could not reach ${ap.ssid}. Tap Turn on camera Wi-Fi to try again.');
    }
  }

  /// Fuji Bridge "Reconnects": reopen a dropped session in the background while Bluetooth still
  /// holds the camera's Wi-Fi on. Leaving on purpose (closeWifi) clears `wifiAp`, so that never
  /// reconnects.
  void _autoReconnect() {
    final ap = wifiAp;
    if (ap == null || ble == null) return;
    _add('info', 'wifi', 'Reconnecting in the background…', notify: false);
    unawaited(_retryInBackground(ap));
  }

  Future<void> closeWifi() async {
    await wifi.disconnect();
    _resetPhotoCaches();
    await WiFiForIoTPlugin.forceWifiUsage(false);
    final ssid = wifiSsid;
    wifiSsid = null;
    wifiAp = null;
    if (ssid != null) {
      await WiFiForIoTPlugin.disconnect();
      await WiFiForIoTPlugin.removeWifiNetwork(ssid);
    }
    _add('info', 'wifi', 'Left the camera Wi-Fi.');
    notifyListeners();
  }

  // ---------- Photos ----------

  final _thumbs = <int, Future<Thumb>>{};
  final _completedThumbs = <int, Thumb>{};
  final _activeThumbs = <int, int>{};
  final _activeThumbOrder = <int, int>{};
  final _cameraDates = <int, DateTime?>{};
  final _turns = <int, Future<int>>{};
  final _resolvedTurns = <int, int>{};
  bool _prefetchingDates = false;
  // Given up until the next refresh: retrying on every rebuild looped forever (log 2026-12-07).
  bool _datesGaveUp = false;
  final _turnsFailed = <int>{};

  List<int> _cachedHandles = const [];

  /// Clears in-flight work after the session changed. Finished thumbnails and orientations stay
  /// while the card still lists every handle seen before (reconnects, new shots in remote mode):
  /// reloading them made tiles appear one by one again. A missing handle (deletion, other card)
  /// drops them.
  void _resetPhotoCaches() {
    _datesGaveUp = false;
    _turnsFailed.clear();
    _thumbs.clear();
    _cameraDates.clear();
    _turns.clear();
    final h = wifi.handles;
    if (h.isEmpty) return; // closed session: keep them for the reconnect
    // ponytail: a swapped card whose handles include every old one would show stale tiles.
    if (!h.toSet().containsAll(_cachedHandles)) {
      _completedThumbs.clear();
      _resolvedTurns.clear();
    }
    _cachedHandles = h.toList();
  }

  // Orientation per photo, remembered across sessions so a known card needs no header reads.
  // Keyed by name, size and capture date: handles are not stable across cards.
  // ponytail: grows to _maxSavedTurns, oldest dropped first.
  static const _savedTurnsKey = 'orientations';
  static const _maxSavedTurns = 5000;
  late final Map<String, int> _savedTurns = {
    for (final e in _prefs.getStringList(_savedTurnsKey) ?? const <String>[])
      if (e.lastIndexOf('=') case final i when i > 0)
        e.substring(0, i): int.tryParse(e.substring(i + 1)) ?? 1,
  };
  Timer? _saveTurnsTimer;

  static String _photoKey(FujiWifiPhoto i) => '${i.name}|${i.size}|${i.captureDate?.millisecondsSinceEpoch}';

  void _rememberOrientation(int handle, int orientation) {
    final info = wifi.cachedInfo(handle);
    if (info == null || _savedTurns[_photoKey(info)] == orientation) return;
    _savedTurns[_photoKey(info)] = orientation;
    while (_savedTurns.length > _maxSavedTurns) {
      _savedTurns.remove(_savedTurns.keys.first);
    }
    _saveTurnsTimer?.cancel();
    _saveTurnsTimer = Timer(const Duration(seconds: 2), () {
      _prefs.setStringList(_savedTurnsKey, [for (final e in _savedTurns.entries) '${e.key}=${e.value}']);
    });
  }

  /// True once a tile may be shown: its orientation is known, or reading it failed.
  bool turnsSettled(int handle) => _resolvedTurns.containsKey(handle) || _turnsFailed.contains(handle);

  void retainThumb(int handle, {int order = 0}) {
    _activeThumbs[handle] = (_activeThumbs[handle] ?? 0) + 1;
    _activeThumbOrder[handle] = order;
  }

  void releaseThumb(int handle) {
    final n = (_activeThumbs[handle] ?? 0) - 1;
    if (n <= 0) {
      _activeThumbs.remove(handle);
      _activeThumbOrder.remove(handle);
    } else {
      _activeThumbs[handle] = n;
    }
  }

  bool isThumbActive(int handle) => (_activeThumbs[handle] ?? 0) > 0;

  DateTime? cachedDate(int handle) => _cameraDates[handle] ?? wifi.cachedInfo(handle)?.captureDate;

  int? resolvedTurns(int handle) => _resolvedTurns[handle];

  Thumb? cachedThumb(int handle) {
    final t = _completedThumbs[handle];
    if (t == null) return null;
    final resolved = _resolvedTurns[handle];
    return resolved != null && resolved != t.turns ? (bytes: t.bytes, turns: resolved, date: t.date) : t;
  }

  /// Resolves full-file EXIF orientation. High priority in viewer/editor; on grid tiles it runs at
  /// the tile's own order, right after its thumbnail, so the tile appears upright.
  Future<int> turns(int handle, {bool priority = true, int order = 0, bool Function()? shouldRun}) {
    final cached = _resolvedTurns[handle] ?? (_turnsFailed.contains(handle) ? 0 : null);
    // Never a SynchronousFuture: Future.wait (viewer) crashes with "Null check operator used on a
    // null value" when one of its futures completes while it is still registering them.
    if (cached != null) return Future.value(cached);
    final pending = _turns[handle];
    if (pending != null && !priority) return pending;
    // priority: upgrade a pending background check to a new high-priority one
    late final Future<int> job;
    job = () async {
      try {
        final orientation = await wifi.getOrientation(
          handle,
          priority: priority,
          order: () => _activeThumbOrder[handle] ?? order, // right beside its thumbnail
          shouldRun: shouldRun,
          saved: (info) => _savedTurns[_photoKey(info)],
        );
        if (!wifi.headReadsOff) _rememberOrientation(handle, orientation);
        final q = quarterTurns(orientation);
        _resolvedTurns[handle] = q;
        final c = _completedThumbs[handle];
        if (c != null && c.turns != q) {
          _completedThumbs[handle] = (bytes: c.bytes, turns: q, date: c.date);
        }
        return q;
      } catch (e) {
        if (identical(_turns[handle], job)) _turns.remove(handle);
        if (e is CancelledPtpJob) rethrow;
        _turnsFailed.add(handle);
        _add('warn', 'photos', 'Orientation of 0x${handle.toRadixString(16)} unknown: $e', notify: false);
        return 0;
      }
    }();
    job.ignore(); // a cancelled check nobody awaits must not surface as an unhandled error
    return _turns[handle] = job;
  }

  /// Fetches only the small camera thumbnail + ObjectInfo first, ordered top-to-bottom (`order`) so
  /// newest photos render immediately while scrolled-off tiles are skipped.
  Future<Thumb> thumb(int handle, {int order = 0}) {
    final cached = cachedThumb(handle);
    if (cached != null) return Future.value(cached);
    return _thumbs.putIfAbsent(handle, () {
      final job = _fetchThumb(handle, order);
      job.ignore(); // same as turns(): cancellations of tiles nobody waits for are expected
      return job;
    });
  }

  Future<Thumb> _fetchThumb(int handle, int order) async {
    {
      try {
        final res = await wifi.getThumbWithInfo(
          handle,
          order: () => _activeThumbOrder[handle] ?? order,
          shouldRun: () => isThumbActive(handle),
        );
        _cameraDates[handle] = res.info.captureDate;
        final t = (bytes: res.bytes, turns: _resolvedTurns[handle] ?? 0, date: res.info.captureDate);
        _completedThumbs[handle] = t;
        while (_completedThumbs.length > 400) {
          _completedThumbs.remove(_completedThumbs.keys.first);
        }
        return t;
      } catch (e) {
        _thumbs.remove(handle);
        rethrow;
      }
    }
  }

  /// Background-fetches `GetObjectInfo` dates (strictly below visible thumbnails and orientations)
  /// so day groups (`Today`, `Yesterday`, ...) populate across the camera list like the phone library.
  Future<void> prefetchDates({VoidCallback? onBatch}) async {
    if (_prefetchingDates || _datesGaveUp || !wifi.connected || wifi.galleryPaused) return;
    _prefetchingDates = true;
    try {
      final list = photoHandles;
      var updated = 0;
      var failures = 0;
      for (var i = 0; i < list.length; i++) {
        if (!wifi.connected || wifi.galleryPaused) break;
        final h = list[i];
        if (_cameraDates.containsKey(h)) continue;
        try {
          final info = await wifi.photoInfo(
            h,
            priority: false,
            order: () => 200000 + i,
            shouldRun: () => wifi.connected && !wifi.galleryPaused,
          );
          _cameraDates[h] = info.captureDate;
          updated++;
          failures = 0;
          if (updated % 12 == 0) onBatch?.call();
        } catch (e) {
          if (e is CancelledPtpJob) break;
          // The camera refusing in a row means the list is stale or the session is confused:
          // stop instead of firing hundreds of requests at it (that preceded a dead camera Wi-Fi).
          if (++failures >= 3) {
            _datesGaveUp = true;
            _add(
              'warn',
              'photos',
              'Camera refused photo info 3 times; stopped loading dates. Pull to refresh.',
              notify: false, // a rebuild here restarted this loop
            );
            break;
          }
        }
      }
      if (updated > 0) onBatch?.call();
    } finally {
      _prefetchingDates = false;
    }
  }

  void cancelPendingGallery() {
    wifi.cancelLowPriority();
    _thumbs.clear();
  }

  /// Card photos in the chosen order: newest first (verified against capture dates), or camera order.
  List<int> get photoHandles => cameraSort == CameraSort.cameraOrder
      ? wifi.handles.toList()
      : (wifi.handlesNewestFirst ? wifi.handles.toList() : wifi.handles.reversed.toList());

  // ---------- Remote ----------

  bool remoteSwitching = false;

  Future<void>? _switching;

  Future<void> setRemote(bool on) async {
    // Back pressed while live view is still starting: finish that switch, then stop, so the
    // gallery always resumes.
    while (_switching != null) {
      await _switching!.catchError((_) {});
    }
    if (!wifi.connected || wifi.remoteActive == on) return;
    final done = Completer<void>();
    _switching = done.future;
    try {
      await _setRemote(on);
    } finally {
      _switching = null;
      done.complete();
    }
  }

  Future<void> _setRemote(bool on) async {
    remoteSwitching = true;
    notifyListeners();
    try {
      if (on) {
        // Drop queued gallery thumbnail work before switching the camera into live-view remote mode.
        cancelPendingGallery();
        await wifi.startRemote();
      } else {
        await wifi.stopRemote();
        _resetPhotoCaches(); // the photo list was read again
      }
      _add('info', 'remote', on ? 'Wi-Fi remote mode on.' : 'Wi-Fi remote mode off.');
    } catch (e) {
      _resetPhotoCaches();
      _add('error', 'remote', 'Remote mode ${on ? 'start' : 'stop'} failed: $e');
      rethrow;
    } finally {
      remoteSwitching = false;
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _keepAlive?.cancel();
    _bleWatch?.cancel();
    super.dispose();
  }
}
