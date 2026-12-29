import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import 'core/app_state.dart';
import 'core/deep_link.dart';
import 'core/db/app_database.dart';
import 'ui/detail_screen.dart';
import 'ui/shell.dart';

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
      home: const Shell(),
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
        elevation: 0,
        centerTitle: false,
      ),
      dividerTheme: const DividerThemeData(
        color: Color(0x14FFFFFF),
        thickness: 1,
      ),
      snackBarTheme: const SnackBarThemeData(behavior: SnackBarBehavior.floating),
      listTileTheme: const ListTileThemeData(iconColor: Colors.white70),
    );
  }
}
