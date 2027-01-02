import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../core/app_state.dart';
import '../core/plugin/plugin.dart';
import '../core/plugin/plugin_manager.dart';
import 'widgets.dart';
import '../core/plugin/stremio_addon.dart';
import '../core/module_icon.dart';

Future<void> showPluginSwitcherMenu(
  BuildContext context,
  PluginManager manager, {
  VoidCallback? onOpenSettings,
}) async {
  await showModalBottomSheet<void>(
    context: context,
    backgroundColor: const Color(0xFF1A1A1A),
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (context) => _PluginMenu(
      manager: manager,
      onOpenSettings: onOpenSettings,
    ),
  );
}

class FloatingPluginSwitcher extends StatefulWidget {
  const FloatingPluginSwitcher({
    super.key,
    required this.scrollController,
    this.onOpenSettings,
  });

  final ScrollController scrollController;
  final VoidCallback? onOpenSettings;

  @override
  State<FloatingPluginSwitcher> createState() => _FloatingPluginSwitcherState();
}

class _FloatingPluginSwitcherState extends State<FloatingPluginSwitcher> {
  bool _expanded = true;
  Timer? _idleTimer;

  @override
  void initState() {
    super.initState();
    widget.scrollController.addListener(_onScroll);
  }

  @override
  void dispose() {
    widget.scrollController.removeListener(_onScroll);
    _idleTimer?.cancel();
    super.dispose();
  }

  void _onScroll() {
    final direction = widget.scrollController.position.userScrollDirection;
    final atTop = widget.scrollController.offset <= 0;
    if (atTop) {
      _setExpanded(true);
      return;
    }
    if (direction == ScrollDirection.reverse) {
      _setExpanded(false);
    } else if (direction == ScrollDirection.forward) {
      _setExpanded(true);
    }
    _idleTimer?.cancel();
    _idleTimer = Timer(const Duration(seconds: 1), () => _setExpanded(true));
  }

  void _setExpanded(bool value) {
    if (_expanded == value) return;
    setState(() => _expanded = value);
  }

  Future<void> _openMenu() async {
    final manager = context.read<PluginManager>();
    HapticFeedback.selectionClick();
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFF1A1A1A),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (context) => _PluginMenu(
        manager: manager,
        onOpenSettings: widget.onOpenSettings,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final manager = context.watch<PluginManager>();
    final active = manager.active;
    final label = active?.name ?? 'No plugin';

    return Semantics(
      label: 'Plugin switcher, active: $label',
      button: true,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 250),
        curve: Curves.easeInOut,
        width: _expanded ? null : 48,
        height: 48,
        decoration: BoxDecoration(
          color: const Color(0xFF1A1A1A),
          borderRadius: BorderRadius.circular(_expanded ? 24 : 12),
          boxShadow: const [
            BoxShadow(
              color: Color(0x66000000),
              blurRadius: 12,
              offset: Offset(0, 4),
            ),
          ],
        ),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            borderRadius: BorderRadius.circular(_expanded ? 24 : 12),
            onTap: _openMenu,
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: _expanded ? 14 : 0,
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(
                    active?.icon ?? Icons.layers,
                    size: 22,
                    color: Colors.white,
                  ),
                  if (_expanded) ...[
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w600,
                          fontSize: 14,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _PluginMenu extends StatefulWidget {
  const _PluginMenu({required this.manager, this.onOpenSettings});

  final PluginManager manager;
  final VoidCallback? onOpenSettings;

  @override
  State<_PluginMenu> createState() => _PluginMenuState();
}

class _PluginMenuState extends State<_PluginMenu> {
  bool _showSecondary = false;

  bool _isSecondary(BuildContext context, String pluginId) {
    String? role;
    if (StremioRef.isModuleId(pluginId)) {
      final state = context.read<AppState>();
      final addonId = StremioRef.addonIdFromModuleId(pluginId);
      for (final source in state.stremioSources) {
        if (source.id == addonId) {
          role = source.role;
          break;
        }
      }
    }
    return isSecondaryPluginId(pluginId, stremioRole: role);
  }

  @override
  Widget build(BuildContext context) {
    final plugins = widget.manager.plugins;
    final activeId = widget.manager.active?.id;
    final filtered = plugins
        .where((p) => _isSecondary(context, p.id) == _showSecondary)
        .toList(growable: false);
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(
              child: Container(
                width: 40,
                height: 4,
                margin: const EdgeInsets.only(bottom: 12),
                decoration: BoxDecoration(
                  color: Colors.white24,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            const Text(
              'Installed plugins',
              style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16),
            ),
            const SizedBox(height: 10),
            PluginSourceSwitch(
              showSecondary: _showSecondary,
              onChanged: (value) => setState(() => _showSecondary = value),
            ),
            const SizedBox(height: 8),
            if (plugins.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 24),
                child: Column(
                  children: [
                    const Text(
                      'No plugins installed',
                      style: TextStyle(color: Colors.white60),
                    ),
                    const SizedBox(height: 12),
                    FilledButton(
                      onPressed: () {
                        Navigator.of(context).pop();
                        widget.onOpenSettings?.call();
                      },
                      child: const Text('Open Settings'),
                    ),
                  ],
                ),
              )
            else
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 320),
                child: filtered.isEmpty
                    ? Padding(
                        padding: const EdgeInsets.symmetric(vertical: 24),
                        child: Center(
                          child: Text(
                            _showSecondary
                                ? 'No secondary plugins'
                                : 'No primary plugins',
                            style: const TextStyle(color: Colors.white60),
                          ),
                        ),
                      )
                    : ListView(
                        shrinkWrap: true,
                        children: [
                          for (final plugin in filtered)
                            Builder(
                              builder: (context) {
                                final isActive = plugin.id == activeId;
                                return ListTile(
                                  leading: Builder(
                                    builder: (context) {
                                      final state = context.read<AppState>();
                                      final module = state.installed
                                          .where((m) => m.moduleId == plugin.id)
                                          .firstOrNull;
                                      if (module == null) {
                                        return Icon(plugin.icon,
                                            color: Colors.white70);
                                      }
                                      return ModuleIcon(
                                        iconUrl: module.iconUrl,
                                        siteUrl: module.siteUrl,
                                      );
                                    },
                                  ),
                                  title: Row(
                                    children: [
                                      Expanded(child: Text(plugin.name)),
                                      const SizedBox(width: 8),
                                      _sourceTagForPlugin(
                                        plugin.id,
                                        onTap: () async {
                                          await _togglePluginSource(
                                              context, plugin);
                                          if (mounted) setState(() {});
                                        },
                                      ),
                                    ],
                                  ),
                                  trailing: isActive
                                      ? const Icon(Icons.check,
                                          color: Color(0xFFFFB454))
                                      : null,
                                  onTap: () {
                                    // Close first: selecting must never hold the sheet
                                    // open while SharedPreferences or a WebView loads.
                                    Navigator.of(context).pop();
                                    unawaited(widget.manager.select(plugin.id));
                                  },
                                );
                              },
                            ),
                        ],
                      ),
              ),
          ],
        ),
      ),
    );
  }
}


Future<void> _togglePluginSource(
  BuildContext context,
  Plugin plugin,
) async {
  final state = context.read<AppState>();
  final module = state.installed
      .where((m) => m.moduleId == plugin.id)
      .firstOrNull;
  if (module == null) {
    if (context.mounted) showSnack(context, 'Plugin not installed.');
    return;
  }
  final manager = context.read<PluginManager>();
  try {
    final ok = await state.switchModuleSource(module);
    // Rebuild the plugin list before reporting, so the tag flips immediately.
    try {
      await manager.rebuild();
    } on Object {
      // Best effort; state listener will rebuild anyway.
    }
    if (context.mounted) {
      showSnack(
        context,
        ok ? 'Switched ${plugin.name} source.' : 'No counterpart source available.',
      );
    }
  } on Object catch (e) {
    if (context.mounted) showSnack(context, e.toString());
  }
}

Widget _sourceTagForPlugin(String pluginId, {VoidCallback? onTap}) {
  final String label;
  if (StremioRef.isModuleId(pluginId)) {
    label = 'Stremio';
  } else if (pluginId.contains('@')) {
    label = 'Secondary';
  } else {
    label = 'Primary';
  }
  final tappable = !StremioRef.isModuleId(pluginId) && onTap != null;
  final tag = Container(
    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
    decoration: BoxDecoration(
      color: Colors.white12,
      borderRadius: BorderRadius.circular(6),
    ),
    child: Text(
      label,
      style: const TextStyle(
        fontSize: 10,
        color: Colors.white70,
        fontWeight: FontWeight.w600,
      ),
    ),
  );
  if (!tappable) return tag;
  return InkWell(
    onTap: onTap,
    borderRadius: BorderRadius.circular(6),
    child: tag,
  );
}
