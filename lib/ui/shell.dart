import 'dart:async';
import 'dart:ui';

import 'package:flutter/services.dart';
import '../core/orientation_policy.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../core/app_state.dart';
import '../core/cloudflare_clearance.dart';
import 'cloudflare_check_sheet.dart';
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
    CloudflareClearanceManager.shared.onPrompt = (url) async {
      if (!mounted) return null;
      return showCloudflareCheck(context, url);
    };
    unawaited(setHomePortraitAuto());
    unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
    WidgetsBinding.instance.addPostFrameCallback((_) => _checkUpdate());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    CloudflareClearanceManager.shared.onPrompt = null;
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    debugPrint(
      '[ShellLifecycle] ${DateTime.now().toIso8601String()} state=${state.name}',
    );
    if (state != AppLifecycleState.resumed) return;
    final route = ModalRoute.of(context);
    debugPrint(
      '[ShellLifecycle] resumed; route.isCurrent=${route?.isCurrent}',
    );
    if (route != null && !route.isCurrent) {
      debugPrint('[ShellLifecycle] not current route, skipping resume tasks');
      return;
    }
    final sw = Stopwatch()..start();
    unawaited(setHomePortraitAuto().then((_) {
      debugPrint('[ShellLifecycle] setHomePortraitAuto done ${sw.elapsedMilliseconds} ms');
    }));
    unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge).then((_) {
      debugPrint('[ShellLifecycle] setEnabledSystemUIMode done ${sw.elapsedMilliseconds} ms');
    }));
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
    'Settings',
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
      extendBody: true,
      appBar: (_index == 0 || _index == 1 || _index == 2)
          ? null
          : AppBar(
        title: Text(
          _titles[_index],
          style: const TextStyle(fontWeight: FontWeight.w700, letterSpacing: -0.3),
        ),
        actions: [
          IconButton(
            tooltip: 'Modules',
            icon: const Icon(Icons.extension_outlined),
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => const ModulesScreen()),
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
              const SettingsScreen(embedded: true),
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
      bottomNavigationBar: Padding(
        // Narrow margins and small fixed-size labels so six tabs fit on one line.
        padding: const EdgeInsets.fromLTRB(8, 0, 8, 12),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(28),
          child: BackdropFilter(
            filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
            child: Container(
              decoration: BoxDecoration(
                color: const Color(0x990B0C10),
                borderRadius: BorderRadius.circular(28),
                border: Border.all(color: Colors.white24, width: 0.5),
              ),
              child: MediaQuery.withClampedTextScaling(
              maxScaleFactor: 1,
              child: NavigationBarTheme(
              data: NavigationBarTheme.of(context).copyWith(
                labelTextStyle: const WidgetStatePropertyAll(
                  TextStyle(fontSize: 10.5, letterSpacing: 0),
                ),
              ),
              child: NavigationBar(
              backgroundColor: Colors.transparent,
              indicatorColor: Colors.white,
              selectedIndex: _index,
              onDestinationSelected: (value) => setState(() => _index = value),
              destinations: [
                const NavigationDestination(
                  icon: Icon(Icons.home_outlined, color: Color(0xFFB0B3C1)),
                  selectedIcon: Icon(Icons.home, color: Color(0xFF2EC4F1)),
                  label: 'Home',
                ),
                const NavigationDestination(
                  icon: Icon(Icons.search, color: Color(0xFFB0B3C1)),
                  selectedIcon: Icon(Icons.search, color: Color(0xFF2EC4F1)),
                  label: 'Search',
                ),
                const NavigationDestination(
                  icon: Icon(Icons.bookmark_border, color: Color(0xFFB0B3C1)),
                  selectedIcon: Icon(Icons.bookmark, color: Color(0xFF2EC4F1)),
                  label: 'Library',
                ),
                NavigationDestination(
                  icon: running > 0
                      ? Badge.count(count: running, child: const Icon(Icons.download_outlined, color: Color(0xFFB0B3C1)))
                      : const Icon(Icons.download_outlined, color: Color(0xFFB0B3C1)),
                  selectedIcon: const Icon(Icons.download, color: Color(0xFF2EC4F1)),
                  label: 'Downloads',
                ),
                const NavigationDestination(
                  icon: Icon(Icons.live_tv_outlined, color: Color(0xFFB0B3C1)),
                  selectedIcon: Icon(Icons.live_tv, color: Color(0xFF2EC4F1)),
                  label: 'Live',
                ),
                const NavigationDestination(
                  icon: Icon(Icons.settings_outlined, color: Color(0xFFB0B3C1)),
                  selectedIcon: Icon(Icons.settings, color: Color(0xFF2EC4F1)),
                  label: 'Settings',
                ),
              ],
            ),
            ),
            ),
          ),
        ),
      ),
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
