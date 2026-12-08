import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../theme.dart';

/// One way to order photos, shown as a card in the sort sheet.
class SortOption<T> {
  const SortOption(
    this.value, {
    required this.label,
    required this.short,
    required this.hint,
    required this.icon,
  });
  final T value;
  final String label; // card title
  final String short; // pill text
  final String hint; // one line under the title
  final IconData icon;
}

/// A compact pill showing the current order ("⇅ Newest ▾"); tap for the sort sheet.
class SortPill<T> extends StatelessWidget {
  const SortPill({super.key, required this.current, required this.sections, required this.onPick});

  final T current;

  /// Titled groups of options, e.g. {'Date taken': [...], 'Date saved': [...]}.
  final Map<String, List<SortOption<T>>> sections;
  final ValueChanged<T> onPick;

  SortOption<T> get _selected => sections.values.expand((s) => s).firstWhere((o) => o.value == current);

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Semantics(
      button: true,
      label: 'Sort: ${_selected.label}',
      child: Material(
        color: scheme.primary.withValues(alpha: 0.12),
        shape: const StadiumBorder(),
        child: InkWell(
          customBorder: const StadiumBorder(),
          onTap: () => _open(context),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(10, 7, 8, 7),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.swap_vert_rounded, size: 17, color: scheme.primary),
                const SizedBox(width: 5),
                AnimatedSwitcher(
                  duration: const Duration(milliseconds: 180),
                  child: Text(
                    _selected.short,
                    key: ValueKey(_selected.short),
                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: scheme.primary),
                  ),
                ),
                Icon(Icons.expand_more_rounded, size: 18, color: scheme.primary),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _open(BuildContext context) async {
    HapticFeedback.selectionClick();
    final picked = await showModalBottomSheet<T>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(28))),
      builder: (ctx) => _SortSheet<T>(current: current, sections: sections),
    );
    if (picked != null && picked != current) onPick(picked);
  }
}

class _SortSheet<T> extends StatelessWidget {
  const _SortSheet({required this.current, required this.sections});
  final T current;
  final Map<String, List<SortOption<T>>> sections;

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Sort photos',
              style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700, letterSpacing: -0.4),
            ),
            for (final section in sections.entries) ...[
              Padding(
                padding: const EdgeInsets.only(top: 18, bottom: 8),
                child: Text(
                  section.key.toUpperCase(),
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 0.8,
                    color: t.mutedForeground,
                  ),
                ),
              ),
              for (final o in section.value) ...[
                _OptionCard<T>(option: o, selected: o.value == current),
                const SizedBox(height: 8),
              ],
            ],
          ],
        ),
      ),
    );
  }
}

class _OptionCard<T> extends StatelessWidget {
  const _OptionCard({required this.option, required this.selected});
  final SortOption<T> option;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final scheme = Theme.of(context).colorScheme;
    return Semantics(
      selected: selected,
      button: true,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        decoration: BoxDecoration(
          color: selected ? scheme.primary.withValues(alpha: 0.10) : t.muted,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: selected ? scheme.primary : Colors.transparent, width: 1.5),
        ),
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            borderRadius: BorderRadius.circular(18),
            onTap: () {
              HapticFeedback.selectionClick();
              Navigator.of(context).pop(option.value);
            },
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              child: Row(
                children: [
                  Container(
                    width: 40,
                    height: 40,
                    decoration: BoxDecoration(
                      color: selected ? scheme.primary : scheme.primary.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Icon(option.icon, size: 20, color: selected ? scheme.onPrimary : scheme.primary),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(option.label, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
                        const SizedBox(height: 2),
                        Text(option.hint, style: TextStyle(fontSize: 12.5, color: t.mutedForeground)),
                      ],
                    ),
                  ),
                  AnimatedScale(
                    scale: selected ? 1 : 0,
                    duration: const Duration(milliseconds: 180),
                    curve: Curves.easeOutBack,
                    child: Icon(Icons.check_circle_rounded, color: scheme.primary, size: 22),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
