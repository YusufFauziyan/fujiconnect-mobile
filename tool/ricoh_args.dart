// ignore_for_file: avoid_print
// Prints the Ricoh preset's native render arguments (default strength) as JSON, for
// tool/ricoh_check.sh, which renders a photo with them through the real iOS pipeline on macOS.
// Run: dart run tool/ricoh_args.dart
import 'dart:convert';

import 'package:fujiconnect/protocol/photo_editor.dart';

void main() {
  final ricoh = kPhotoPresets.firstWhere((p) => p.id == 'ricoh');
  print(jsonEncode(ricoh.renderArgsAt(0.75)));
}
