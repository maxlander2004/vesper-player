import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import 'core/app_state.dart';
import 'core/deep_link.dart';
import 'core/db/app_database.dart';
import 'ui/detail_screen.dart';
import 'ui/shell.dart';
import 'ui/splash_screen.dart';

/// Dark by default, with a small accent set borrowed from the catalogue icons:
/// violet for actions, teal for "downloaded and local".
///
/// Kept deliberately plain. `CardTheme`/`CardThemeData` and `Color.withValues`
/// have both changed shape across recent Flutter releases, and this source has
/// never been analyzed on a real SDK; stable APIs only.
class VesperApp extends StatelessWidget {
  const VesperApp({super.key});

  static const Color _violet = Color(0xFF2979FF);
  static const Color _teal = Color(0xFF39D2A4);
  static const Color _surface = Color(0xFF12131A);

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Vesper',
      debugShowCheckedModeBanner: false,
      themeMode: ThemeMode.dark,
      builder: (context, child) => Listener(
        onPointerDown: (e) => debugPrint(
          '[Input] ${DateTime.now().toIso8601String()} pointer down at ${e.position}',
        ),
        onPointerUp: (e) => debugPrint(
          '[Input] ${DateTime.now().toIso8601String()} pointer up',
        ),
        child: Material(
          color: Colors.transparent,
          type: MaterialType.transparency,
          child: child ?? const SizedBox.shrink(),
        ),
      ),
      theme: _theme(),
      darkTheme: _theme(),
      home: const _AppRoot(),
      onGenerateRoute: (settings) => _routeFor(context, settings),
    );
  }

  Route<dynamic>? _routeFor(BuildContext context, RouteSettings settings) {
    final name = settings.name;
    if (name == null || name.isEmpty) return null;
    final link = DeepLink.parse(name);
    if (link == null) return null;
    final state = context.read<AppState>();
    InstalledModule? module;
    for (final m in state.installed) {
      if (m.moduleId == link.moduleId) {
        module = m;
        break;
      }
    }
    if (module == null) {
      return MaterialPageRoute<void>(
        settings: settings,
        builder: (_) => Scaffold(
          appBar: AppBar(title: const Text('Module not installed')),
          body: Center(
            child: Text('Module ${link.moduleId} is not installed.'),
          ),
        ),
      );
    }
    if (!link.isItem) {
      // Module-only links just open the shell; nothing more to do.
      return null;
    }
    final resolvedModule = module;
    final item = link.toItem();
    return MaterialPageRoute<void>(
      settings: settings,
      builder: (_) => DetailScreen(module: resolvedModule, item: item),
    );
  }

  ThemeData _theme() {
    final scheme = ColorScheme.fromSeed(
      seedColor: _violet,
      brightness: Brightness.dark,
    ).copyWith(primary: _violet, secondary: _teal, surface: _surface);

    return ThemeData(
      useMaterial3: true,
      brightness: Brightness.dark,
      colorScheme: scheme,
      scaffoldBackgroundColor: const Color(0xFF0B0C10),
      appBarTheme: const AppBarTheme(
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: false,
        titleTextStyle: TextStyle(
            fontSize: 20, fontWeight: FontWeight.w700, color: Colors.white),
      ),
      dividerTheme: const DividerThemeData(
        color: Color(0x14FFFFFF),
        thickness: 1,
      ),
      snackBarTheme: const SnackBarThemeData(behavior: SnackBarBehavior.floating),
      listTileTheme: const ListTileThemeData(
        iconColor: Colors.white70,
        titleTextStyle: TextStyle(
            fontSize: 15, fontWeight: FontWeight.w600, color: Colors.white),
        subtitleTextStyle:
            TextStyle(fontSize: 12.5, height: 1.35, color: Colors.white60),
      ),
      chipTheme: ChipThemeData(
        backgroundColor: const Color(0xFF171A21),
        side: BorderSide.none,
        shape: const StadiumBorder(),
        labelStyle: const TextStyle(fontSize: 12.5, color: Colors.white),
        selectedColor: scheme.primary,
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: const Color(0xFF171A21),
        isDense: true,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide.none,
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14)),
          minimumSize: const Size(0, 44),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14)),
          side: const BorderSide(color: Color(0x33FFFFFF)),
          minimumSize: const Size(0, 44),
        ),
      ),
    );
  }
}


class _AppRoot extends StatefulWidget {
  const _AppRoot();

  static bool _shown = false;

  @override
  State<_AppRoot> createState() => _AppRootState();
}

class _AppRootState extends State<_AppRoot> {
  static const bool _skipSplash = bool.fromEnvironment('VESPER_NO_SPLASH');
  bool _showSplash = !_skipSplash && !_AppRoot._shown;

  @override
  Widget build(BuildContext context) {
    if (!_showSplash) return const Shell();
    return SplashScreen(
      onDone: () {
        _AppRoot._shown = true;
        if (mounted) setState(() => _showSplash = false);
      },
    );
  }
}
