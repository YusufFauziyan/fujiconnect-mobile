import 'package:flutter_test/flutter_test.dart';
import 'package:fujiconnect/editing.dart';

void main() {
  test('identity curve maps every level to itself', () {
    final t = curveTable(EditValues.identityCurve);
    for (var x = 0; x < 256; x++) {
      expect((t[x] - x).abs(), lessThanOrEqualTo(1));
    }
  });

  test('an increasing curve stays monotone and in range (no overshoot)', () {
    final t = curveTable([0, 0.05, 0.9, 0.95, 1]);
    for (var x = 1; x < 256; x++) {
      expect(t[x], greaterThanOrEqualTo(t[x - 1]));
    }
    expect(t.first, 0);
    expect(t.last, 255);
  });

  test('presets survive a JSON round trip', () {
    final v = builtInPresets['Punchy']!;
    final back = EditValues.fromJson(v.toJson());
    expect(back['contrast'], v['contrast']);
    expect(back.curve, v.curve);
    expect(EditValues().isIdentity, isTrue);
    expect(v.isIdentity, isFalse);
  });
}
