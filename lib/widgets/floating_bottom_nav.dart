import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../main.dart';
import '../screens/docs_screen.dart';
import '../screens/settings_screen.dart';
import '../theme.dart';
import '../widgets.dart';

class NavTabItem {
  const NavTabItem({required this.icon, required this.label, required this.title});
  final IconData icon;
  final String label;
  final String title;
}

/// Floating liquid-glass bottom navigation bar matching the web app's BottomNav:
/// - Translucent blurred pill bar + separate round "More" button.
/// - Sliding glass lens that tracks both PageView swipes and direct bar drags.
class FloatingBottomNav extends StatefulWidget {
  const FloatingBottomNav({
    super.key,
    required this.items,
    required this.activeIndex,
    required this.pageOffset,
    required this.onSelect,
  });

  final List<NavTabItem> items;
  final int activeIndex;
  final double pageOffset;
  final ValueChanged<int> onSelect;

  @override
  State<FloatingBottomNav> createState() => _FloatingBottomNavState();
}

class _FloatingBottomNavState extends State<FloatingBottomNav> {
  double? _dragX;
  int? _lastDragIndex;

  double _clampX(double x, double slotWidth) {
    final max = (widget.items.length - 1) * slotWidth;
    return x.clamp(0.0, max);
  }

  void _onDragStart(DragStartDetails d, double barWidth) {
    final slotWidth = (barWidth - 8) / widget.items.length;
    final x = _clampX(d.localPosition.dx - 4 - slotWidth / 2, slotWidth);
    final idx = (x / slotWidth).round().clamp(0, widget.items.length - 1);
    HapticFeedback.selectionClick();
    setState(() {
      _dragX = x;
      _lastDragIndex = idx;
    });
  }

  void _onDragUpdate(DragUpdateDetails d, double barWidth) {
    final slotWidth = (barWidth - 8) / widget.items.length;
    final x = _clampX(d.localPosition.dx - 4 - slotWidth / 2, slotWidth);
    final idx = (x / slotWidth).round().clamp(0, widget.items.length - 1);
    if (idx != _lastDragIndex) {
      HapticFeedback.selectionClick();
      _lastDragIndex = idx;
    }
    setState(() => _dragX = x);
  }

  void _onDragEnd(double barWidth) {
    final slotWidth = (barWidth - 8) / widget.items.length;
    final x = _dragX;
    setState(() {
      _dragX = null;
      _lastDragIndex = null;
    });
    if (x == null) return;
    final target = (x / slotWidth).round().clamp(0, widget.items.length - 1);
    widget.onSelect(target);
  }

  void _onDragCancel() {
    setState(() {
      _dragX = null;
      _lastDragIndex = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final scheme = Theme.of(context).colorScheme;
    final t = context.tokens;

    final glassBg = scheme.surfaceContainerLowest.withValues(alpha: dark ? 0.52 : 0.72);
    final glassBorder = Colors.white.withValues(alpha: dark ? 0.14 : 0.65);
    final shadowColor = Colors.black.withValues(alpha: dark ? 0.55 : 0.16);
    final lensBg = dark ? Colors.white.withValues(alpha: 0.10) : scheme.onSurface.withValues(alpha: 0.07);
    final lensBorder = dark ? Colors.white.withValues(alpha: 0.08) : scheme.onSurface.withValues(alpha: 0.06);

    return SafeArea(
      minimum: const EdgeInsets.fromLTRB(12, 0, 12, 12),
      child: Center(
        heightFactor: 1,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 460),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Expanded(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 384),
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final barWidth = constraints.maxWidth;
                      final slotWidth = (barWidth - 8) / widget.items.length;
                      final dragging = _dragX != null;
                      final currentOffset = dragging
                          ? _dragX!
                          : (widget.pageOffset.clamp(0.0, (widget.items.length - 1).toDouble()) * slotWidth);
                      final shownIndex = dragging
                          ? (_dragX! / slotWidth).round().clamp(0, widget.items.length - 1)
                          : widget.pageOffset.round().clamp(0, widget.items.length - 1);

                      return GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onHorizontalDragStart: (d) => _onDragStart(d, barWidth),
                        onHorizontalDragUpdate: (d) => _onDragUpdate(d, barWidth),
                        onHorizontalDragEnd: (_) => _onDragEnd(barWidth),
                        onHorizontalDragCancel: _onDragCancel,
                        child: Container(
                          height: 64,
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(999),
                            boxShadow: [
                              BoxShadow(
                                color: shadowColor,
                                blurRadius: 28,
                                spreadRadius: -4,
                                offset: const Offset(0, 10),
                              ),
                            ],
                          ),
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(999),
                            child: BackdropFilter(
                              filter: ImageFilter.blur(sigmaX: 22, sigmaY: 22),
                              child: Container(
                                padding: const EdgeInsets.all(4),
                                decoration: BoxDecoration(
                                  color: glassBg,
                                  borderRadius: BorderRadius.circular(999),
                                  border: Border.all(color: glassBorder),
                                ),
                                child: Stack(
                                  children: [
                                    Positioned(
                                      left: currentOffset,
                                      top: 0,
                                      bottom: 0,
                                      width: slotWidth,
                                      child: AnimatedScale(
                                        scale: dragging ? 1.06 : 1.0,
                                        duration: const Duration(milliseconds: 180),
                                        curve: Curves.easeOutCubic,
                                        child: DecoratedBox(
                                          decoration: BoxDecoration(
                                            color: lensBg,
                                            borderRadius: BorderRadius.circular(999),
                                            border: Border.all(color: lensBorder),
                                          ),
                                        ),
                                      ),
                                    ),
                                    Row(
                                      children: [
                                        for (var i = 0; i < widget.items.length; i++)
                                          Expanded(
                                            child: _NavTabButton(
                                              item: widget.items[i],
                                              active: i == shownIndex,
                                              activeColor: scheme.primary,
                                              inactiveColor: scheme.onSurface.withValues(alpha: 0.78),
                                              onTap: () {
                                                HapticFeedback.selectionClick();
                                                widget.onSelect(i);
                                              },
                                            ),
                                          ),
                                      ],
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ),
              const SizedBox(width: 10),
              _MoreGlassButton(
                glassBg: glassBg,
                glassBorder: glassBorder,
                shadowColor: shadowColor,
                iconColor: scheme.onSurface.withValues(alpha: 0.8),
                borderColor: t.border,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _NavTabButton extends StatelessWidget {
  const _NavTabButton({
    required this.item,
    required this.active,
    required this.activeColor,
    required this.inactiveColor,
    required this.onTap,
  });

  final NavTabItem item;
  final bool active;
  final Color activeColor;
  final Color inactiveColor;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final color = active ? activeColor : inactiveColor;
    return Semantics(
      selected: active,
      button: true,
      label: item.label,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: SizedBox.expand(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(item.icon, size: 22, color: color),
              const SizedBox(height: 2),
              Text(
                item.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 11, fontWeight: FontWeight.w500, color: color),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _MoreGlassButton extends StatelessWidget {
  const _MoreGlassButton({
    required this.glassBg,
    required this.glassBorder,
    required this.shadowColor,
    required this.iconColor,
    required this.borderColor,
  });

  final Color glassBg;
  final Color glassBorder;
  final Color shadowColor;
  final Color iconColor;
  final Color borderColor;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: 'More',
      child: GestureDetector(
        onTap: () {
          HapticFeedback.selectionClick();
          _showMoreSheet(context);
        },
        child: Container(
          width: 64,
          height: 64,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            boxShadow: [
              BoxShadow(color: shadowColor, blurRadius: 28, spreadRadius: -4, offset: const Offset(0, 10)),
            ],
          ),
          child: ClipOval(
            child: BackdropFilter(
              filter: ImageFilter.blur(sigmaX: 22, sigmaY: 22),
              child: Container(
                decoration: BoxDecoration(
                  color: glassBg,
                  shape: BoxShape.circle,
                  border: Border.all(color: glassBorder),
                ),
                child: Icon(Icons.more_horiz_rounded, size: 24, color: iconColor),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

void _showMoreSheet(BuildContext context) {
  showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
    builder: (ctx) {
      final state = AppScope.of(ctx);
      final t = ctx.tokens;
      final scheme = Theme.of(ctx).colorScheme;
      final bleName = state.ble?.name;
      final wifiName = state.wifi.connected ? state.wifi.cameraName : null;

      return SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                child: Text('More', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
              ),
              const SizedBox(height: 8),
              ListTile(
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                leading: Icon(state.dark ? Icons.light_mode_outlined : Icons.dark_mode_outlined),
                title: const Text('Appearance'),
                subtitle: Text(state.dark ? 'Dark mode' : 'Light mode'),
                trailing: Switch(value: state.dark, onChanged: (_) => state.toggleDark()),
                onTap: state.toggleDark,
              ),
              ListTile(
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                leading: const Icon(Icons.tune_rounded),
                title: const Text('Settings'),
                subtitle: Text(
                  'Compression ${state.compressScale}% size · ${state.compressQuality}% · '
                  '${state.defaultCompressed ? 'compressed' : 'original'} by default',
                ),
                onTap: () {
                  Navigator.of(ctx).pop();
                  Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const SettingsScreen()));
                },
              ),
              ListTile(
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                leading: const Icon(Icons.menu_book_outlined),
                title: const Text('Documentation'),
                subtitle: const Text('Setup guides, pairing, and troubleshooting'),
                onTap: () {
                  Navigator.of(ctx).pop();
                  Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const DocsScreen()));
                },
              ),
              ListTile(
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                leading: const Icon(Icons.monitor_heart_outlined),
                title: const Text('Diagnostics & Logs'),
                subtitle: Text('${state.logs.length} log entries'),
                onTap: () {
                  Navigator.of(ctx).pop();
                  _showLogsSheet(context);
                },
              ),
              const Divider(height: 16),
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 6, 0, 6),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Device identity: ${state.identity}',
                            style: TextStyle(
                              fontFamily: 'Geist Mono',
                              fontSize: 12,
                              color: t.mutedForeground,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            'Bluetooth: ${bleName ?? 'Disconnected'} · Wi-Fi: ${wifiName ?? 'Disconnected'}',
                            style: TextStyle(fontSize: 12, color: scheme.onSurface.withValues(alpha: 0.72)),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      tooltip: 'Source code on GitHub',
                      onPressed: () => const MethodChannel('dev.fujiconnect/gallery').invokeMethod<void>(
                        'openUrl',
                        {'url': 'https://github.com/YusufFauziyan/fujiconnect-mobile'},
                      ),
                      icon: Image.asset(
                        'assets/icons/github.png',
                        width: 24,
                        height: 24,
                        color: scheme.onSurface,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
    },
  );
}

void _showLogsSheet(BuildContext context) {
  var showDebug = false; // the Wi-Fi hex trace: hidden unless asked for
  showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setSheet) {
        final state = AppScope.of(ctx);
        final t = ctx.tokens;
        final entries = state.logs.reversed.where((e) => showDebug || e.level != 'debug').toList();
        return DraggableScrollableSheet(
          expand: false,
          initialChildSize: 0.6,
          maxChildSize: 0.9,
          minChildSize: 0.35,
          builder: (_, controller) => Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 12, 8),
                child: Row(
                  children: [
                    const Expanded(
                      child: Text(
                        'Connection Logs',
                        style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
                      ),
                    ),
                    FilterChip(
                      label: const Text('Debug'),
                      selected: showDebug,
                      visualDensity: VisualDensity.compact,
                      onSelected: (v) => setSheet(() => showDebug = v),
                    ),
                    IconButton(
                      icon: const Icon(Icons.copy_rounded, size: 19),
                      tooltip: 'Copy Markdown',
                      onPressed: entries.isEmpty ? null : () => copyLogsMarkdown(context, entries.reversed),
                    ),
                    IconButton(
                      icon: const Icon(Icons.download_rounded, size: 19),
                      tooltip: 'Download .md',
                      onPressed: entries.isEmpty ? null : () => shareLogsMarkdown(context, entries.reversed),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1),
              Expanded(
                child: entries.isEmpty
                    ? Center(
                        child: Text('No logs yet.', style: TextStyle(color: t.mutedForeground)),
                      )
                    : ListView.separated(
                        controller: controller,
                        padding: const EdgeInsets.fromLTRB(16, 6, 16, 24),
                        itemCount: entries.length,
                        separatorBuilder: (_, _) => Divider(height: 1, color: t.border),
                        itemBuilder: (_, i) => LogLine(entries[i]),
                      ),
              ),
            ],
          ),
        );
      },
    ),
  );
}
