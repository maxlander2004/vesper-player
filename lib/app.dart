import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import 'core/app_state.dart';
import 'core/deep_link.dart';
import 'core/db/app_database.dart';
import 'ui/detail_screen.dart';
import 'ui/shell.dart';
import 'ui/splash_screen.dart';
import 'ui/vesper_theme.dart';

/// Dark only; the palette and component styles live in `ui/vesper_theme.dart`.
class VesperApp extends StatelessWidget {
  const VesperApp({super.key});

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
      theme: vesperTheme(),
      darkTheme: vesperTheme(),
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
