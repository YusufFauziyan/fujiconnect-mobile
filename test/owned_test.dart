import 'package:flutter_test/flutter_test.dart';
import 'package:fujiconnect/owned.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a photo saved by the app is owned, and the keys tell sources and shots apart', () async {
    SharedPreferences.setMockInitialValues({});
    final o = OwnedPhotos.instance;
    final t = DateTime(2026, 12, 8, 13, 43);
    expect(o.has(OwnedPhotos.driveKey('abc')), isFalse);
    await o.markSaved(OwnedPhotos.driveKey('abc'));
    expect(o.has(OwnedPhotos.driveKey('abc')), isTrue);
    expect(OwnedPhotos.cameraKey('DSCF0001.JPG', t), isNot(OwnedPhotos.cameraKey('DSCF0002.JPG', t)));
    expect((await SharedPreferences.getInstance()).getStringList('owned.saved'), contains('d:abc'));
  });
}
