import 'package:flutter_test/flutter_test.dart';
import 'package:fujiconnect/protocol/photo_editor.dart';

void main() {
  test('PhotoAdjustments identity produces an identity 4x5 color matrix', () {
    final m = buildColorMatrix(const PhotoAdjustments());
    expect(m.length, 20);
    expect(m[0], closeTo(1.0, 1e-6));
    expect(m[6], closeTo(1.0, 1e-6));
    expect(m[12], closeTo(1.0, 1e-6));
    expect(m[18], closeTo(1.0, 1e-6));
    expect(m[4], closeTo(0.0, 1e-6));
    expect(m[9], closeTo(0.0, 1e-6));
    expect(m[14], closeTo(0.0, 1e-6));
  });

  test('Ricoh darkens the background and lifts the person, the skin most', () {
    final r = kPhotoPresets.firstWhere((p) => p.id == 'ricoh');
    final background = r.adjustments + r.background;
    final person = r.adjustments + r.subject;
    final skin = r.adjustments + r.skin;
    // Midtone (input ½) of each region's curve: background darker than identity, face brightest.
    expect(background.curve[2], lessThan(0.5));
    expect(person.curve[2], greaterThan(background.curve[2]));
    expect(skin.curve[2], greaterThan(person.curve[2]));
    // Blacks stay black everywhere, and the stacked curves stay within 0..1.
    for (final c in [background.curve, person.curve, skin.curve]) {
      expect(c.first, lessThan(0.03));
      expect(c.every((y) => y >= 0 && y <= 1), isTrue);
    }
  });

  test('Ricoh at the default 80% strength reproduces the fitted region looks', () {
    final r = kPhotoPresets.firstWhere((p) => p.id == 'ricoh');
    const k = ricohFitStrength;
    final got = {
      'background': r.adjustments * k,
      'person': r.adjustments * k + r.subject * k,
      'skin': r.adjustments * k + r.skin * k,
    };
    final want = {'background': ricohLook.background, 'person': ricohLook.person, 'skin': ricohLook.skin};
    for (final name in want.keys) {
      for (var i = 0; i < 5; i++) {
        expect(got[name]!.curve[i], closeTo(want[name]!.curve[i], 1e-9), reason: '$name curve point $i');
      }
      expect(got[name]!.saturation, closeTo(want[name]!.saturation, 1e-9), reason: '$name saturation');
      expect(got[name]!.smooth, closeTo(want[name]!.smooth, 1e-9), reason: '$name smooth');
    }
  });

  test('tone curve scales, stacks, round-trips and reaches the native render', () {
    const curved = PhotoAdjustments(curve: [0.0, 0.15, 0.5, 0.85, 1.0]); // S-curve
    expect(const PhotoAdjustments().toNative().containsKey('curveLut'), isFalse);
    expect((curved.toNative()['curveLut'] as List).length, 256);
    expect((curved * 0.5).curve[1], closeTo(0.20, 1e-9)); // halfway back to 0.25
    final stacked = (curved + const PhotoAdjustments()).curve; // identity stacks to itself
    for (var i = 0; i < 5; i++) {
      expect(stacked[i], closeTo(curved.curve[i], 1e-9));
    }
    expect(PhotoAdjustments.fromMap(curved.toMap()).curve, curved.curve);
    expect(curved.isIdentity, isFalse);
  });

  test('kPhotoPresets includes Original and non-identity Meitu-style presets', () {
    expect(kPhotoPresets.first.id, 'original');
    expect(kPhotoPresets.first.adjustments.isIdentity, isTrue);
    for (final p in kPhotoPresets.skip(1)) {
      expect(p.adjustments.isIdentity, isFalse);
    }
  });
}
