import 'package:flutter_test/flutter_test.dart';
import 'package:fujiconnect/protocol/gdrive.dart';

void main() {
  test('parseDriveId reads every Drive link shape', () {
    const id = '1AbC_dEf-GhIjKlMnOpQrStUv';
    expect(parseDriveId('https://drive.google.com/drive/folders/$id?usp=sharing'), id);
    expect(parseDriveId('https://drive.google.com/drive/u/0/folders/$id'), id);
    expect(parseDriveId('https://drive.google.com/file/d/$id/view?usp=drive_link'), id);
    expect(parseDriveId('https://drive.google.com/open?id=$id'), id);
    expect(parseDriveId('  $id  '), id);
    expect(parseDriveId('https://example.com/photo.jpg'), isNull);
    expect(parseDriveId(''), isNull);
  });

  test('DriveImage resizes Google thumbnails and reads the EXIF time', () {
    final img = DriveImage.fromJson({
      'id': 'x',
      'name': 'a.jpg',
      'thumbnailLink': 'https://lh3.googleusercontent.com/drive-storage/abc=s220',
      'imageMediaMetadata': {'time': '2026:12:08 13:43:00'},
    });
    expect(img.thumbUrl(400), 'https://lh3.googleusercontent.com/drive-storage/abc=s400');
    expect(img.taken, DateTime(2026, 12, 8, 13, 43));
  });
}
