import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../app_state.dart';
import '../models.dart';
import 'module_plugin.dart';
import 'plugin.dart';

class PluginManager extends ChangeNotifier {
  PluginManager({required this.state}) {
    state.addListener(_onStateChanged);
    _previousEnabled = state.enabledModules.map((m) => m.moduleId).toSet();
  }

  final AppState state;

  /// The enabled module ids the current plugin list was built from. Tracking
  /// enabled (not merely installed) matters: enabling or disabling a module in
  /// Settings changes what Home and Search should query, and the list used to
  /// stay stale until the app restarted.
  Set<String> _previousEnabled = <String>{};

  static const String _kActivePlugin = 'active_plugin_id';

  final List<Plugin> _plugins = <Plugin>[];
  String? _activeId;
  bool _loading = false;
  String? _error;

  List<Plugin> get plugins => List.unmodifiable(_plugins);
  Plugin? get active => _plugins.isEmpty
      ? null
      : _plugins.firstWhere(
          (p) => p.id == _activeId,
          orElse: () => _plugins.first,
        );
  bool get loading => _loading;
  String? get error => _error;

  Future<void> init() async {
    final prefs = await SharedPreferences.getInstance();
    _activeId = prefs.getString(_kActivePlugin);
    await rebuild();
  }

  /// Rebuilds the plugin list from the currently installed+enabled modules.
  void _onStateChanged() {
    final now = state.enabledModules.map((m) => m.moduleId).toSet();
    if (now.length != _previousEnabled.length ||
        !now.containsAll(_previousEnabled)) {
      _previousEnabled = now;
      unawaited(rebuild());
    }
  }

  Future<void> rebuild() async {
    _plugins
      ..clear()
      ..addAll(state.enabledModules.map(
        (m) => ModulePlugin(module: m, state: state),
      ));
    if (_plugins.isEmpty) {
      _activeId = null;
    } else if (_activeId == null ||
        !_plugins.any((p) => p.id == _activeId)) {
      _activeId = _plugins.first.id;
    }
    notifyListeners();
  }

  Future<void> select(String id) async {
    if (!_plugins.any((p) => p.id == id)) return;
    _activeId = id;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kActivePlugin, id);
    notifyListeners();
  }

  /// Loads the active plugin's sections.
  ///
  /// This deliberately does **not** call `notifyListeners()`. Home listens to
  /// this manager and reloads when the active plugin changes; notifying from
  /// here made every load trigger another load (loadSections -> notify ->
  /// HomeScreen._load -> loadSections ...), and because each new load bumped
  /// Home's load token, no load ever got to publish its result: the skeleton
  /// stayed on screen forever.
  ///
  /// [timeout] is an outer bound on top of the runtime's own deadlines, so a
  /// stuck module can never leave Home loading indefinitely.
  Future<List<HomeSection>> loadSections({
    Duration timeout = const Duration(seconds: 75),
  }) async {
    final plugin = active;
    if (plugin == null) {
      _error = null;
      _loading = false;
      return const <HomeSection>[];
    }
    _loading = true;
    _error = null;
    try {
      final sections = await plugin.getHomeSections().timeout(timeout);
      _loading = false;
      _error = null;
      return sections;
    } on TimeoutException {
      _loading = false;
      _error = 'The module did not answer within ${timeout.inSeconds} seconds.';
      return const <HomeSection>[];
    } on Object catch (e) {
      _loading = false;
      _error = e.toString();
      return const <HomeSection>[];
    }
  }
}
