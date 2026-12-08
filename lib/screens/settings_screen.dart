import 'package:flutter/material.dart';

import '../app_state.dart';
import '../main.dart';
import '../theme.dart';

/// Photo saving and sharing settings, kept on this phone.
class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final s = AppScope.of(context);
    final t = context.tokens;
    final scheme = Theme.of(context).colorScheme;
    final muted = TextStyle(fontSize: 12.5, color: t.mutedForeground);

    Widget section(String title) => Padding(
      padding: const EdgeInsets.fromLTRB(4, 20, 4, 8),
      child: Text(
        title.toUpperCase(),
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w600,
          letterSpacing: 0.6,
          color: t.mutedForeground,
        ),
      ),
    );

    Widget card(List<Widget> children) => Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: scheme.surface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: t.border),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: children),
    );

    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 32),
        children: [
          section('Compressed copies'),
          card([
            Row(
              children: [
                const Expanded(
                  child: Text('Size', style: TextStyle(fontWeight: FontWeight.w600)),
                ),
                Text(
                  '${s.compressScale}%',
                  style: const TextStyle(fontFamily: 'Geist Mono', fontWeight: FontWeight.w600),
                ),
              ],
            ),
            const SizedBox(height: 2),
            Text(
              'Width and height as a share of the original. A 6240 × 4160 photo becomes '
              '${(6240 * s.compressScale / 100).round()} × ${(4160 * s.compressScale / 100).round()}.',
              style: muted,
            ),
            Slider(
              value: s.compressScale.toDouble(),
              min: 10,
              max: 100,
              divisions: 18,
              label: '${s.compressScale}%',
              onChanged: (v) => s.setPhotoSettings(scale: v.round()),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                const Expanded(
                  child: Text('JPEG quality', style: TextStyle(fontWeight: FontWeight.w600)),
                ),
                Text(
                  '${s.compressQuality}%',
                  style: const TextStyle(fontFamily: 'Geist Mono', fontWeight: FontWeight.w600),
                ),
              ],
            ),
            Slider(
              value: s.compressQuality.toDouble(),
              min: 50,
              max: 95,
              divisions: 9,
              label: '${s.compressQuality}%',
              onChanged: (v) => s.setPhotoSettings(quality: v.round()),
            ),
            Text(
              s.compressQuality >= 90
                  ? 'Near original look, larger files.'
                  : s.compressQuality >= 75
                  ? 'Balanced: hard to tell apart, much smaller files.'
                  : 'Smallest files; fine detail may soften.',
              style: muted,
            ),
          ]),
          section('Save & share'),
          card([
            const Text('Default size', style: TextStyle(fontWeight: FontWeight.w600)),
            const SizedBox(height: 2),
            Text('Used first for Save and Share. You can still switch it while selecting.', style: muted),
            const SizedBox(height: 10),
            SizedBox(
              width: double.infinity,
              child: SegmentedButton<bool>(
                showSelectedIcon: false,
                segments: const [
                  ButtonSegment(value: false, label: Text('Original')),
                  ButtonSegment(value: true, label: Text('Compressed')),
                ],
                selected: {s.defaultCompressed},
                onSelectionChanged: (v) => s.setPhotoSettings(compressedByDefault: v.first),
              ),
            ),
            const SizedBox(height: 8),
            SwitchListTile.adaptive(
              contentPadding: EdgeInsets.zero,
              title: const Text('Ask size when saving one photo'),
              subtitle: Text('Off: the photo viewer saves at the default size.', style: muted),
              value: s.askQuality,
              onChanged: (v) => s.setPhotoSettings(ask: v),
            ),
          ]),
          const SizedBox(height: 16),
          Center(
            child: TextButton(
              onPressed: () => s.setPhotoSettings(
                scale: AppState.defaultScale,
                quality: AppState.defaultQuality,
                compressedByDefault: true,
                ask: true,
              ),
              child: const Text('Reset to defaults'),
            ),
          ),
        ],
      ),
    );
  }
}
