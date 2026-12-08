import 'dart:convert';
import 'dart:typed_data';

class PhotoExif {
  const PhotoExif({
    this.camera,
    this.lens,
    this.iso,
    this.aperture,
    this.shutter,
    this.focalLength,
    this.exposureBias,
    this.width,
    this.height,
  });

  final String? camera;
  final String? lens;
  final int? iso;
  final double? aperture;
  final String? shutter;
  final double? focalLength;
  final double? exposureBias;
  final int? width;
  final int? height;

  bool get hasAny =>
      camera != null ||
      lens != null ||
      iso != null ||
      aperture != null ||
      shutter != null ||
      focalLength != null ||
      exposureBias != null ||
      (width != null && height != null);

  String get exposureSummary {
    final parts = <String>[
      if (iso != null) 'ISO $iso',
      if (aperture != null) 'f/${_fmtNum(aperture!)}',
      ?shutter,
      if (focalLength != null) '${_fmtNum(focalLength!)}mm',
    ];
    return parts.join(' · ');
  }

  static String _fmtNum(double v) =>
      (v - v.roundToDouble()).abs() < 0.05 ? v.round().toString() : v.toStringAsFixed(1);
}

String formatBytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(0)} KB';
  return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
}

/// Parses common EXIF tags (IFD0 + ExifIFD) from the start of a JPEG file.
PhotoExif parseJpegExif(Uint8List head) {
  if (head.length < 4 || head[0] != 0xff || head[1] != 0xd8) return const PhotoExif();
  final d = ByteData.sublistView(head);
  var at = 2;
  while (at + 4 <= head.length && head[at] == 0xff) {
    final marker = head[at + 1];
    final len = d.getUint16(at + 2);
    if (marker == 0xe1 &&
        at + 10 <= head.length &&
        latin1.decode(head.sublist(at + 4, at + 10)) == 'Exif\x00\x00') {
      final tiff = at + 10;
      if (tiff + 8 > head.length) return const PhotoExif();
      final e = head[tiff] == 0x49 ? Endian.little : Endian.big;
      final ifd0 = tiff + d.getUint32(tiff + 4, e);
      return _readTiff(head, d, tiff, ifd0, e);
    }
    at += 2 + len;
  }
  return const PhotoExif();
}

PhotoExif _readTiff(Uint8List head, ByteData d, int tiff, int ifd0, Endian e) {
  String? camera;
  String? lens;
  int? iso;
  double? aperture;
  String? shutter;
  double? focalLength;
  double? exposureBias;
  int? exifIfdOffset;

  String? readAscii(int entry, int count) {
    if (count <= 0) return null;
    final off = count <= 4 ? entry + 8 : tiff + d.getUint32(entry + 8, e);
    if (off < 0 || off + count > head.length) return null;
    final raw = utf8.decode(head.sublist(off, off + count), allowMalformed: true);
    final nul = raw.indexOf('\x00');
    final s = (nul == -1 ? raw : raw.substring(0, nul)).trim();
    return s.isEmpty ? null : s;
  }

  double? readRational(int entry, {bool signed = false}) {
    final off = tiff + d.getUint32(entry + 8, e);
    if (off < 0 || off + 8 > head.length) return null;
    final num = signed ? d.getInt32(off, e) : d.getUint32(off, e);
    final den = signed ? d.getInt32(off + 4, e) : d.getUint32(off + 4, e);
    if (den == 0) return null;
    return num / den;
  }

  void scanIfd(int ifd) {
    if (ifd < tiff || ifd + 2 > head.length) return;
    final count = d.getUint16(ifd, e);
    for (var i = 0; i < count && ifd + 14 + i * 12 <= head.length; i++) {
      final entry = ifd + 2 + i * 12;
      final tag = d.getUint16(entry, e);
      final type = d.getUint16(entry + 2, e);
      final n = d.getUint32(entry + 4, e);
      switch (tag) {
        case 0x0110:
          camera ??= readAscii(entry, n);
        case 0x8769:
          exifIfdOffset = tiff + d.getUint32(entry + 8, e);
        case 0x8827:
          if (type == 3) iso = d.getUint16(entry + 8, e);
        case 0x829d:
          aperture = readRational(entry);
        case 0x829a:
          final off = tiff + d.getUint32(entry + 8, e);
          if (off >= 0 && off + 8 <= head.length) {
            final num = d.getUint32(off, e);
            final den = d.getUint32(off + 4, e);
            if (den != 0 && num != 0) {
              if (num < den) {
                shutter = '1/${(den / num).round()}s';
              } else {
                final sec = num / den;
                shutter = sec == sec.roundToDouble() ? '${sec.round()}s' : '${sec.toStringAsFixed(1)}s';
              }
            }
          }
        case 0x920a:
          focalLength = readRational(entry);
        case 0x9204:
          exposureBias = readRational(entry, signed: true);
        case 0xa434:
          lens ??= readAscii(entry, n);
      }
    }
  }

  scanIfd(ifd0);
  if (exifIfdOffset != null) scanIfd(exifIfdOffset!);

  return PhotoExif(
    camera: camera,
    lens: lens,
    iso: iso,
    aperture: aperture,
    shutter: shutter,
    focalLength: focalLength,
    exposureBias: exposureBias,
  );
}
