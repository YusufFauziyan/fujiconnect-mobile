import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:fujiconnect/screens/crop_editor.dart';

void main() {
  test('cropForAspect gives the largest centred crop with that pixel aspect', () {
    const photo = Size(4000, 3000); // 4:3 landscape
    expect(cropForAspect(photo, null), fullCrop);

    final square = cropForAspect(photo, 1);
    expect(square.width * photo.width, closeTo(square.height * photo.height, 1e-6)); // 1:1 in pixels
    expect(square.height, 1.0); // uses the full height
    expect(square.center.dx, closeTo(0.5, 1e-9));

    final wide = cropForAspect(photo, 16 / 9);
    expect(wide.width, 1.0); // wider than the photo: full width
    expect(wide.width * photo.width / (wide.height * photo.height), closeTo(16 / 9, 1e-9));
    expect(wide.center.dy, closeTo(0.5, 1e-9));
  });
}
