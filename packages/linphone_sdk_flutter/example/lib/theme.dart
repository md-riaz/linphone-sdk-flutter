import 'package:material_ui/material_ui.dart';

/// Colors with a fixed meaning in a phone app.
abstract final class CallColors {
  static const answer = Color(0xFF12873F);
  static const end = Color(0xFFD92D20);
  static const backdrop = [Color(0xFF1B2A4A), Color(0xFF0B101B)];
}

ThemeData appTheme(Brightness brightness) {
  final light = brightness == Brightness.light;
  final colors =
      ColorScheme.fromSeed(
        seedColor: const Color(0xFF2457E6),
        brightness: brightness,
      ).copyWith(
        primary: light ? const Color(0xFF2457E6) : const Color(0xFF8FB0FF),
        surface: light ? const Color(0xFFF6F7F9) : const Color(0xFF0E131C),
        surfaceContainerLowest: light ? Colors.white : const Color(0xFF171D29),
        surfaceContainerLow: light ? Colors.white : const Color(0xFF171D29),
        surfaceContainer: light ? Colors.white : const Color(0xFF131925),
        surfaceContainerHigh: light
            ? const Color(0xFFE9ECF1)
            : const Color(0xFF242C3A),
        onSurface: light ? const Color(0xFF101828) : const Color(0xFFF2F4F7),
        onSurfaceVariant: light
            ? const Color(0xFF5B6577)
            : const Color(0xFFA3ADBD),
        outlineVariant: light
            ? const Color(0xFFE1E5EB)
            : const Color(0xFF293242),
      );
  final radius = BorderRadius.circular(12);
  return ThemeData(
    colorScheme: colors,
    scaffoldBackgroundColor: colors.surface,
    cardTheme: CardThemeData(
      elevation: 0,
      margin: EdgeInsets.zero,
      color: colors.surfaceContainerLowest,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: colors.outlineVariant),
      ),
    ),
    dividerTheme: DividerThemeData(
      color: colors.outlineVariant,
      space: 1,
      thickness: 1,
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: colors.surfaceContainerLowest,
      indicatorColor: colors.primary.withValues(alpha: 0.12),
      height: 68,
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: colors.surfaceContainerLowest,
      border: OutlineInputBorder(borderRadius: radius),
      enabledBorder: OutlineInputBorder(
        borderRadius: radius,
        borderSide: BorderSide(color: colors.outlineVariant),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size(64, 52),
        shape: RoundedRectangleBorder(borderRadius: radius),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(64, 52),
        shape: RoundedRectangleBorder(borderRadius: radius),
      ),
    ),
  );
}
