import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;

import 'exif.dart';

/// Read-only access to a public ("Anyone with the link") Google Drive folder or file, through the
/// Drive API v3 with an API key. No sign-in: only files shared publicly can be read.
///
/// The key lives in `assets/secrets/drive_api_key.txt` (git-ignored; see README) and is restricted
/// in Google Cloud to this iOS bundle, which Google checks through the `X-Ios-Bundle-Identifier`
/// header. Never log request URLs: they carry the key.

const _bundleId = 'dev.fujiconnect.fujiconnect';
const _api = 'https://www.googleapis.com/drive/v3/files';

/// The id in a Drive share link (folder or file link, `?id=` link, or a bare id). Whether it is a
/// folder or a photo is asked from Drive, so any link shape works.
String? parseDriveId(String input) {
  final text = input.trim();
  final m = RegExp(r'/(?:folders|file/d)/([\w-]{10,})').firstMatch(text);
  if (m != null) return m.group(1);
  final q = Uri.tryParse(text)?.queryParameters['id'];
  if (q != null && RegExp(r'^[\w-]{10,}$').hasMatch(q)) return q;
  return RegExp(r'^[\w-]{10,}$').hasMatch(text) ? text : null;
}

const _folderMime = 'application/vnd.google-apps.folder';

/// One folder's contents.
typedef DriveFolder = ({String name, List<({String id, String name})> folders, List<DriveImage> images});

class DriveImage {
  DriveImage({
    required this.id,
    required this.name,
    required this.thumbnailLink,
    this.taken,
    this.uploaded,
    this.size,
    this.exif = const PhotoExif(),
  });
  final String id;
  final String name;
  final String? thumbnailLink;
  final DateTime? taken; // EXIF capture time, else the upload time
  final DateTime? uploaded; // when it was added to Drive
  final int? size; // bytes
  final PhotoExif exif; // camera, lens and exposure as Drive read them from the file

  /// Google's resized JPEG of the image, longest side [size] px (null when Drive has no thumbnail).
  String? thumbUrl(int size) => thumbnailLink?.replaceFirst(RegExp(r'=s\d+$'), '=s$size');

  static DriveImage fromJson(Map<String, dynamic> m) {
    final meta = m['imageMediaMetadata'] as Map<String, dynamic>?;
    final uploaded = DateTime.tryParse(m['createdTime'] as String? ?? '')?.toLocal();
    return DriveImage(
      id: m['id'] as String,
      name: m['name'] as String? ?? 'photo',
      thumbnailLink: m['thumbnailLink'] as String?,
      taken: _exifTime(meta?['time'] as String?) ?? uploaded,
      uploaded: uploaded,
      size: int.tryParse(m['size'] as String? ?? ''),
      exif: _exif(meta),
    );
  }

  static PhotoExif _exif(Map<String, dynamic>? m) {
    if (m == null) return const PhotoExif();
    num? n(String k) => m[k] as num?;
    final make = (m['cameraMake'] as String?)?.trim();
    final model = (m['cameraModel'] as String?)?.trim();
    final t = n('exposureTime')?.toDouble();
    return PhotoExif(
      camera: model == null
          ? make
          : make == null || model.toLowerCase().startsWith(make.toLowerCase().split(' ').first)
          ? model
          : '$make $model',
      lens: m['lens'] as String?,
      iso: n('isoSpeed')?.toInt(),
      aperture: n('aperture')?.toDouble(),
      // Same style as the camera's EXIF: 1/250s, 2s, 0.5s.
      shutter: t == null || t <= 0
          ? null
          : t < 1
          ? '1/${(1 / t).round()}s'
          : t == t.roundToDouble()
          ? '${t.round()}s'
          : '${t.toStringAsFixed(1)}s',
      focalLength: n('focalLength')?.toDouble(),
      exposureBias: n('exposureBias')?.toDouble(),
      width: n('width')?.toInt(),
      height: n('height')?.toInt(),
    );
  }

  /// EXIF time as Drive reports it: `2026:12:08 13:43:00`.
  static DateTime? _exifTime(String? s) {
    if (s == null || s.length < 19) return null;
    return DateTime.tryParse('${s.substring(0, 10).replaceAll(':', '-')}T${s.substring(11)}');
  }
}

class DriveException implements Exception {
  DriveException(this.message);
  final String message;
  @override
  String toString() => message;
}

class DriveClient {
  DriveClient(this._key);
  final String _key;
  final _http = HttpClient();

  /// The bundled API key, or null when the app was built without one.
  static Future<String?> bundledKey() async {
    try {
      final k = (await rootBundle.loadString('assets/secrets/drive_api_key.txt')).trim();
      return k.isEmpty ? null : k;
    } catch (_) {
      return null;
    }
  }

  static const _fields =
      'id,name,mimeType,thumbnailLink,createdTime,size,imageMediaMetadata(time,cameraMake,cameraModel,'
      'exposureTime,aperture,isoSpeed,focalLength,exposureBias,lens,width,height)';

  /// A public folder's subfolders and photos (photos newest first), or the single public photo a
  /// file link points at.
  Future<DriveFolder> list(String id) async {
    final meta = await _json(Uri.parse('$_api/$id').replace(queryParameters: {'fields': _fields}));
    final name = meta['name'] as String? ?? 'Google Drive';
    final mime = meta['mimeType'] as String? ?? '';
    if (mime.startsWith('image/')) {
      return (name: name, folders: <({String id, String name})>[], images: [DriveImage.fromJson(meta)]);
    }
    if (mime != _folderMime) throw DriveException('That link is not a folder or a photo.');
    final folders = <({String id, String name})>[];
    final images = <DriveImage>[];
    String? page;
    do {
      final m = await _json(
        Uri.parse(_api).replace(
          queryParameters: {
            'q':
                "'$id' in parents and trashed = false and (mimeType contains 'image/' or mimeType = '$_folderMime')",
            'fields': 'nextPageToken,files($_fields)',
            'pageSize': '1000',
            'pageToken': ?page,
          },
        ),
      );
      for (final f in (m['files'] as List? ?? []).cast<Map<String, dynamic>>()) {
        if (f['mimeType'] == _folderMime) {
          folders.add((id: f['id'] as String, name: f['name'] as String? ?? 'Folder'));
        } else {
          images.add(DriveImage.fromJson(f));
        }
      }
      page = m['nextPageToken'] as String?;
    } while (page != null);
    folders.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    images.sort((a, b) => (b.taken ?? DateTime(0)).compareTo(a.taken ?? DateTime(0)));
    return (name: name, folders: folders, images: images);
  }

  /// The original file.
  Future<Uint8List> download(String id) =>
      _bytes(Uri.parse('$_api/$id').replace(queryParameters: {'alt': 'media'}), keyed: true);

  /// Google's resized copy (fast preview); falls back to the original when Drive has none.
  Future<Uint8List> preview(DriveImage img, {int size = 2048}) async {
    final url = img.thumbUrl(size);
    if (url != null) {
      try {
        return await _bytes(Uri.parse(url), keyed: false);
      } catch (_) {
        // Some public thumbnails need cookies; the original always works with the key.
      }
    }
    return download(img.id);
  }

  Future<Map<String, dynamic>> _json(Uri uri) async =>
      jsonDecode(utf8.decode(await _bytes(uri, keyed: true))) as Map<String, dynamic>;

  Future<Uint8List> _bytes(Uri uri, {required bool keyed}) async {
    final url = keyed ? uri.replace(queryParameters: {...uri.queryParameters, 'key': _key}) : uri;
    final req = await _http.getUrl(url);
    if (keyed) req.headers.set('X-Ios-Bundle-Identifier', _bundleId);
    final res = await req.close();
    final body = await res.fold<BytesBuilder>(BytesBuilder(copy: false), (b, d) => b..add(d));
    if (res.statusCode != 200) throw DriveException(_explain(res.statusCode, body.toBytes()));
    return body.toBytes();
  }

  /// A readable reason from Drive's error body (never the URL, which carries the key).
  static String _explain(int status, List<int> body) {
    String? msg;
    try {
      msg = ((jsonDecode(utf8.decode(body)) as Map)['error'] as Map?)?['message'] as String?;
    } catch (_) {}
    if (status == 404) return 'Folder or photo not found. Is it shared as “Anyone with the link”?';
    if (status == 403 && (msg ?? '').contains('sufficient permissions')) {
      return 'This folder is not public. Share it as “Anyone with the link” and try again.';
    }
    return 'Google Drive error $status${msg == null ? '' : ': $msg'}';
  }
}
