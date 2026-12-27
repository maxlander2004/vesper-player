import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../app_state.dart';
import 'module_plugin.dart';
import 'plugin.dart';
import 'stremio_addon.dart';
import 'stremio_plugin.dart';

class PluginManager extends ChangeNotifier {
  PluginManager({required this.state}) {
    state.addListener(_onStateChanged);
    _previousEnabled = state.enabledModules.map((m) => m.moduleId).toSet();
    _previousStremio = _stremioSignature();
  }

  final AppState state;

  /// The enabled module ids the current plugin list was built from. Tracking
  /// enabled (not merely installed) matters: enabling or disabling a module in
  /// Settings changes what Home and Search should query, and the list used to
  /// stay stale until the app restarted.
  Set<String> _previousEnabled = <String>{};
  String _previousStremio = '';

  String _stremioSignature() => state.stremioSources
      .where((s) => s.enabled && s.hasUrl && s.isHomeRole)
      .map((s) => '${s.id}:${s.role}:${s.url}')
      .join('|');

  static const String _kActivePlugin = 'active_plugin_id';
  static const String _kPreviousPlugin = 'previous_plugin_id';

  final List<Plugin> _plugins = <Plugin>[];
  String? _activeId;
  String? _previousId;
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
    _previousId = prefs.getString(_kPreviousPlugin);
    await rebuild();
    // Warm the current plugin and the one most likely to be switched to, so
    // the first switch after a cold start does not start a WebView then.
    final activeId = _activeId;
    if (activeId != null && !StremioRef.isModuleId(activeId)) {
      unawaited(state.prewarmPlugin(activeId));
    }
    final previousId = _previousId;
    if (previousId != null &&
        previousId != activeId &&
        !StremioRef.isModuleId(previousId)) {
      unawaited(state.prewarmPlugin(previousId));
    }
  }

  /// Rebuilds the plugin list from the currently installed+enabled modules.
  void _onStateChanged() {
    final now = state.enabledModules.map((m) => m.moduleId).toSet();
    final stremio = _stremioSignature();
    if (now.length != _previousEnabled.length ||
        !now.containsAll(_previousEnabled) ||
        stremio != _previousStremio) {
      _previousEnabled = now;
      _previousStremio = stremio;
      unawaited(rebuild());
    }
  }

  Future<void> rebuild() async {
    _plugins
      ..clear()
      ..addAll(state.enabledModules.map(
        (m) => ModulePlugin(module: m, state: state),
      ))
      ..addAll(state.stremioSources
          .where((s) => s.enabled && s.hasUrl && s.isHomeRole)
          .map((s) => StremioPlugin(addon: s, state: state)));
    if (_plugins.isEmpty) {
      _activeId = null;
    } else if (_activeId == null ||
        !_plugins.any((p) => p.id == _activeId)) {
      _activeId = _plugins.first.id;
    }
    notifyListeners();
  }

  Future<void> select(String id) async {
    if (!_plugins.any((p) => p.id == id) || _activeId == id) return;
    final outgoing = _activeId;
    _activeId = id;
    _previousId = outgoing;
    // Publish the switch before any I/O: Home renders the cached rows for the
    // new plugin in this same frame instead of waiting for SharedPreferences.
    notifyListeners();
    // Warm the plugin the user just left, so switching back is instant too.
    if (outgoing != null) unawaited(state.prewarmPlugin(outgoing));
    unawaited(state.prewarmPlugin(id));
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_kActivePlugin, id);
      if (outgoing != null) {
        await prefs.setString(_kPreviousPlugin, outgoing);
      }
    } catch (_) {
      // The in-memory switch still holds for this session.
    }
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
