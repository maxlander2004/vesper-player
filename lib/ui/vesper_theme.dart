import 'package:material_ui/material_ui.dart';

/// Vesper's look: an evening sky behind the posters. Ink-violet surfaces stay
/// quiet so artwork carries the screen; one warm "evening star" amber marks
/// what you can play and where you are.
abstract final class VesperColors {
  static const Color ink = Color(0xFF0F0D17);
  static const Color surface = Color(0xFF181524);
  static const Color raised = Color(0xFF242033);
  static const Color star = Color(0xFFFFB454);
  static const Color onStar = Color(0xFF241500);
  static const Color dusk = Color(0xFF8B6CFF);
  static const Color local = Color(0xFF39D2A4);
  static const Color text = Color(0xFFF4F2FA);
  static const Color muted = Color(0xFFA29DB8);
}

ThemeData vesperTheme() {
  final scheme = ColorScheme.fromSeed(
    seedColor: VesperColors.dusk,
    brightness: Brightness.dark,
  ).copyWith(
    primary: VesperColors.star,
    onPrimary: VesperColors.onStar,
    secondary: VesperColors.local,
    tertiary: VesperColors.dusk,
    surface: VesperColors.surface,
    onSurface: VesperColors.text,
    onSurfaceVariant: VesperColors.muted,
  );
  const family = 'Outfit';
  final rounded =
      RoundedRectangleBorder(borderRadius: BorderRadius.circular(14));

  return ThemeData(
    useMaterial3: true,
    brightness: Brightness.dark,
    fontFamily: family,
    colorScheme: scheme,
    scaffoldBackgroundColor: VesperColors.ink,
    appBarTheme: const AppBarTheme(
      backgroundColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: false,
      titleTextStyle: TextStyle(
        fontFamily: family,
        fontSize: 22,
        fontWeight: FontWeight.w700,
        color: VesperColors.text,
      ),
    ),
    dividerTheme:
        const DividerThemeData(color: Color(0x14FFFFFF), thickness: 1),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: VesperColors.raised,
      contentTextStyle:
          const TextStyle(fontFamily: family, color: VesperColors.text),
      shape: rounded,
    ),
    bottomSheetTheme: const BottomSheetThemeData(
      backgroundColor: VesperColors.surface,
      surfaceTintColor: Colors.transparent,
    ),
    listTileTheme: const ListTileThemeData(
      iconColor: VesperColors.muted,
      titleTextStyle: TextStyle(
          fontFamily: family,
          fontSize: 15.5,
          fontWeight: FontWeight.w500,
          color: VesperColors.text),
      subtitleTextStyle: TextStyle(
          fontFamily: family,
          fontSize: 13,
          height: 1.35,
          color: VesperColors.muted),
    ),
    chipTheme: ChipThemeData(
      backgroundColor: VesperColors.raised,
      side: BorderSide.none,
      shape: const StadiumBorder(),
      labelStyle: const TextStyle(
          fontFamily: family, fontSize: 13, color: VesperColors.text),
      selectedColor: VesperColors.star,
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: VesperColors.raised,
      isDense: true,
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: BorderSide.none,
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
          shape: rounded, minimumSize: const Size(0, 44)),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        shape: rounded,
        foregroundColor: VesperColors.text,
        side: const BorderSide(color: Color(0x33FFFFFF)),
        minimumSize: const Size(0, 44),
      ),
    ),
    navigationBarTheme: NavigationBarThemeData(
      height: 68,
      indicatorColor: VesperColors.star,
      iconTheme: WidgetStateProperty.resolveWith(
        (states) => IconThemeData(
          size: 22,
          color: states.contains(WidgetState.selected)
              ? VesperColors.onStar
              : VesperColors.muted,
        ),
      ),
    ),
  );
}
