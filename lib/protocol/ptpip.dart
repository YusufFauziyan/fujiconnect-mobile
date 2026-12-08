/// Fujifilm Wi-Fi client (raw TCP to 192.168.0.1:55740).
///
/// A Dart port of the web bridge's `web/bridge/fuji-ptpip.ts` (verified on an X-T30 III), which is
/// itself ported from libfuji by Daniel C (MIT licence, https://github.com/petabyt/libfuji) and its
/// dependency libpict (https://github.com/petabyt/libpict):
/// - Handshake: libfuji lib/fuji.c ptpip_fuji_connect_handshake_ (82-byte init packet).
/// - Framing: libpict src/libpict.h `PTP_IP_USB`: after the init ack every packet is a USB-style
///   container: u32 length, u16 type (1 command, 2 data, 3 response), u16 code, u32 transaction.
/// - Setup: lib/fuji.c fuji_setup, fuji_config_init_mode, fuji_xapp_config_gallery,
///   fuji_xapp_config_card. Thumb: fuji_get_thumb. Download: fuji_download_file_ex.
/// - Remote: fuji_config_liveview, fuji_end_liveview, fuji_capture, ptp_fuji_read_liveview_frame.
/// - Init retry, Bluetooth function codes and the camera's resized copy: Fuji Bridge by Thomas
///   Marchand (MIT licence, https://github.com/Th0rgal/fuji-bridge docs/DEVELOPMENT.md).
/// - Exposure property codes and encodings: fuji-cam-wifi-tool by hkr (public domain,
///   https://github.com/hkr/fuji-cam-wifi-tool lib/include/capabilities.hpp, settings.cpp).
library;

import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'exif.dart';

const fujiPtpIp = '192.168.0.1';
const fujiCmdPort = 55740;
const _fujiProtocolVersion = 0x8f53e4f2;
const _fujiGuid = [0x5d48a5ad, 0x0b7fb287, 0xd0ded5d3, 0x0];

const _initCommandReq = 0x1;
const _initCommandAck = 0x2;
const _typeCommand = 1;
const _typeData = 2;
const _typeResponse = 3;

const _ocOpenSession = 0x1002;
const _ocGetObjectInfo = 0x1008;
const _ocGetThumb = 0x100a;
const _ocGetDevicePropValue = 0x1015;
const _ocSetDevicePropValue = 0x1016;
const _ocGetPartialObject = 0x101b;
const _ocGetObjectPropValue = 0x9803;
const _opcCompressedObjectSize = 0xd802;
const _ocFujiGetFilterProps = 0x9050;
const _rcDeviceBusy = 0x2019;
const _ocFujiGetImageImportDates = 0x9053;
const _ocFujiGetPreviewObjectInfo = 0x9054;
const _ocFujiGetPreviewThumb = 0x9055;

const _dpcEventsList = 0xd212;
const _dpcCompressSmall = 0xd226;
const _dpcEnableCorrectFileSize = 0xd227;
const _dpcUnknownD22b = 0xd22b;
const _dpcResizeRate = 0xd22e;
const _dpcStorageId = 0xd244;
const _dpcFilteredObjectCount = 0xd620;
const _dpcFilteredObjectHandles = 0xd621;
const _dpcCameraState = 0xdf00;
const _dpcClientState = 0xdf01;
const _dpcRemoteVersion = 0xdf24;
const _dpcRemoteGetObjectVersion = 0xdf25;
const _dpcRemotePhotoViewExVersion = 0xdf28;

const _fujiWaitForAccess = 0;
const _fujiRemoteAccess = 6;
const _fujiModeRemoteImgViewXapp = 20;
const _fujiMaxPartialObject = 0x100000;

const _ocInitiateCapture = 0x100e;
const _ocTerminateOpenCapture = 0x1018;
const _ocInitiateOpenCapture = 0x101c;
const _ocFujiGetPropertyDescriptors = 0x902b;
const _dpcUnknownDf2a = 0xdf2a;
const _fujiModeRemoteLiveViewXapp = 22;
const _fujiEventIpPort = 55741;
const _fujiLiveviewIpPort = 55742;
const _liveviewHeader = 18;

const _rcOk = 0x2001;
const _rcSessionAlreadyOpened = 0x201e;

/// fuji-cam-wifi-tool capabilities.hpp.
abstract final class ExposureProp {
  static const aperture = 0x5007;
  static const exposureCompensation = 0x5010;
  static const iso = 0xd02a;
  static const shutterSpeed = 0xd240;
}

/// Relative steps (fuji-cam-wifi-tool message.hpp): one u32 parameter, 1 = up, 0 = down.
enum ExposureStep {
  shutterSpeed(0x902c),
  aperture(0x902d),
  exposureCompensation(0x902e);

  const ExposureStep(this.code);
  final int code;
}

class RemoteExposure {
  const RemoteExposure({
    this.iso,
    this.isoAuto = false,
    this.shutterSpeed,
    this.aperture,
    this.exposureCompensation,
  });
  final int? iso;
  final bool isoAuto;

  /// Seconds as text, e.g. "1/250" or "2".
  final String? shutterSpeed;
  final double? aperture;

  /// EV, e.g. -0.7.
  final double? exposureCompensation;
}

/// fuji-cam-wifi-tool settings.cpp to_string(...) for each property.
RemoteExposure decodeExposure(Map<int, int> events) {
  int? iso;
  var isoAuto = false;
  final rawIso = events[ExposureProp.iso];
  if (rawIso != null && rawIso != 0xffffffff) {
    iso = rawIso & 0x00ffffff;
    isoAuto = rawIso & 0x80000000 != 0;
  }
  String? shutter;
  final ss = events[ExposureProp.shutterSpeed];
  if (ss != null && ss != 0xffffffff) {
    final n = ((ss & 0x0fffffff) / 1000 * 10).round() / 10;
    final text = n == n.roundToDouble() ? n.toInt().toString() : n.toString();
    shutter = ss & 0x80000000 != 0 ? '1/$text' : text;
  }
  double? aperture;
  final f = events[ExposureProp.aperture];
  if (f != null && f != 0xffff && f != 0) aperture = f / 100;
  double? ev;
  final rawEv = events[ExposureProp.exposureCompensation];
  // Standard PTP ExposureBiasCompensation: int16 in 0.001 EV.
  if (rawEv != null) ev = ((rawEv & 0xffff).toSigned(16) / 100).round() / 10;
  return RemoteExposure(
    iso: iso,
    isoAuto: isoAuto,
    shutterSpeed: shutter,
    aperture: aperture,
    exposureCompensation: ev,
  );
}

/// EXIF Orientation (IFD0 tag 0x0112) from the start of a JPEG, 1 when absent. The camera's
/// thumbnail and resized copy are never rotated and carry no tag, so the original's head is read.
/// Layout per the EXIF 2.3 / TIFF 6.0 specifications.
int jpegOrientation(Uint8List head) {
  if (head.length < 4 || head[0] != 0xff || head[1] != 0xd8) return 1;
  final d = ByteData.sublistView(head);
  var at = 2;
  while (at + 4 <= head.length && head[at] == 0xff) {
    final marker = head[at + 1];
    final len = d.getUint16(at + 2);
    if (marker == 0xe1 &&
        at + 10 <= head.length &&
        latin1.decode(head.sublist(at + 4, at + 10)) == 'Exif\x00\x00') {
      final tiff = at + 10;
      if (tiff + 8 > head.length) return 1;
      final e = head[tiff] == 0x49 ? Endian.little : Endian.big;
      final ifd = tiff + d.getUint32(tiff + 4, e);
      if (ifd + 2 > head.length) return 1;
      final count = d.getUint16(ifd, e);
      for (var i = 0; i < count && ifd + 14 + i * 12 <= head.length; i++) {
        final entry = ifd + 2 + i * 12;
        if (d.getUint16(entry, e) == 0x0112) return d.getUint16(entry + 8, e);
      }
      return 1;
    }
    at += 2 + len;
  }
  return 1;
}

/// Clockwise quarter turns that make an image with this EXIF orientation upright.
int quarterTurns(int orientation) => switch (orientation) {
  3 => 2,
  6 => 1,
  8 => 3,
  _ => 0,
};

/// Pixel size from a JPEG's SOF marker, null when not found.
({int width, int height})? jpegSize(Uint8List b) {
  if (b.length < 4 || b[0] != 0xff || b[1] != 0xd8) return null;
  var at = 2;
  while (at + 9 <= b.length && b[at] == 0xff) {
    final marker = b[at + 1];
    // SOF0..SOF15, except DHT (C4), JPG (C8) and DAC (CC).
    if (marker >= 0xc0 && marker <= 0xcf && marker != 0xc4 && marker != 0xc8 && marker != 0xcc) {
      return (height: b[at + 5] << 8 | b[at + 6], width: b[at + 7] << 8 | b[at + 8]);
    }
    at += 2 + (b[at + 2] << 8 | b[at + 3]);
  }
  return null;
}

/// [turns] for these bytes, or 0 when a sideways turn is asked for but the pixels are already
/// taller than wide (a copy the camera rotated itself): never turn an upright portrait sideways.
///
/// Bytes that carry their own EXIF orientation (the original, and the camera's resized copy) are
/// already turned by the image decoder, so they get no extra turn: turning them again showed
/// portrait photos landscape in the viewer (2026-12-07). Thumbnails carry no tag.
int uprightTurns(Uint8List jpeg, int turns) {
  if (jpegOrientation(jpeg) != 1) return 0;
  if (turns.isEven) return turns;
  final s = jpegSize(jpeg);
  return s != null && s.height > s.width ? 0 : turns;
}

/// Live-view frames: 18-byte header whose first u32 is the total length, then a JPEG.
({List<Uint8List> frames, Uint8List rest}) splitFrames(Uint8List buf) {
  final frames = <Uint8List>[];
  var at = 0;
  while (buf.length - at >= _liveviewHeader) {
    final len = ByteData.sublistView(buf, at).getUint32(0, Endian.little);
    if (len < _liveviewHeader) {
      return (frames: frames, rest: Uint8List(0)); // lost sync
    }
    if (buf.length - at < len) break;
    frames.add(Uint8List.sublistView(buf, at + _liveviewHeader, at + len));
    at += len;
  }
  return (frames: frames, rest: Uint8List.sublistView(buf, at));
}

/// Fuji's 82-byte init packet (libfuji struct FujiInitPacket).
Uint8List initPacket(String clientName) {
  final p = ByteData(0x52);
  p.setUint32(0, 0x52, Endian.little);
  p.setUint32(4, _initCommandReq, Endian.little);
  p.setUint32(8, _fujiProtocolVersion, Endian.little);
  for (var i = 0; i < _fujiGuid.length; i++) {
    p.setUint32(12 + i * 4, _fujiGuid[i], Endian.little);
  }
  // 54-byte UTF-16LE name, NUL-terminated (26 characters max).
  final name = clientName.length > 26 ? clientName.substring(0, 26) : clientName;
  for (var i = 0; i < name.length; i++) {
    p.setUint16(28 + i * 2, name.codeUnitAt(i), Endian.little);
  }
  return p.buffer.asUint8List();
}

/// One USB-style container (libpict PTP_IP_USB).
Uint8List container(int type, int code, int tid, [Uint8List? payload]) {
  final body = payload ?? Uint8List(0);
  final b = ByteData(12 + body.length);
  b.setUint32(0, 12 + body.length, Endian.little);
  b.setUint16(4, type, Endian.little);
  b.setUint16(6, code, Endian.little);
  b.setUint32(8, tid, Endian.little);
  final out = b.buffer.asUint8List();
  out.setRange(12, out.length, body);
  return out;
}

/// Event list (GetDevicePropValue 0xD212): u16 count, then (u16 code, u32 value).
Map<int, int> parseEvents(Uint8List d) {
  final events = <int, int>{};
  if (d.length < 2) return events;
  final b = ByteData.sublistView(d);
  final n = b.getUint16(0, Endian.little);
  for (var i = 0; i < n && 2 + i * 6 + 6 <= d.length; i++) {
    events[b.getUint16(2 + i * 6, Endian.little)] = b.getUint32(4 + i * 6, Endian.little);
  }
  return events;
}

class FujiWifiPhoto {
  const FujiWifiPhoto({required this.handle, required this.name, required this.size, this.captureDate});
  final int handle;
  final String name;
  final int size;
  final DateTime? captureDate;

  bool get isJpeg => name.toLowerCase().endsWith('.jpg') || name.toLowerCase().endsWith('.jpeg');
}

class PtpError implements Exception {
  PtpError(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Thrown when a queued low-priority thumbnail job is cancelled or scrolled out of view.
class CancelledPtpJob implements Exception {
  const CancelledPtpJob();
}

String _utf16(Uint8List b) {
  final units = <int>[];
  for (var i = 0; i + 1 < b.length; i += 2) {
    final u = b[i] | b[i + 1] << 8;
    if (u == 0) break;
    units.add(u);
  }
  return String.fromCharCodes(units).trim();
}

/// PTP string: u8 character count (including NUL), then UTF-16LE.
({String value, int next}) _ptpString(Uint8List buf, int offset) {
  if (offset >= buf.length) return (value: '', next: offset);
  final end = (offset + 1 + buf[offset] * 2).clamp(0, buf.length);
  return (value: _utf16(Uint8List.sublistView(buf, offset + 1, end)), next: end);
}

DateTime? _ptpDate(String raw) {
  final m = RegExp(r'^(\d{4})(\d{2})(\d{2})T(\d{2})(\d{2})(\d{2})').firstMatch(raw);
  if (m == null) return null;
  final v = [for (var i = 1; i <= 6; i++) int.parse(m.group(i)!)];
  return DateTime(v[0], v[1], v[2], v[3], v[4], v[5]);
}

Uint8List _u16(int v) => (ByteData(2)..setUint16(0, v, Endian.little)).buffer.asUint8List();
Uint8List _u32(int v) => (ByteData(4)..setUint32(0, v & 0xffffffff, Endian.little)).buffer.asUint8List();

/// ptp_parse_prop_value: value of a 1, 2 or 4 byte property, -1 when empty.
int _propValue(Uint8List d) {
  final b = ByteData.sublistView(d);
  if (d.length >= 4) return b.getUint32(0, Endian.little);
  if (d.length >= 2) return b.getUint16(0, Endian.little);
  return d.isEmpty ? -1 : d[0];
}

String _hex(Uint8List b) {
  final s = b.take(64).map((x) => x.toRadixString(16).padLeft(2, '0')).join();
  return b.length > 64 ? '$s…' : s;
}

/// Reads whole length-prefixed packets from the socket.
class _PacketReader {
  _PacketReader(Socket socket, {required void Function(PtpError) onClosed}) : _onClosed = onClosed {
    _sub = socket.listen(
      (chunk) {
        _buf.add(chunk);
        _drain();
      },
      onError: (Object e) {
        _failAll(PtpError('Wi-Fi error: $e'));
        onClosed(_closed!);
      },
      onDone: () {
        _failAll(PtpError('Camera closed the Wi-Fi connection.'));
        onClosed(_closed!);
      },
      cancelOnError: true,
    );
  }

  late final StreamSubscription<Uint8List> _sub;
  final void Function(PtpError) _onClosed;
  final _buf = BytesBuilder(copy: false);
  final _waiters = Queue<Completer<Uint8List>>();
  PtpError? _closed;

  void _drain() {
    while (_waiters.isNotEmpty && _buf.length >= 4) {
      final bytes = _buf.toBytes();
      final len = ByteData.sublistView(bytes).getUint32(0, Endian.little);
      if (len < 8) return _failAll(PtpError('Invalid packet length: $len'));
      if (bytes.length < len) return;
      _buf.clear();
      if (bytes.length > len) _buf.add(Uint8List.sublistView(bytes, len));
      _waiters.removeFirst().complete(Uint8List.sublistView(bytes, 0, len));
    }
  }

  bool get isClosed => _closed != null;

  void _failAll(PtpError e) {
    _closed ??= e;
    while (_waiters.isNotEmpty) {
      _waiters.removeFirst().completeError(e);
    }
  }

  Future<Uint8List> next(Duration timeout) {
    if (_closed != null) return Future.error(_closed!);
    final c = Completer<Uint8List>();
    _waiters.add(c);
    _drain();
    return c.future.timeout(
      timeout,
      onTimeout: () {
        _waiters.remove(c);
        throw PtpError('Camera did not answer within ${timeout.inSeconds} s.');
      },
    );
  }

  void cancel() => _sub.cancel();

  /// Gives up on a session the camera stopped answering: fails every waiter and reports it closed.
  void abort(PtpError e) {
    _failAll(e);
    _sub.cancel();
    _onClosed(e);
  }
}

typedef _Response = ({int code, List<int> params, Uint8List data});

class FujiPtpIpClient {
  /// `log` receives a hex trace of every packet (first 64 bytes only).
  /// `onClosed` runs once when the camera drops the command connection (not on [disconnect]).
  /// `note` receives the few lines worth showing the user (failed steps, dropped sockets).
  FujiPtpIpClient({
    void Function(String)? log,
    void Function(String)? note,
    void Function(String why)? onClosed,
  }) : _log = log ?? ((_) {}),
       _note = note ?? ((_) {}),
       _onClosed = onClosed ?? ((_) {});

  final void Function(String) _log;
  final void Function(String) _note;
  final void Function(String) _onClosed;

  /// When the last live-view frame arrived (remote mode), for a stalled-stream watchdog.
  DateTime? lastFrameAt;
  Socket? _socket;
  _PacketReader? _reader;
  int _transaction = 0;
  final _highJobs = Queue<({Future<void> Function() run, bool Function()? shouldRun})>();
  final _lowJobs =
      <
        ({
          int Function() order,
          Future<void> Function() run,
          bool Function()? shouldRun,
          void Function() cancel,
        })
      >[];
  var _draining = false;
  List<int> _handles = [];
  bool handlesNewestFirst = false;
  final _infoCache = <int, FujiWifiPhoto>{};
  int _cameraState = -1;
  int _remoteVersion = -1;
  String cameraName = 'Camera';

  ({int openTid, List<Socket> sockets})? _remote;
  final _frames = StreamController<Uint8List>.broadcast();

  bool get connected => _socket != null;
  bool get remoteActive => _remote != null;

  /// From the moment remote mode is asked for until it is off again: background gallery work
  /// (thumbnails, dates, orientation) is refused, so none of it reaches a camera in live view.
  bool get galleryPaused => _galleryPaused;
  bool _galleryPaused = false;

  /// Live-view JPEGs while remote mode is on.
  Stream<Uint8List> get frames => _frames.stream;

  /// Cancels all pending low-priority jobs (e.g. off-screen grid thumbnails before switching modes).
  void cancelLowPriority() {
    while (_lowJobs.isNotEmpty) {
      _lowJobs.removeLast().cancel();
    }
  }

  Future<T> _enqueue<T>(
    Future<T> Function() job, {
    bool priority = true,
    int Function()? order,
    bool Function()? shouldRun,
  }) {
    if (!priority && _galleryPaused) {
      return Future.error(const CancelledPtpJob());
    }
    final c = Completer<T>();
    Future<void> exec() async {
      if (shouldRun != null && !shouldRun()) {
        if (!c.isCompleted) c.completeError(const CancelledPtpJob());
        return;
      }
      try {
        final v = await job();
        if (!c.isCompleted) c.complete(v);
      } catch (e, s) {
        if (!c.isCompleted) c.completeError(e, s);
      }
    }

    if (priority) {
      _highJobs.addLast((run: exec, shouldRun: shouldRun));
    } else {
      _lowJobs.add((
        order: order ?? () => 0,
        run: exec,
        shouldRun: shouldRun,
        cancel: () {
          if (!c.isCompleted) c.completeError(const CancelledPtpJob());
        },
      ));
    }
    _pump();
    return c.future;
  }

  void _pump() {
    if (_draining) return;
    _draining = true;
    Future<void>(() async {
      try {
        while (_highJobs.isNotEmpty || _lowJobs.isNotEmpty) {
          if (_highJobs.isNotEmpty) {
            await _highJobs.removeFirst().run();
          } else if (_galleryPaused) {
            cancelLowPriority();
          } else {
            // Drop scrolled-off jobs first, then run the lowest `order` (topmost/newest visible).
            for (var i = _lowJobs.length - 1; i >= 0; i--) {
              final j = _lowJobs[i];
              if (j.shouldRun != null && !j.shouldRun!()) {
                _lowJobs.removeAt(i).cancel();
              }
            }
            if (_lowJobs.isEmpty) continue;
            var bestIdx = 0;
            var bestOrder = _lowJobs[0].order();
            for (var i = 1; i < _lowJobs.length; i++) {
              final o = _lowJobs[i].order();
              if (o < bestOrder) {
                bestOrder = o;
                bestIdx = i;
              }
            }
            await _lowJobs.removeAt(bestIdx).run();
          }
        }
      } finally {
        _draining = false;
        if (_highJobs.isNotEmpty || _lowJobs.isNotEmpty) _pump();
      }
    });
  }

  /// `clientName` must be the name this app registered with the camera over Bluetooth: the camera
  /// waits for that device (libfuji uses one client name for both).
  /// The connect in progress: a second call waits for it instead of opening a rival socket (two
  /// connects closed each other's sockets forever, 2026-12-07).
  Future<void>? _connecting;

  Future<void> connect({
    String host = fujiPtpIp,
    int port = fujiCmdPort,
    String clientName = 'FujiConnect',
    List<int> retryDelaysMs = const [0, 1000, 2000, 4000, 4000],
  }) {
    final running = _connecting;
    if (running != null) return running;
    final f = _connect(host, port, clientName, retryDelaysMs);
    _connecting = f;
    return f.whenComplete(() => _connecting = null);
  }

  Future<void> _connect(String host, int port, String clientName, List<int> retryDelaysMs) async {
    _handles = [];
    handlesNewestFirst = false;
    _infoCache.clear();
    // Fuji Bridge: the camera often drops or ignores the first init; send it again on a new
    // socket. Verified on an X-T30 III: the retry is acked.
    for (var attempt = 0; ; attempt++) {
      await disconnect();
      await Future<void>.delayed(Duration(milliseconds: retryDelaysMs[attempt]));
      try {
        await _open(host, port);
        await _handshake(clientName);
        break;
      } catch (e) {
        _note('init attempt ${attempt + 1} failed: $e');
        if (attempt == retryDelaysMs.length - 1) {
          await disconnect();
          rethrow;
        }
      }
    }
    try {
      await Future<void>.delayed(const Duration(milliseconds: 50)); // libfuji: 50 ms before OpenSession
      await _setup();
    } catch (e) {
      _note('setup failed: $e');
      await disconnect();
      rethrow;
    }
  }

  Future<void> _open(String host, int port) async {
    final s = await Socket.connect(host, port, timeout: const Duration(seconds: 5));
    s.setOption(SocketOption.tcpNoDelay, true);
    // A reset by the camera also fails the write side's `done`; the reader already reports it.
    s.done.ignore();
    _socket = s;
    _reader = _PacketReader(
      s,
      onClosed: (e) {
        if (!identical(_socket, s)) {
          return; // an old socket we already replaced or closed
        }
        // During connect the camera often closes a first try; connect retries on its own.
        if (_connecting != null) return;
        _socket = null;
        _reader = null;
        _closeRemoteSockets();
        _galleryPaused = false;
        cancelLowPriority();
        s.destroy();
        _onClosed(e.message);
      },
    );
  }

  Future<void> disconnect() async {
    _galleryPaused = false;
    cancelLowPriority();
    _closeRemoteSockets();
    final s = _socket;
    _socket = null;
    _reader?.cancel();
    _reader = null;
    if (s == null) return;
    try {
      // libfuji goodbye packet.
      s.add([0x08, 0x00, 0x00, 0x00, 0xff, 0xff, 0xff, 0xff]);
      await s.flush().timeout(const Duration(milliseconds: 500));
    } catch (_) {}
    s.destroy();
  }

  Future<void> _handshake(String clientName) async {
    final pkt = initPacket(clientName);
    _log('→ init ${_hex(pkt)}');
    _socket!.add(pkt);
    // Acked within ~50 ms when accepted; a silent camera gets a fresh socket and init.
    final resp = await _reader!.next(const Duration(seconds: 8));
    _log('← init ${_hex(resp)}');
    final type = ByteData.sublistView(resp).getUint32(4, Endian.little);
    if (type != _initCommandAck) {
      throw PtpError('Camera refused the connection (type $type).');
    }
    if (resp.length > 28) {
      final name = _utf16(Uint8List.sublistView(resp, 28));
      if (name.isNotEmpty) cameraName = name;
    }
  }

  Future<_Response> _send(
    int code, [
    List<int> params = const [],
    Uint8List? out,
    Duration timeout = const Duration(seconds: 10),
  ]) async {
    final socket = _socket;
    final reader = _reader;
    if (socket == null || reader == null) throw PtpError('Not connected.');
    // libfuji: OpenSession always uses transaction 1.
    final tid = code == _ocOpenSession ? (_transaction = 1) : ++_transaction;
    final payload = BytesBuilder();
    for (final p in params) {
      payload.add(_u32(p));
    }
    final cmd = container(_typeCommand, code, tid, payload.toBytes());
    _log('→ ${_hex(cmd)}');
    socket.add(cmd);
    if (out != null) {
      final data = container(_typeData, code, tid, out);
      _log('→ ${_hex(data)}');
      socket.add(data);
    }
    final chunks = BytesBuilder(copy: false);
    for (;;) {
      final Uint8List pkt;
      try {
        pkt = await reader.next(timeout);
      } on PtpError catch (e) {
        // A camera that skips one answer answers nothing after it (2026-12-07: thumbnails stopped,
        // remote start timed out). Drop the session so it is reopened instead of left stuck.
        if (identical(_reader, reader) && !reader.isClosed) {
          reader.abort(PtpError('Camera stopped answering (${e.message}); reconnecting.'));
        }
        rethrow;
      }
      final b = ByteData.sublistView(pkt);
      if (pkt.length == 8 && b.getUint32(4, Endian.little) == 0xffffffff) {
        throw PtpError('Camera ended the session.');
      }
      final type = b.getUint16(4, Endian.little);
      // A late reply to an earlier request that timed out: drop it, or every answer after it would
      // belong to the previous request (looks like the camera keeps failing or disconnecting).
      final pktTid = pkt.length >= 12 ? b.getUint32(8, Endian.little) : tid;
      if ((type == _typeData || type == _typeResponse) && pktTid != 0 && pktTid < tid) {
        _log('← stale (tid $pktTid, want $tid) ${_hex(pkt)}');
        continue;
      }
      if (type == _typeData) {
        _log('← data ${pkt.length - 12} B');
        chunks.add(Uint8List.sublistView(pkt, 12));
      } else if (type == _typeResponse) {
        _log('← ${_hex(pkt)}');
        final rp = <int>[for (var o = 12; o + 4 <= pkt.length; o += 4) b.getUint32(o, Endian.little)];
        return (code: b.getUint16(6, Endian.little), params: rp, data: chunks.toBytes());
      } else {
        _log('← ? ${_hex(pkt)}');
      }
    }
  }

  Future<_Response> _check(
    int code, [
    List<int> params = const [],
    Uint8List? out,
    Duration timeout = const Duration(seconds: 10),
  ]) async {
    var res = await _send(code, params, out, timeout);
    // PTP Device_Busy: retry later. Seen on 0x9050 right after opening a session (2026-12-07).
    for (var i = 0; res.code == _rcDeviceBusy && i < 20; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 250));
      res = await _send(code, params, out, timeout);
    }
    if (res.code != _rcOk) {
      final args = params.map((p) => '0x${p.toRadixString(16)}').join(', ');
      throw PtpError('0x${code.toRadixString(16)}($args) failed: 0x${res.code.toRadixString(16)}');
    }
    return res;
  }

  Future<Uint8List> _getProp(int prop) async => (await _check(_ocGetDevicePropValue, [prop])).data;

  Future<void> _setProp16(int prop, int v, [Duration t = const Duration(seconds: 10)]) async {
    await _check(_ocSetDevicePropValue, [prop], _u16(v), t);
  }

  // Sent before every partial read, as the web bridge does: a GetPartialObject without a fresh
  // D226 right before it was never answered by the X-T30 III and hung the session (2026-12-07:
  // DSCF0998.JPG read after the set, DSCF0997.JPG read with the set skipped and hung).
  Future<void> _ensureCompressSmall(int v) => _setProp16(_dpcCompressSmall, v);

  Future<void> _setProp32(int prop, int v) => _check(_ocSetDevicePropValue, [prop], _u32(v));

  /// fuji_get_events: camera state.
  Future<Map<int, int>> _pollEvents() async {
    final events = parseEvents(await _getProp(_dpcEventsList));
    _cameraState = events[_dpcCameraState] ?? _cameraState;
    return events;
  }

  /// fuji_setup, after the handshake. Only the XApp flow (Wi-Fi started over Bluetooth).
  Future<void> _setup() async {
    final open = await _send(_ocOpenSession, [1]);
    if (open.code != _rcOk && open.code != _rcSessionAlreadyOpened) {
      throw PtpError('OpenSession failed: 0x${open.code.toRadixString(16)}');
    }
    _cameraState = -1;
    await _pollEvents();
    // "Press OK to allow access": wait up to a minute for the user.
    for (var i = 0; i < 600 && _cameraState <= _fujiWaitForAccess; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await _pollEvents();
    }
    if (_cameraState <= _fujiWaitForAccess) {
      throw PtpError('The camera did not allow access. Press OK on the camera and try again.');
    }
    await _getProp(_dpcRemoteGetObjectVersion);
    _remoteVersion = _propValue(await _getProp(_dpcRemoteVersion));
    _note('camera state $_cameraState, remote version 0x${_remoteVersion.toRadixString(16)}');
    // libfuji shim: old remote versions use the classic flow, which this app does not port.
    if (_remoteVersion != -1 && _remoteVersion < 0x20007) {
      throw PtpError('This camera uses an older Wi-Fi mode that the app does not support yet.');
    }
    // fuji_config_init_mode. Newer cameras may show a Yes/No dialog; allow a minute.
    await _setProp16(_dpcClientState, _fujiModeRemoteImgViewXapp, const Duration(seconds: 60));
    await _pollEvents();
    await _configXAppGallery();
    _note('${_handles.length} photos on the card');
  }

  /// fuji_xapp_config_gallery + fuji_xapp_config_card.
  Future<void> _configXAppGallery() async {
    final ver = _propValue(await _getProp(_dpcRemotePhotoViewExVersion));
    await _setProp32(_dpcRemotePhotoViewExVersion, ver);
    await _setProp16(_dpcCompressSmall, 0);
    await _setProp16(_dpcEnableCorrectFileSize, 0);
    await _send(_ocGetDevicePropValue, [_dpcStorageId]);

    final preview = await _send(_ocFujiGetPreviewObjectInfo, [0x10000001]);
    if (preview.code != _rcOk) return; // 0x2013: no card inserted
    await _check(_ocFujiGetPreviewThumb, [0x10000001]);
    await _check(_ocFujiGetFilterProps);
    await _getProp(_dpcUnknownD22b);
    await _check(_ocFujiGetImageImportDates, [0, 30000]);
    await _getProp(_dpcFilteredObjectCount);

    // u32 count, then u32 handles.
    final d = await _getProp(_dpcFilteredObjectHandles);
    final b = ByteData.sublistView(d);
    final n = d.length >= 4 ? b.getUint32(0, Endian.little) : 0;
    _handles = [for (var i = 0; i < n && 8 + i * 4 <= d.length; i++) b.getUint32(4 + i * 4, Endian.little)];
    handlesNewestFirst = false;
    if (_handles.length >= 2) {
      try {
        final first = await _getObjectInfo(_handles.first);
        final last = await _getObjectInfo(_handles.last);
        if (first.captureDate != null &&
            last.captureDate != null &&
            first.captureDate!.isAfter(last.captureDate!)) {
          handlesNewestFirst = true;
        }
      } catch (_) {}
    }
  }

  Future<FujiWifiPhoto> _getObjectInfo(int handle) async {
    final cached = _infoCache[handle];
    if (cached != null) return cached;
    final data = (await _check(_ocGetObjectInfo, [handle])).data;
    if (data.length < 53) {
      throw PtpError('Object info for 0x${handle.toRadixString(16)} is too short.');
    }
    // PTP ObjectInfo: compressed size at 8, filename string at 52, then capture date.
    final filename = _ptpString(data, 52);
    final capture = _ptpString(data, filename.next);
    final info = FujiWifiPhoto(
      handle: handle,
      name: filename.value.isEmpty ? 'DSCF${handle.toRadixString(16)}.JPG' : filename.value,
      size: ByteData.sublistView(data).getUint32(8, Endian.little),
      captureDate: _ptpDate(capture.value),
    );
    _infoCache[handle] = info;
    return info;
  }

  /// Handles in the camera's order.
  List<int> get handles => List.unmodifiable(_handles);

  FujiWifiPhoto? cachedInfo(int handle) => _infoCache[handle];

  Future<FujiWifiPhoto> photoInfo(
    int handle, {
    bool priority = true,
    int Function()? order,
    bool Function()? shouldRun,
  }) => _enqueue(() => _getObjectInfo(handle), priority: priority, order: order, shouldRun: shouldRun);

  /// Fetches the camera's 160x120 thumbnail and its ObjectInfo in one low-priority roundtrip.
  Future<({Uint8List bytes, FujiWifiPhoto info})> getThumbWithInfo(
    int handle, {
    int Function()? order,
    bool Function()? shouldRun,
  }) => _enqueue(
    () async {
      // libfuji: GetThumb blocks forever on newer cameras unless GetObjectInfo came first, so send
      // it now even when the info is cached (verified on an X-T30 III).
      _infoCache.remove(handle);
      final info = await _getObjectInfo(handle);
      final bytes = (await _check(_ocGetThumb, [handle])).data;
      return (bytes: bytes, info: info);
    },
    priority: false,
    order: order,
    shouldRun: shouldRun,
  );

  Future<Uint8List> getThumb(int handle) async => (await getThumbWithInfo(handle)).bytes;

  /// Set after a partial read for orientation/EXIF went unanswered: those reads stop for the rest
  /// of this client's life, so a portrait-rotation nicety cannot keep killing the session.
  /// ponytail: lifetime flag; clear it on a fresh connect once a trace shows two reads answered.
  bool _headReadsStall = false;

  /// True once header reads are off; orientations read after that are only a fallback (1).
  bool get headReadsOff => _headReadsStall;

  /// First bytes of the original, in the order getPhoto uses (verified: many reads answered):
  /// D226 = 2, an uncached GetObjectInfo for this handle, then GetPartialObject. Every session on
  /// 2026-12-07 answered the first head read and never the second when the info came from cache.
  Future<Uint8List?> _readHead(int handle, int length) async {
    await _ensureCompressSmall(2); // 2: the original bytes
    _infoCache.remove(handle);
    final info = await _getObjectInfo(handle);
    if (!info.isJpeg) {
      _log('head 0x${handle.toRadixString(16)}: skipped ${info.name}');
      return null;
    }
    _log('head 0x${handle.toRadixString(16)}: reading ${info.name}');
    try {
      return (await _check(_ocGetPartialObject, [handle, 0, length])).data;
    } on PtpError catch (e) {
      if (e.message.contains('did not answer')) {
        _headReadsStall = true;
        _note('Camera stalled on a photo header read; orientation and EXIF reads are off.');
      }
      rethrow;
    }
  }

  /// EXIF orientation of the original, from its first 4 KB (the web bridge's size). [saved] looks the
  /// photo up in orientations remembered from earlier sessions, so a known photo costs no request.
  Future<int> getOrientation(
    int handle, {
    bool priority = true,
    int Function()? order,
    bool Function()? shouldRun,
    int? Function(FujiWifiPhoto info)? saved,
  }) {
    final known = _infoCache[handle];
    if (known != null && !known.isJpeg) return Future.value(1);
    final hit = known == null ? null : saved?.call(known);
    if (hit != null) return Future.value(hit);
    if (_headReadsStall) return Future.value(1);
    return _enqueue(
      () async {
        // The thumbnail job just before this one usually cached the info.
        final info = _infoCache[handle];
        final hit = info == null ? null : saved?.call(info);
        if (hit != null) return hit;
        if (_headReadsStall) return 1;
        final data = await _readHead(handle, 4096);
        final o = data == null ? 1 : jpegOrientation(data);
        _log('orientation 0x${handle.toRadixString(16)}: $o');
        return o;
      },
      priority: priority,
      order: order,
      shouldRun: shouldRun,
    );
  }

  /// EXIF metadata (ISO, aperture, shutter, focal length, camera, lens) from the first 32 KB.
  Future<PhotoExif> getExif(int handle) => _enqueue(() async {
    if (_headReadsStall) return const PhotoExif();
    final data = await _readHead(handle, 32768);
    return data == null ? const PhotoExif() : parseJpegExif(data);
  });

  /// A copy resized by the camera itself (Fuji Bridge): D22E = 0 (XS), D227 = 1, D226 = 1, length
  /// from GetObjectPropValue(0xD802); reading stops at the JPEG end marker.
  Future<Uint8List> getResized(int handle) => _enqueue(() async {
    await _setProp16(_dpcResizeRate, 0);
    await _setProp16(_dpcEnableCorrectFileSize, 1);
    await _setProp16(_dpcCompressSmall, 1);
    try {
      _infoCache.remove(handle);
      var size = (await _getObjectInfo(handle)).size;
      _infoCache.remove(handle); // that size belongs to the resized copy
      final r = await _send(_ocGetObjectPropValue, [handle, _opcCompressedObjectSize]);
      if (r.code == _rcOk && r.data.length >= 4) {
        final resized = ByteData.sublistView(r.data).getUint32(0, Endian.little);
        if (resized > 0 && resized < size) size = resized;
      }
      final parts = BytesBuilder(copy: false);
      var read = 0;
      while (read < size) {
        final want = (size - read).clamp(0, _fujiMaxPartialObject);
        final data = (await _check(
          _ocGetPartialObject,
          [handle, read, want],
          null,
          const Duration(seconds: 30),
        )).data;
        if (data.isEmpty) break;
        parts.add(data);
        read += data.length;
        if (data.length < want && data[data.length - 2] == 0xff && data.last == 0xd9) {
          break;
        }
      }
      final jpeg = parts.toBytes();
      var eoi = -1;
      for (var i = jpeg.length - 2; i >= 0; i--) {
        if (jpeg[i] == 0xff && jpeg[i + 1] == 0xd9) {
          eoi = i;
          break;
        }
      }
      if (jpeg.length < 2 || jpeg[0] != 0xff || jpeg[1] != 0xd8 || eoi < 0) {
        throw PtpError('Resized copy is not a whole JPEG.');
      }
      return Uint8List.sublistView(jpeg, 0, eoi + 2);
    } finally {
      await _setProp16(_dpcCompressSmall, 2).catchError((_) {});
      await _setProp16(_dpcEnableCorrectFileSize, 0).catchError((_) {});
    }
  });

  /// fuji_download_file_ex: the original, GetPartialObject in 1 MiB chunks.
  Future<Uint8List> getPhoto(int handle, {void Function(int read, int size)? progress}) => _enqueue(() async {
    await _ensureCompressSmall(2); // 2: not compressed for phones
    _infoCache.remove(handle); // the size depends on the setting above
    final size = (await _getObjectInfo(handle)).size;
    final parts = BytesBuilder(copy: false);
    var read = 0;
    while (read < size) {
      final want = (size - read).clamp(0, _fujiMaxPartialObject);
      final data = (await _check(
        _ocGetPartialObject,
        [handle, read, want],
        null,
        const Duration(seconds: 60),
      )).data;
      if (data.isEmpty) throw PtpError('Camera sent an empty chunk.');
      parts.add(data);
      read += data.length;
      progress?.call(read, size);
    }
    return parts.toBytes();
  });

  void _closeRemoteSockets() {
    for (final s in _remote?.sockets ?? const <Socket>[]) {
      s.destroy();
    }
    _remote = null;
  }

  /// fuji_config_liveview (XApp transport): remote mode, open capture, event and live-view sockets.
  Future<void> startRemote() async {
    _galleryPaused = true;
    cancelLowPriority();
    try {
      await _startRemote();
    } catch (e) {
      _note('remote start failed: $e');
      // A half-done switch leaves the camera in live-view mode, where it refuses every gallery
      // request with 0x2009 (log 2026-12-07): put it back before the gallery resumes.
      _closeRemoteSockets();
      if (connected) {
        await _enqueue(_backToGallery).catchError((Object e2) => _note('back to gallery failed: $e2'));
      }
      _galleryPaused = false;
      rethrow;
    }
  }

  Future<void> _startRemote() {
    return _enqueue(() async {
      if (_remote != null) return;
      final host = _socket?.remoteAddress.address ?? fujiPtpIp;
      await _setProp16(_dpcCameraState, _fujiRemoteAccess);
      await _setProp16(_dpcClientState, _fujiModeRemoteLiveViewXapp, const Duration(seconds: 30));
      final df2a = _propValue(await _getProp(_dpcUnknownDf2a));
      await _setProp32(_dpcUnknownDf2a, df2a);
      if (_remoteVersion == -1) {
        _remote = (openTid: 0, sockets: const []);
        return;
      }
      await _send(_ocFujiGetPropertyDescriptors);
      final openTid = _transaction + 1;
      await _check(_ocInitiateOpenCapture, [0, 0], null, const Duration(seconds: 30));
      await _pollEvents();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      final sockets = await Future.wait([
        for (final port in [_fujiEventIpPort, _fujiLiveviewIpPort])
          Socket.connect(host, port, timeout: const Duration(seconds: 5)),
      ]);
      for (final r in sockets) {
        r.done.ignore();
      }
      _remote = (openTid: openTid, sockets: sockets);
      // Event socket: kept open and drained, as libfuji does not read it either.
      sockets[0].listen(
        (_) {},
        onError: (Object e) => _note('event socket: $e'),
        onDone: () {
          if (_remote != null) _note('event socket closed by the camera');
        },
      );
      var pending = Uint8List(0);
      lastFrameAt = DateTime.now();
      sockets[1].listen(
        (d) {
          final joined = Uint8List(pending.length + d.length)
            ..setAll(0, pending)
            ..setAll(pending.length, d);
          final r = splitFrames(joined);
          pending = Uint8List.fromList(r.rest);
          if (r.frames.isNotEmpty && _remote != null) {
            lastFrameAt = DateTime.now();
            _frames.add(r.frames.last);
          }
        },
        onError: (Object e) => _note('live view socket: $e'),
        onDone: () {
          if (_remote != null) _note('live view socket closed by the camera');
        },
      );
      _log('remote mode on');
    });
  }

  /// fuji_end_liveview + fuji_config_image_gallery (XApp): back to browsing photos.
  Future<void> stopRemote() => _enqueue(() async {
    final remote = _remote;
    if (remote == null) {
      _galleryPaused = false;
      return;
    }
    // libfuji fuji_end_liveview: TerminateOpenCapture while the live-view and event sockets are
    // still open. Closing them first made the X-T30 III drop the whole session (2026-12-07).
    try {
      if (_remoteVersion != -1) {
        await _pollEvents();
        try {
          await _check(_ocTerminateOpenCapture, [remote.openTid]);
        } catch (e) {
          _note('terminate capture: $e');
        }
      }
    } finally {
      _closeRemoteSockets();
    }
    await _backToGallery();
    _log('remote mode off');
  }).whenComplete(() => _galleryPaused = _remote != null); // even if the switch back failed

  /// fuji_config_image_gallery (XApp): gallery mode, fresh photo list.
  Future<void> _backToGallery() async {
    await _pollEvents();
    await _setProp16(_dpcCameraState, _fujiRemoteAccess);
    await _pollEvents();
    await _pollEvents();
    await _setProp16(_dpcClientState, _fujiModeRemoteImgViewXapp, const Duration(seconds: 30));
    await _configXAppGallery();
    await _pollEvents();
    _infoCache.clear();
  }

  /// Asks the camera for its event list and times the answer: is the session alive and how busy?
  /// `queued` is how long the request waited behind other work, `ms` the camera's own answer time.
  Future<({int ms, int queued, int cameraState})> ping() {
    final asked = DateTime.now();
    return _enqueue(() async {
      final sent = DateTime.now();
      final d = (await _check(
        _ocGetDevicePropValue,
        [_dpcEventsList],
        null,
        const Duration(seconds: 5),
      )).data;
      _cameraState = parseEvents(d)[_dpcCameraState] ?? _cameraState;
      final now = DateTime.now();
      return (
        ms: now.difference(sent).inMilliseconds,
        queued: sent.difference(asked).inMilliseconds,
        cameraState: _cameraState,
      );
    });
  }

  /// Current exposure from the event list.
  Future<RemoteExposure> exposure() =>
      _enqueue(() async => decodeExposure(parseEvents(await _getProp(_dpcEventsList))));

  /// fuji_capture: InitiateCapture(0, 0). The photo is saved on the camera's card.
  Future<void> capture() => _enqueue(() async {
    if (_remote == null) throw PtpError('Start remote mode first.');
    await _check(_ocInitiateCapture, [0, 0], null, const Duration(seconds: 30));
  });

  Future<void> step(ExposureStep what, {required bool up}) => _enqueue(() async {
    if (_remote == null) throw PtpError('Start remote mode first.');
    await _check(what.code, [up ? 1 : 0]);
  });

  /// Manual ISO (fuji-cam-wifi-tool update_setting(property_iso, value)).
  Future<void> setIso(int value) => _enqueue(() async {
    if (_remote == null) throw PtpError('Start remote mode first.');
    await _setProp32(ExposureProp.iso, value);
  });
}
