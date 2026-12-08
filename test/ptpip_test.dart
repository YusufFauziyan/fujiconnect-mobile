import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fujiconnect/protocol/ptpip.dart';

Uint8List u32s(List<int> v) {
  final b = ByteData(v.length * 4);
  for (var i = 0; i < v.length; i++) {
    b.setUint32(i * 4, v[i], Endian.little);
  }
  return b.buffer.asUint8List();
}

Uint8List ptpString(String s) {
  final chars = s.length + 1;
  final b = ByteData(1 + chars * 2)..setUint8(0, chars);
  for (var i = 0; i < s.length; i++) {
    b.setUint16(1 + i * 2, s.codeUnitAt(i), Endian.little);
  }
  return b.buffer.asUint8List();
}

void main() {
  test('builds the 82-byte init packet', () {
    final p = initPacket('FujiConnect');
    final b = ByteData.sublistView(p);
    expect(p.length, 0x52);
    expect(b.getUint32(4, Endian.little), 1);
    expect(b.getUint32(8, Endian.little), 0x8f53e4f2);
    expect(
      String.fromCharCodes([for (var i = 0; i < 11; i++) b.getUint16(28 + i * 2, Endian.little)]),
      'FujiConnect',
    );
  });

  test('frames USB-style containers and parses events', () {
    String hex(Uint8List b) => b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
    expect(
      hex(container(1, 0x1002, 1, u32s([1]))),
      '1000000001000210'
      '01000000'
      '01000000',
    );
    final ev = ByteData(14)
      ..setUint16(0, 2, Endian.little)
      ..setUint16(2, 0xdf00, Endian.little)
      ..setUint32(4, 6, Endian.little)
      ..setUint16(8, 0xd222, Endian.little)
      ..setUint32(10, 42, Endian.little);
    expect(parseEvents(ev.buffer.asUint8List()), {0xdf00: 6, 0xd222: 42});
  });

  test('decodes exposure (fuji-cam-wifi-tool encodings)', () {
    final e = decodeExposure({
      0xd02a: 0x80000000 | 800,
      0xd240: 0x80000000 | 250000,
      0x5007: 560,
      0x5010: 0xfd65, // -667 → -0.7 EV
    });
    expect(e.iso, 800);
    expect(e.isoAuto, true);
    expect(e.shutterSpeed, '1/250');
    expect(e.aperture, 5.6);
    expect(e.exposureCompensation, -0.7);
    expect(decodeExposure({0xd240: 2000}).shutterSpeed, '2');
  });

  test('splits live-view frames by their 18-byte header', () {
    Uint8List frame(List<int> jpeg) {
      final b = Uint8List(18 + jpeg.length);
      ByteData.sublistView(b).setUint32(0, b.length, Endian.little);
      b.setAll(18, jpeg);
      return b;
    }

    final both = Uint8List.fromList([
      ...frame([0xff, 0xd8, 1]),
      ...frame([0xff, 0xd8, 2]),
    ]);
    final r = splitFrames(Uint8List.sublistView(both, 0, both.length - 5));
    expect(r.frames.map((f) => f.toList()).toList(), [
      [0xff, 0xd8, 1],
    ]);
    expect(r.rest.length, 16);
  });

  test('reads the EXIF orientation from a JPEG head', () {
    Uint8List jpeg(bool le, int value) {
      final e = le ? Endian.little : Endian.big;
      final tiff = ByteData(26)
        ..setUint8(0, le ? 0x49 : 0x4d)
        ..setUint8(1, le ? 0x49 : 0x4d)
        ..setUint16(2, 42, e)
        ..setUint32(4, 8, e)
        ..setUint16(8, 1, e)
        ..setUint16(10, 0x0112, e)
        ..setUint16(12, 3, e)
        ..setUint32(14, 1, e)
        ..setUint16(18, value, e);
      final app1 = [...'Exif\x00\x00'.codeUnits, ...tiff.buffer.asUint8List()];
      final len = app1.length + 2;
      return Uint8List.fromList([0xff, 0xd8, 0xff, 0xe1, len >> 8, len & 0xff, ...app1]);
    }

    expect(jpegOrientation(jpeg(false, 6)), 6);
    expect(jpegOrientation(jpeg(true, 8)), 8);
    expect(jpegOrientation(Uint8List.fromList([0xff, 0xd8, 0xff, 0xd9])), 1);
    expect(quarterTurns(6), 1);
    expect(quarterTurns(8), 3);
  });

  test('runs the XApp setup, lists, and downloads thumb and object', () async {
    final thumbBytes = Uint8List.fromList([0xff, 0xd8, 0xff, 0xd9]);
    final photoBytes = Uint8List.fromList([0xff, 0xd8, 0x00, 0x01, 0xff, 0xd9]);
    const handle = 0x10000001;
    var openTid = -1;

    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((socket) {
      var buf = <int>[];
      void reply(int tid, int code, int rc, [Uint8List? data]) {
        if (data != null) socket.add(container(2, code, tid, data));
        socket.add(container(3, rc, tid));
      }

      socket.listen((chunk) {
        buf.addAll(chunk);
        while (buf.length >= 4) {
          final b = ByteData.sublistView(Uint8List.fromList(buf));
          final len = b.getUint32(0, Endian.little);
          if (buf.length < len) return;
          buf = buf.sublist(len);
          if (len == 0x52) {
            final ack = ByteData(82)
              ..setUint32(0, 82, Endian.little)
              ..setUint32(4, 2, Endian.little);
            const name = 'X-T30 III';
            for (var i = 0; i < name.length; i++) {
              ack.setUint16(28 + i * 2, name.codeUnitAt(i), Endian.little);
            }
            socket.add(ack.buffer.asUint8List());
            continue;
          }
          if (b.getUint16(4, Endian.little) != 1) continue; // data phase of SetDevicePropValue
          final code = b.getUint16(6, Endian.little);
          final tid = b.getUint32(8, Endian.little);
          final p0 = len >= 16 ? b.getUint32(12, Endian.little) : 0;
          final p1 = len >= 20 ? b.getUint32(16, Endian.little) : 0;
          final p2 = len >= 24 ? b.getUint32(20, Endian.little) : 0;
          if (code == 0x1002) openTid = tid;
          if (code == 0x1015 && p0 == 0xd212) {
            final ev = ByteData(8)
              ..setUint16(0, 1, Endian.little)
              ..setUint16(2, 0xdf00, Endian.little)
              ..setUint32(4, 2, Endian.little);
            reply(tid, code, 0x2001, ev.buffer.asUint8List());
          } else if (code == 0x1015 && p0 == 0xdf24) {
            reply(tid, code, 0x2001, u32s([0x2000c]));
          } else if (code == 0x1015 && p0 == 0xd621) {
            reply(tid, code, 0x2001, u32s([1, handle]));
          } else if (code == 0x1015) {
            reply(tid, code, 0x2001, u32s([0]));
          } else if (code == 0x1008) {
            final head = ByteData(52)..setUint32(8, photoBytes.length, Endian.little);
            reply(
              tid,
              code,
              0x2001,
              Uint8List.fromList([
                ...head.buffer.asUint8List(),
                ...ptpString('DSCF0001.JPG'),
                ...ptpString('20261206T170000'),
              ]),
            );
          } else if (code == 0x100a) {
            reply(tid, code, 0x2001, thumbBytes);
          } else if (code == 0x101b) {
            expect(p0, handle);
            final end = (p1 + (p2 < 4 ? p2 : 4)).clamp(0, photoBytes.length);
            reply(tid, code, 0x2001, Uint8List.sublistView(photoBytes, p1, end));
          } else {
            reply(tid, code, 0x2001);
          }
        }
      });
    });

    final client = FujiPtpIpClient();
    try {
      // A second connect while one runs shares it instead of killing its socket.
      final first = client.connect(host: '127.0.0.1', port: server.port);
      await Future.wait([first, client.connect(host: '127.0.0.1', port: server.port)]);
      expect(client.cameraName, 'X-T30 III');
      expect(openTid, 1);
      expect(client.handles, [handle]);
      final ping = await client.ping();
      expect(ping.ms, greaterThanOrEqualTo(0));
      final info = await client.photoInfo(handle);
      expect(info.name, 'DSCF0001.JPG');
      expect(info.size, photoBytes.length);
      expect(info.captureDate, DateTime(2026, 12, 6, 17));
      expect(await client.getThumb(handle), thumbBytes);
      // A remembered orientation wins without a header read (the mock JPEG has no EXIF, so 1).
      expect(await client.getOrientation(handle, saved: (i) => i.name == 'DSCF0001.JPG' ? 6 : null), 6);
      expect(await client.getOrientation(handle, saved: (_) => null), 1);
      // Served in 4-byte chunks to exercise the GetPartialObject loop.
      expect(await client.getPhoto(handle), photoBytes);
    } finally {
      await client.disconnect();
      await server.close();
    }
  });

  test('never turns an already-portrait JPEG sideways', () {
    // SOI, APP0 (len 4), SOF0 with height h and width w.
    Uint8List jpeg(int w, int h) => Uint8List.fromList([
      0xff, 0xd8, //
      0xff, 0xe0, 0x00, 0x04, 0x00, 0x00, //
      0xff, 0xc0, 0x00, 0x11, 0x08, h >> 8, h & 0xff, w >> 8, w & 0xff, 0x03,
    ]);
    expect(jpegSize(jpeg(1920, 1280)), (width: 1920, height: 1280));
    expect(uprightTurns(jpeg(1920, 1280), 1), 1); // landscape pixels, EXIF 6: turn
    expect(uprightTurns(jpeg(1280, 1920), 1), 0); // already upright portrait: leave it
    expect(uprightTurns(jpeg(1280, 1920), 2), 2);
    expect(uprightTurns(Uint8List.fromList([1, 2, 3]), 3), 3);

    // Landscape pixels that carry EXIF orientation 8: the decoder turns them, so no extra turn.
    final tiff = ByteData(26)
      ..setUint8(0, 0x49)
      ..setUint8(1, 0x49)
      ..setUint16(2, 42, Endian.little)
      ..setUint32(4, 8, Endian.little)
      ..setUint16(8, 1, Endian.little)
      ..setUint16(10, 0x0112, Endian.little)
      ..setUint16(12, 3, Endian.little)
      ..setUint32(14, 1, Endian.little)
      ..setUint16(18, 8, Endian.little);
    final app1 = [...'Exif\x00\x00'.codeUnits, ...tiff.buffer.asUint8List()];
    final tagged = Uint8List.fromList([
      0xff, 0xd8, 0xff, 0xe1, (app1.length + 2) >> 8, (app1.length + 2) & 0xff, ...app1, //
      0xff, 0xc0, 0x00, 0x11, 0x08, 0x05, 0x00, 0x07, 0x80, 0x03,
    ]);
    expect(uprightTurns(tagged, 3), 0);
  });

  test('Future.wait survives an already-completed turns future', () async {
    // What AppState.turns now returns for a cached value (a SynchronousFuture crashed here).
    final r = await Future.wait<Object>([Future.delayed(Duration.zero, () => 'bytes'), Future.value(1)]);
    expect(r, ['bytes', 1]);
  });
}
