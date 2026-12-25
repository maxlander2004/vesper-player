import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../core/app_state.dart';
import '../core/module/webview_runtime.dart';
import '../core/update/update_controller.dart';
import 'search_screen.dart';
import 'downloads_screen.dart';
import 'home_screen.dart';
import 'library_screen.dart';
import 'live_tv_screen.dart';
import 'modules_screen.dart';
import 'settings_screen.dart';

class Shell extends StatefulWidget {
  const Shell({super.key});

  @override
  State<Shell> createState() => _ShellState();
}

class _ShellState extends State<Shell> with WidgetsBindingObserver {
  int _index = 0;
  final GlobalKey<SearchScreenState> _searchKey =
      GlobalKey<SearchScreenState>();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(SystemChrome.setPreferredOrientations(const [
      DeviceOrientation.portraitUp,
    ]));
    unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
    WidgetsBinding.instance.addPostFrameCallback((_) => _checkUpdate());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) return;
    unawaited(SystemChrome.setPreferredOrientations(const [
      DeviceOrientation.portraitUp,
    ]));
    unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
  }

  Future<void> _checkUpdate() async {
    final controller = context.read<UpdateController>();
    await controller.check();
    if (!mounted) return;
    if (controller.state == UpdateState.available) {
      _showUpdateSheet(controller);
    }
  }

  void _showUpdateSheet(UpdateController controller) {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) => UpdateSheet(controller: controller),
    );
  }


  static const List<String> _titles = [
    'Vesper',
    'Search',
    'Library',
    'Downloads',
    'Live TV',
  ];

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final running = state.downloadList
        .where((d) => d.status == 'running' || d.status == 'queued')
        .length;

    return PopScope(
      // On the Search tab the first back press clears the field instead of
      // leaving the app (the search bar is that tab's header).
      canPop: !(_index == 1 &&
          (_searchKey.currentState?.hasText ?? false)),
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _searchKey.currentState?.clearText();
      },
      child: Scaffold(
      appBar: _index == 1
          ? null
          : AppBar(
        title: Text(
          _titles[_index],
          style: const TextStyle(fontWeight: FontWeight.w700, letterSpacing: -0.3),
        ),
        actions: [
          if (_index == 0)
            IconButton(
              tooltip: 'Search',
              icon: const Icon(Icons.search),
              onPressed: () => setState(() => _index = 1),
            ),
          IconButton(
            tooltip: 'Modules',
            icon: const Icon(Icons.extension_outlined),
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => const ModulesScreen()),
            ),
          ),
          IconButton(
            tooltip: 'Settings',
            icon: const Icon(Icons.settings_outlined),
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => const SettingsScreen()),
            ),
          ),
          // The Downloads tab has no header of its own, so its single overflow
          // menu lives here.
          if (_index == 3)
            Builder(
              builder: (buttonContext) => IconButton(
                tooltip: 'Download options',
                icon: const Icon(Icons.more_vert),
                onPressed: () => showDownloadsOverflowMenu(buttonContext),
              ),
            ),
        ],
      ),
      body: Stack(
        children: [
          IndexedStack(
            index: _index,
            children: [
              HomeScreen(isActive: _index == 0),
              SearchScreen(
                key: _searchKey,
                embedded: true,
                isActive: _index == 1,
              ),
              const LibraryScreen(),
              DownloadsScreen(onBrowse: () => setState(() => _index = 1)),
              const LiveTvScreen(),
            ],
          ),
          // Keep the active module's WebView attached and painted: an Offstage
          // or fully transparent (opacity 0) WebView is never composed on
          // Android, so its JavaScript never ran and every module call sat
          // until its timeout. One pixel in the corner is enough to run it and
          // invisible even if a device falls back to hybrid composition.
          const Positioned(
            left: 0,
            top: 0,
            width: 1,
            height: 1,
            child: _WebViewHost(),
          ),
        ],
      ),
      bottomNavigationBar: NavigationBar(
        indicatorColor: const Color(0xFF2979FF),
        selectedIndex: _index,
        onDestinationSelected: (value) => setState(() => _index = value),
        destinations: [
          const NavigationDestination(
            icon: Icon(Icons.home_outlined),
            selectedIcon: Icon(Icons.home),
            label: 'Home',
          ),
          const NavigationDestination(
            icon: Icon(Icons.search),
            label: 'Search',
          ),
          const NavigationDestination(
            icon: Icon(Icons.bookmark_border),
            selectedIcon: Icon(Icons.bookmark),
            label: 'Library',
          ),
          NavigationDestination(
            icon: running > 0
                ? Badge.count(count: running, child: const Icon(Icons.download_outlined))
                : const Icon(Icons.download_outlined),
            selectedIcon: const Icon(Icons.download),
            label: 'Downloads',
          ),
          const NavigationDestination(
            icon: Icon(Icons.live_tv_outlined),
            selectedIcon: Icon(Icons.live_tv),
            label: 'Live',
          ),
        ],
      ),
      ),
    );
  }
}


class _WebViewHost extends StatelessWidget {
  const _WebViewHost();

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    // Every live plugin runtime needs its own attached WebView: a search now
    // queries several plugins at once, and an unattached WebView never runs
    // its JavaScript. They are all one pixel and never take a touch.
    final controllers = state.liveRuntimes
        .whereType<ModuleWebViewRuntime>()
        .map((runtime) => runtime.engine?.controller)
        .whereType<WebViewController>()
        .toList(growable: false);
    if (controllers.isEmpty) return const SizedBox.shrink();
    return IgnorePointer(
      child: Stack(
        children: [
          for (final controller in controllers)
            Positioned.fill(child: WebViewWidget(controller: controller)),
        ],
      ),
    );
  }
}
