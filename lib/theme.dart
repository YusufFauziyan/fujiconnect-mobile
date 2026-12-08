import 'package:flutter/material.dart';

/// Colour tokens from the web app's `web/src/routes/layout.css` (light `:root`, dark `.dark`).
@immutable
class Tokens extends ThemeExtension<Tokens> {
  const Tokens({
    required this.elevated,
    required this.muted,
    required this.mutedForeground,
    required this.border,
    required this.success,
    required this.warning,
    required this.primarySoft,
  });

  final Color elevated;
  final Color muted;
  final Color mutedForeground;
  final Color border;
  final Color success;
  final Color warning;
  final Color primarySoft;

  static const light = Tokens(
    elevated: Color(0xFFEEF1F5),
    muted: Color(0xFFEEF1F5),
    mutedForeground: Color(0xFF5B6472),
    border: Color(0x1712161C), // rgb(18 22 28 / 9%)
    success: Color(0xFF1F9D6A),
    warning: Color(0xFFB7791F),
    primarySoft: Color(0x1A2F6FD6),
  );

  static const dark = Tokens(
    elevated: Color(0xFF222A35),
    muted: Color(0xFF1D232C),
    mutedForeground: Color(0xFFA5AFBE),
    border: Color(0x14FFFFFF), // rgb(255 255 255 / 8%)
    success: Color(0xFF50C995),
    warning: Color(0xFFEAB866),
    primarySoft: Color(0x2475A9F7),
  );

  @override
  Tokens copyWith() => this;

  @override
  Tokens lerp(Tokens? other, double t) => t < 0.5 || other == null ? this : other;
}

extension TokensX on BuildContext {
  Tokens get tokens => Theme.of(this).extension<Tokens>()!;
}

/// `--radius` is 0.75rem; cards use rounded-2xl (radius × 1.8).
const radiusCard = 21.6;
const radiusControl = 12.0;

ThemeData buildTheme(Brightness b) {
  final dark = b == Brightness.dark;
  final t = dark ? Tokens.dark : Tokens.light;
  final scheme = ColorScheme(
    brightness: b,
    primary: dark ? const Color(0xFF75A9F7) : const Color(0xFF2F6FD6),
    onPrimary: dark ? const Color(0xFF0B1220) : Colors.white,
    secondary: t.elevated,
    onSecondary: dark ? const Color(0xFFF5F7FA) : const Color(0xFF12161C),
    error: dark ? const Color(0xFFED7474) : const Color(0xFFD14343),
    onError: Colors.white,
    surface: dark ? const Color(0xFF181D25) : Colors.white,
    onSurface: dark ? const Color(0xFFF5F7FA) : const Color(0xFF12161C),
    surfaceContainerLowest: dark ? const Color(0xFF101318) : const Color(0xFFF6F7F9),
    outline: t.border,
  );
  final base = ThemeData(
    colorScheme: scheme,
    brightness: b,
    fontFamily: 'Geist',
    scaffoldBackgroundColor: scheme.surfaceContainerLowest,
    extensions: [t],
    useMaterial3: true,
  );
  return base.copyWith(
    textTheme: base.textTheme.copyWith(
      headlineMedium: TextStyle(
        fontFamily: 'Geist',
        fontSize: 24,
        fontWeight: FontWeight.w600,
        letterSpacing: -0.5,
        color: scheme.onSurface,
      ),
      titleLarge: TextStyle(
        fontFamily: 'Geist',
        fontSize: 20,
        fontWeight: FontWeight.w600,
        letterSpacing: -0.4,
        color: scheme.onSurface,
      ),
      titleMedium: TextStyle(
        fontFamily: 'Geist',
        fontSize: 17,
        fontWeight: FontWeight.w600,
        letterSpacing: -0.3,
        color: scheme.onSurface,
      ),
      bodyLarge: TextStyle(fontFamily: 'Geist', fontSize: 15, height: 1.45, color: scheme.onSurface),
      bodyMedium: TextStyle(fontFamily: 'Geist', fontSize: 14, height: 1.45, color: scheme.onSurface),
      bodySmall: TextStyle(fontFamily: 'Geist', fontSize: 12, height: 1.35, color: t.mutedForeground),
      labelMedium: TextStyle(
        fontFamily: 'Geist',
        fontSize: 12,
        fontWeight: FontWeight.w500,
        color: scheme.onSurface,
      ),
      labelSmall: TextStyle(
        fontFamily: 'Geist',
        fontSize: 11,
        fontWeight: FontWeight.w500,
        color: t.mutedForeground,
      ),
    ),
    appBarTheme: AppBarTheme(
      toolbarHeight: 56,
      backgroundColor: scheme.surfaceContainerLowest.withValues(alpha: 0.85),
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: false,
      titleTextStyle: TextStyle(
        fontFamily: 'Geist',
        fontSize: 16.8,
        fontWeight: FontWeight.w600,
        letterSpacing: -0.4,
        color: scheme.onSurface,
      ),
    ),
    cardTheme: CardThemeData(
      color: scheme.surface,
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(radiusCard),
        side: BorderSide(color: t.border),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size(44, 48),
        shape: const StadiumBorder(),
        textStyle: const TextStyle(fontFamily: 'Geist', fontWeight: FontWeight.w600),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(44, 48),
        shape: const StadiumBorder(),
        side: BorderSide(color: t.border),
        foregroundColor: scheme.onSurface,
      ),
    ),
    dividerTheme: DividerThemeData(color: t.border, space: 1),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(radiusControl)),
    ),
  );
}
