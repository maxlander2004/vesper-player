import 'package:material_ui/material_ui.dart';

/// Colours taken from the app icon: a mint-to-blue sunset on deep teal navy.
/// Surfaces stay quiet so artwork carries the screen; mint marks what you can
/// play and where you are.
abstract final class VesperColors {
  static const Color ink = Color(0xFF041B25);
  static const Color surface = Color(0xFF0A2936);
  static const Color raised = Color(0xFF12384A);
  static const Color mint = Color(0xFF6FEADB);
  static const Color onMint = Color(0xFF03232E);
  static const Color sky = Color(0xFF3BB5F6);
  static const Color local = Color(0xFF39D2A4);
  static const Color text = Color(0xFFF1FAFC);
  static const Color muted = Color(0xFF93B4C0);
}

ThemeData vesperTheme() {
  final scheme = ColorScheme.fromSeed(
    seedColor: VesperColors.sky,
    brightness: Brightness.dark,
  ).copyWith(
    primary: VesperColors.mint,
    onPrimary: VesperColors.onMint,
    secondary: VesperColors.local,
    tertiary: VesperColors.sky,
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
      selectedColor: VesperColors.mint,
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
      indicatorColor: VesperColors.mint,
      iconTheme: WidgetStateProperty.resolveWith(
        (states) => IconThemeData(
          size: 22,
          color: states.contains(WidgetState.selected)
              ? VesperColors.onMint
              : VesperColors.muted,
        ),
      ),
    ),
  );
}
