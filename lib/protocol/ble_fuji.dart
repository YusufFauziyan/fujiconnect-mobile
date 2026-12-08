/// Fujifilm Bluetooth LE remote: pairing, identification, shutter release and starting the camera's
/// Wi-Fi access point. A Dart port of `web/src/lib/services/camera/fujifilm-ble.ts`.
///
/// Ported from furble by Guo-Rong Koh (MIT licence), https://github.com/gkoh/furble, branch master:
/// lib/furble/Fujifilm.{h,cpp}, FujifilmBasic.{h,cpp}, FujifilmSecure.{h,cpp}. Every UUID, byte
/// sequence and step order comes from those files.
///
/// Wi-Fi start: libfuji by Daniel C (MIT licence), https://github.com/petabyt/libfuji,
/// lib/bluetooth.c fuji_bluetooth_connect_to_wifi() and fill_props(). Function code 3
/// (InCameraViewing) instead of libfuji's 4 (RemoteShooting, which "ignores an import client's
/// init"): Fuji Bridge by Thomas Marchand (MIT licence), https://github.com/Th0rgal/fuji-bridge
/// docs/DEVELOPMENT.md.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_blue_plus/flutter_blue_plus.dart';

/// Fujifilm's Bluetooth company identifier in advertising data (Fujifilm.h COMPANY_ID).
const fujifilmCompanyId = 0x04d8;

// Fujifilm.h (shared by both variants)
final _svcPair = Guid('91f1de68-dff6-466e-8b65-ff13b0f16fb8');
final _chrPair = Guid('aba356eb-9633-4e60-b73f-f52516dbd671');
final _chrIden = Guid('85b9163e-62d1-49ff-a6f5-054b4630d4a1');
final _svcConf = Guid('4c0020fe-f3b6-40de-acc9-77d129067b14');
final _chrInd1 = Guid('a68e3f66-0fcc-4395-8d4c-aa980b5877fa');
final _chrInd2 = Guid('bd17ba04-b76b-4892-a545-b73ba1f74dae');
final _chrNot1 = Guid('f9150137-5d40-4801-a8dc-f7fc5b01da50');
final _chrInd3 = Guid('049ec406-ef75-4205-a390-08fe209c51f0');
final _geotagUpdate = Guid('ad06c7b7-f41a-46f4-a29a-712055319122');
final _svcShutter = Guid('6514eb81-4e8f-458d-aa2a-e691336cdfac');
final _chrShutter = Guid('7fcf49c6-4ff0-4777-a03d-1a79166af7a8');

// libfuji lib/bluetooth.c
final _chrWifiTrigger = Guid('600655e6-3637-42f1-8fb2-44efc5c63b13');
final _chrWifiSsid = Guid('bf6dc9cf-3606-4ec9-a4c8-d77576e93ea4');
final _chrWifiPassword = Guid('e809256a-915c-4967-92e8-53b7d4cad213');

/// Function codes for the Wi-Fi trigger (Fuji Bridge): 3 = InCameraViewing, 4 = RemoteShooting.
const _wifiBrowse = 0x03;

// FujifilmSecure.h
final _secPairSvc = Guid('123d8f06-62a1-4935-9322-833c531ee225');
final _secStatusChr = Guid('f557d96b-8284-4667-8793-b971c1deca2a');
final _notxSvc = Guid('4e941240-d01d-46b9-a5ea-67636806830b');
final _not4Chr = Guid('bf6dc9cf-3606-4ec9-a4c8-d77576e93ea4');
final _not5Chr = Guid('75823784-fbb7-4b71-abae-cd9a34072e3c');
final _not6Chr = Guid('e6692c5c-b7cd-44f4-95fc-eda07ce32560');
final _not7Chr = Guid('aab609c4-94dd-4d89-bc60-665d5090b828');
final _not8Chr = Guid('2a125640-706d-4dd1-b420-c0f4ab93c361');
final _not9Chr = Guid('82a9f452-c5ce-4ef5-8203-3fc9a47f8171');
final _not10Chr = Guid('deef7187-3f43-4364-9e22-11a8c8a15951');
final _geotagSyncIntervalChr = Guid('c95d91ae-b247-4d6d-8661-7dd5d6a0f85b');

/// GEOTAG_SYNC_INTERVAL = 10 (uint16, little-endian).
const _geotagSyncInterval = [0x0a, 0x00];

// Fujifilm.h shutter commands: each action writes SHUTTER_CMD, then the parameter.
const _shutterCmd = [0x01, 0x00];
const _shutterRelease = [0x00, 0x00];
const _shutterPress = [0x02, 0x00];
const _shutterFocus = [0x03, 0x00];

typedef BleLog = void Function(String level, String message);

String hexBytes(List<int> v) => v.map((b) => b.toRadixString(16).padLeft(2, '0')).join(' ');

/// Basic pairing token: furble's adv_basic_t is company id, type 0x02, then 4 token bytes. The
/// platform strips the company id (it is the map key), so the value is [0x02, t0, t1, t2, t3].
List<int>? tokenFromManufacturerData(Map<int, List<int>> data) {
  final v = data[fujifilmCompanyId];
  if (v == null || v.length != 5 || v[0] != 0x02) return null;
  return v.sublist(1);
}

/// UTF-8 string from a characteristic value, without trailing NUL padding.
String decodeText(List<int> v) => utf8.decode(v, allowMalformed: true).split('\x00').first.trim();

class FujiBleCamera {
  FujiBleCamera._(this.device, this._services, this._shutter, this.variant, this._subs);

  final BluetoothDevice device;
  final List<BluetoothService> _services;
  final BluetoothCharacteristic _shutter;
  final String variant;
  final List<StreamSubscription<List<int>>> _subs;
  Future<void> _busy = Future.value();

  String get name => device.advName.isEmpty ? device.platformName : device.advName;

  BluetoothCharacteristic _chr(Guid svc, Guid chr) =>
      _services.firstWhere((s) => s.uuid == svc).characteristics.firstWhere((c) => c.uuid == chr);

  /// Writes are serialized: GATT allows one operation at a time.
  Future<T> _serial<T>(Future<T> Function() job) {
    final next = _busy.then((_) => job());
    _busy = next.then((_) {}, onError: (_) {});
    return next;
  }

  Future<void> _writeShutter(List<int> param) async {
    await _shutter.write(_shutterCmd);
    await _shutter.write(param);
  }

  /// Full press then release, like a wired remote (furble shutterPress/shutterRelease).
  Future<void> capture() => _serial(() async {
    await _writeShutter(_shutterPress);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    await _writeShutter(_shutterRelease);
  });

  Future<void> focusPress() => _serial(() => _writeShutter(_shutterFocus));
  Future<void> focusRelease() => _serial(() => _writeShutter(_shutterRelease));

  /// Asks the camera to start its Wi-Fi access point and returns its name and password
  /// (libfuji fuji_bluetooth_connect_to_wifi + fill_props). The password must not be stored.
  Future<({String ssid, String password})> startWifi(
    BleLog log, {
    Duration timeout = const Duration(seconds: 20),
  }) => _serial(() async {
    // "xapp does this, probably to depress shutter in case it got stuck"
    try {
      await _writeShutter(_shutterRelease).timeout(const Duration(seconds: 4));
      await Future<void>.delayed(const Duration(seconds: 1));
    } catch (e) {
      log('warn', 'Pre-Wi-Fi shutter release skipped: $e');
    }

    // libfuji: IND1 "appears to change to 2,0 when WiFi service started, 1,0 when AP is
    // available". Issue #6 saw 01 80, so only the first byte is checked.
    final ind1 = _chr(_svcConf, _chrInd1);
    final ready = Completer<bool>();
    int? last; // first IND1 byte: 0 not triggered, 2 starting, 1 access point up
    final sub = ind1.onValueReceived.listen((v) {
      if (v.isEmpty) return;
      last = v[0];
      log('info', 'Wi-Fi state ${hexBytes(v)}');
      if (v[0] == 1 && !ready.isCompleted) ready.complete(true);
    });
    try {
      // On the X-T30 III the first request answers 00 80 and a repeat a few seconds later gets
      // 01 80 (seen 2026-12-07), so ask again and read IND1 ourselves between waits.
      final deadline = DateTime.now().add(timeout);
      var ok = false;
      for (var i = 0; !ok && DateTime.now().isBefore(deadline); i++) {
        await _chr(_svcShutter, _chrWifiTrigger).write([_wifiBrowse, 0x00]);
        log('info', i == 0 ? 'Asked the camera to start Wi-Fi.' : 'Asked the camera again (${i + 1}).');
        ok = await ready.future.timeout(const Duration(seconds: 6), onTimeout: () => false);
        if (!ok) {
          final v = await ind1.read().catchError((Object _) => <int>[]);
          if (v.isNotEmpty) {
            last = v[0];
            ok = v[0] == 1;
          }
        }
      }
      if (!ok) {
        // Never show a network the camera has not opened. libfuji bluetooth.c: still 0 means the
        // camera ignored the request ("Camera is busy, can't connect. Switch to liveview.").
        throw StateError(
          last == 0
              ? 'The camera did not start Wi-Fi: it is busy. Close any menu or playback on the camera so '
                    'it shows the shooting screen, then try again.'
              : 'The camera did not finish starting Wi-Fi. Try again.',
        );
      }
    } finally {
      await sub.cancel();
    }
    final ssid = decodeText(await _chr(_notxSvc, _chrWifiSsid).read());
    final password = decodeText(await _chr(_notxSvc, _chrWifiPassword).read());
    if (ssid.isEmpty) throw StateError('The camera did not report a Wi-Fi network name. Try again.');
    log('info', 'Camera Wi-Fi: $ssid');
    return (ssid: ssid, password: password);
  });

  Future<void> disposeSubscriptions() async {
    for (final s in _subs) {
      await s.cancel();
    }
    _subs.clear();
  }

  Future<void> disconnect() async {
    await disposeSubscriptions();
    await device.disconnect();
  }
}

/// Service UUIDs advertised/exposed by Fujifilm cameras (for checking OS-connected systemDevices).
final fujifilmBleServiceIds = [_secPairSvc, _svcConf, _svcPair];

/// Runs furble's connect sequence and returns a shutter-capable camera. `identity` is the name the
/// camera shows for this phone; the Wi-Fi client name must be the same.
Future<FujiBleCamera> connectFujifilm(
  BluetoothDevice device, {
  required String identity,
  required List<int>? token,
  required BleLog log,
}) async {
  for (var attempt = 0; attempt < 2; attempt++) {
    final subs = <StreamSubscription<List<int>>>[];
    try {
      if (attempt > 0) {
        log('info', 'Retrying Bluetooth connection…');
        await device.disconnect().catchError((_) {});
        await Future<void>.delayed(const Duration(milliseconds: 600));
      } else if (device.isConnected) {
        await device.disconnect().catchError((_) {});
        await Future<void>.delayed(const Duration(milliseconds: 250));
      }
      return await _connectFujifilmOnce(device, identity: identity, token: token, log: log, subs: subs);
    } catch (e) {
      for (final s in subs) {
        await s.cancel();
      }
      await device.disconnect().catchError((_) {});
      final transient = e is FlutterBluePlusException && (e.code == 1 || e.code == 6);
      if (attempt == 0 && transient) continue;
      rethrow;
    }
  }
  throw StateError('Bluetooth connection failed.');
}

Future<FujiBleCamera> _connectFujifilmOnce(
  BluetoothDevice device, {
  required String identity,
  required List<int>? token,
  required BleLog log,
  required List<StreamSubscription<List<int>>> subs,
}) async {
  log('info', 'Connecting to ${device.advName.isEmpty ? 'camera' : device.advName}…');
  await device.connect(license: License.nonprofit, mtu: null, timeout: const Duration(seconds: 12));
  final services = await device.discoverServices();
  BluetoothService? svc(Guid id) => services.where((s) => s.uuid == id).firstOrNull;
  BluetoothCharacteristic chr(BluetoothService s, Guid id) =>
      s.characteristics.firstWhere((c) => c.uuid == id, orElse: () => throw StateError('Missing $id'));

  Future<void> subscribe(BluetoothService s, Guid id, {bool required = true}) async {
    try {
      final c = chr(s, id);
      subs.add(
        c.onValueReceived.listen((v) => log('debug', 'Notify ${id.str.substring(0, 8)}: ${hexBytes(v)}')),
      );
      await c.setNotifyValue(true); // handles both notify and indicate
    } catch (e) {
      if (required) rethrow;
      log('warn', 'Optional subscription ${id.str.substring(0, 8)} failed: $e');
    }
  }

  final name = utf8.encode(identity);
  final String variant;
  final securePair = svc(_secPairSvc);

  if (securePair != null) {
    variant = 'secure';
    log('info', 'Secure pairing (newer firmware). Confirm the pairing request if one is shown.');
    // Reading the status characteristic requires encryption. iOS bonds on that read; Android may
    // need the bond requested first.
    if (Platform.isAndroid) {
      try {
        await device.createBond();
      } catch (e) {
        log('warn', 'Bond request: $e');
      }
    }
    final statusChr = chr(securePair, _secStatusChr);
    final status = await statusChr.read();
    if (status.length != 4) throw StateError('Unexpected camera status: ${hexBytes(status)}');
    log('info', 'Camera status ${hexBytes(status)}');
    await statusChr.write([status[0], status[1], status[2], 0x20]);
    await chr(securePair, _chrIden).write(name);
    log('info', 'Identified as $identity.');

    final conf = svc(_svcConf)!;
    final notx = svc(_notxSvc)!;
    await subscribe(conf, _chrInd1);
    await subscribe(conf, _chrInd2);
    await subscribe(conf, _chrNot1);
    await subscribe(conf, _geotagUpdate);
    await subscribe(notx, _not4Chr);
    await subscribe(notx, _not5Chr);
    await subscribe(conf, _not6Chr, required: false);
    await subscribe(notx, _not7Chr, required: false);
    await subscribe(notx, _not8Chr, required: false);
    await subscribe(notx, _not9Chr, required: false);
    await subscribe(notx, _not10Chr, required: false);
    await subscribe(notx, _geotagSyncIntervalChr);
    await chr(notx, _geotagSyncIntervalChr).write(_geotagSyncInterval);
    await Future<void>.delayed(const Duration(milliseconds: 300));
  } else {
    variant = 'basic';
    if (token == null) {
      await device.disconnect();
      throw StateError(
        'This camera uses the older token pairing. Put the camera in Bluetooth pairing mode and scan again.',
      );
    }
    log('info', 'Token pairing (older firmware).');
    final pair = svc(_svcPair)!;
    await chr(pair, _chrPair).write(token);
    await chr(pair, _chrIden).write(name);
    log('info', 'Paired and identified as $identity.');
    final conf = svc(_svcConf)!;
    for (final id in [_chrInd1, _chrInd2, _chrNot1, _geotagUpdate, _chrInd3]) {
      await subscribe(conf, id);
    }
  }

  final shutter = chr(svc(_svcShutter)!, _chrShutter);
  log('info', 'Shutter remote ready.');
  return FujiBleCamera._(device, services, shutter, variant, subs);
}
