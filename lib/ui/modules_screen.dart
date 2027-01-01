import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../core/app_state.dart';
import '../core/catalogue/repository_source.dart';
import '../core/db/app_database.dart';
import '../core/models.dart';
import '../core/media_helpers.dart';
import '../core/module_icon.dart';
import '../core/downloads/source_diagnostics.dart';
import '../core/module/package_runtime.dart';
import 'diagnostics_screen.dart';
import 'stremio_sources_panel.dart';
import 'widgets.dart';

class ModulesScreen extends StatelessWidget {
  const ModulesScreen({super.key});


  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Models'),
        actions: [
          IconButton(
            tooltip: 'Stremio add-ons',
            icon: const Icon(Icons.extension),
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const StremioAddonsScreen()),
            ),
          ),
        ],
      ),
      body: const ModulesPanel(),
    );
  }
}

class ModulesPanel extends StatefulWidget {
  const ModulesPanel({super.key, this.embedded = false});

  final bool embedded;

  @override
  State<ModulesPanel> createState() => _ModulesPanelState();
}

class _ModulesPanelState extends State<ModulesPanel> {
  String _sourceTab = 'primary';
  String _moduleQuery = '';
  String? _installing;
  String? _updateAllMessage;
  bool _updatingAll = false;
  int _updateAllCurrent = 0;
  int _updateAllTotal = 0;
  String _updateAllName = '';
  List<String> _updateAllFailures = const <String>[];
  List<CatalogueModule> _failedUpdateModules = const <CatalogueModule>[];

  bool _isSecondaryModule(String moduleId) => moduleId.contains('@');

  bool _sameModuleFamily(String a, String b) =>
      a.trim().toLowerCase().replaceAll(RegExp(r'[-_]'), '') ==
      b.trim().toLowerCase().replaceAll(RegExp(r'[-_]'), '');

  String _normalizeModuleQuery(String value) =>
      value.toLowerCase().replaceAll(RegExp(r'[\s-]+'), '');

  bool _matchesModuleQuery(String name, String query) =>
      _normalizeModuleQuery(name).contains(_normalizeModuleQuery(query));

  String _normalizeUrl(String? url) => (url ?? '').trim().toLowerCase();

  List<RepositorySource> _secondarySources(AppState state) =>
      state.repositorySources.skip(1).toList(growable: false);

  RepositorySource? _primarySource(AppState state) =>
      state.repositorySources.isEmpty ? null : state.repositorySources.first;

  bool _moduleMatchesTab(CatalogueModule module, String tab, AppState state) {
    final sourceUrl = _normalizeUrl(module.sourceUrl);
    final primaryUrl = _normalizeUrl(_primarySource(state)?.url);
    final secondaryUrls = _secondarySources(state)
        .map((s) => _normalizeUrl(s.url))
        .toSet();
    if (tab == 'primary') {
      return module.sourceIsPrimary ||
          (primaryUrl.isNotEmpty && sourceUrl == primaryUrl) ||
          (primaryUrl.isEmpty && !secondaryUrls.contains(sourceUrl));
    }
    return secondaryUrls.contains(sourceUrl);
  }

  List<CatalogueModule> _catalogueForTab(AppState state, String tab) {
    final seen = <String>{};
    final out = <CatalogueModule>[];
    for (final module in state.browseable.where((m) => _moduleMatchesTab(m, tab, state))) {
      if (seen.contains(module.moduleId)) continue;
      // keep newest version per module id within this tab
      final existingIndex = out.indexWhere((m) => m.moduleId == module.moduleId);
      if (existingIndex >= 0) {
        if (compareVersions(module.version, out[existingIndex].version) > 0) {
          out[existingIndex] = module;
        }
      } else {
        out.add(module);
        seen.add(module.moduleId);
      }
    }
    return out;
  }

  List<InstalledModule> _installedForTab(AppState state, String tab) {
    final seen = <String>{};
    final out = <InstalledModule>[];
    for (final module in state.installed) {
      final secondary = _isSecondaryModule(module.moduleId);
      if (tab == 'primary' && secondary) continue;
      if (tab == 'secondary' && !secondary) continue;
      if (seen.contains(module.moduleId)) continue;
      seen.add(module.moduleId);
      out.add(module);
    }
    return out;
  }

  List<CatalogueModule> _updatableModules(AppState state) =>
      state.updatableModules;

  InstalledModule? _installedForModule(AppState state, CatalogueModule module) =>
      state.installedForModule(module);

  String _normalizedName(String value) =>
      value.trim().toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');

  Future<void> _updateAll(AppState state, List<CatalogueModule> modules) async {
    if (modules.isEmpty) return;
    setState(() {
      _updatingAll = true;
      _updateAllTotal = modules.length;
      _updateAllCurrent = 0;
      _updateAllName = '';
      _updateAllFailures = const <String>[];
      _failedUpdateModules = const <CatalogueModule>[];
    });
    final failures = <String>[];
    final failedModules = <CatalogueModule>[];
    for (var i = 0; i < modules.length; i++) {
      if (!mounted) return;
      setState(() {
        _updateAllCurrent = i + 1;
        _updateAllName = modules[i].title;
      });
      try {
        await state.installModule(modules[i]);
      } on Object {
        failures.add(modules[i].title);
        failedModules.add(modules[i]);
      }
    }
    if (!mounted) return;
    setState(() {
      _updatingAll = false;
      _updateAllFailures = failures;
      _failedUpdateModules = failedModules;
    });
    if (!mounted) return;
    setState(() {
      _updateAllMessage = failures.isEmpty
          ? 'All modules updated.'
          : '${failures.length} modules failed: ${failures.join(', ')}';
    });
  }


  Future<void> _install(AppState state, CatalogueModule module) async {
    if (module.checksum == null) {
      showSnack(context, 'No published checksum, so this cannot be verified.');
      return;
    }

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Install ${module.title}?'),
        content: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Version ${module.version}, from ${module.category}.'),
              const SizedBox(height: 12),
              const Text(
                'The zip will be downloaded and its SHA-256 checked before '
                'anything is written to disk.',
                style: TextStyle(fontSize: 13),
              ),
              const SizedBox(height: 8),
              const Text(
                'The package signature is also checked against the catalogue '
                'key before install. This does not tell you whether the '
                'module works once it runs. The install refuses a module '
                'built for a contract newer than v$kSupportedContractVersion.',
                style: TextStyle(fontSize: 13, color: Colors.white54),
              ),
              const SizedBox(height: 8),
              Text(
                'Published for app ${module.release.minAppVersion}, which is '
                "the catalogue's own numbering; this build is "
                '${state.appVersion}. What is checked is the module contract '
                'inside the zip.',
                style: const TextStyle(fontSize: 12, color: Colors.white54),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Install'),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted) return;

    setState(() => _installing = module.moduleId);
    try {
      await state.installModule(module);
      if (!mounted) return;
      showSnack(
        context,
        '${module.title} installed. Open Home and pick a module to browse.',
      );
    } on Object catch (error) {
      if (!mounted) return;
      showSnack(context, error.toString());
    } finally {
      if (mounted) setState(() => _installing = null);
    }
  }

  String _healthSuffix(AppState state, InstalledModule module) {
    final result = state.moduleHealth[module.moduleId];
    if (result == null) return '';
    if (result.error.isNotEmpty) return '  ·  health: ${result.error}';
    final total = result.sources.length;
    if (total == 0) return '  ·  health: no sources';
    final ms = result.elapsedMs > 0 ? ' · ${result.elapsedMs} ms' : '';
    return '  ·  health: ${result.okCount}/$total sources OK$ms';
  }

  Future<void> _showHealth(InstalledModule module) async {
    await showDialog<void>(
      context: context,
      builder: (context) => _ModuleHealthDialog(module: module),
    );
  }

  Future<void> _toggleModuleSource(InstalledModule module) async {
    final state = context.read<AppState>();
    try {
      final ok = await state.switchModuleSource(module);
      if (!mounted) return;
      showSnack(
        context,
        ok ? 'Switched ${module.name} source.' : 'No counterpart source available.',
      );
    } on Object catch (e) {
      if (!mounted) return;
      showSnack(context, e.toString());
    }
  }

  Widget _sourceTagForModule(AppState state, InstalledModule module) {
    final secondary = module.moduleId.contains('@');
    final label = secondary ? 'Secondary' : 'Primary';
    return InkWell(
      onTap: () => _toggleModuleSource(module),
      borderRadius: BorderRadius.circular(6),
      child: Container(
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
      ),
    );
  }

  Future<void> _inspect(InstalledModule module) async {
    final contents = await ModulePackageRuntime.inspect(module.installPath);
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(module.name),
        content: SizedBox(
          width: double.maxFinite,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('${contents.files.length} files'),
              const SizedBox(height: 4),
              Text(
                contents.summary.isEmpty ? '(empty)' : contents.summary,
                style: const TextStyle(fontSize: 12, color: Colors.white54),
              ),
              const SizedBox(height: 12),
              Text(
                contents.describe(module.name),
                style: const TextStyle(fontSize: 13, height: 1.4),
              ),
              const SizedBox(height: 12),
              Flexible(
                child: SingleChildScrollView(
                  child: Text(
                    contents.files.take(60).join('\n'),
                    style: const TextStyle(
                      fontSize: 11,
                      fontFamily: 'monospace',
                      color: Colors.white38,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final snapshot = state.snapshot;

    if (state.loadingCatalogue && snapshot == null) {
      return const Center(child: const VesperLoader(size: 72));
    }
    if (snapshot == null) {
      return ListView(
        padding: const EdgeInsets.only(bottom: 24),
        children: [
          EmptyState(
            icon: Icons.cloud_off,
            title: 'Catalogue unreachable',
            body: state.catalogueError ?? 'No catalogue loaded.',
            action: FilledButton(
              onPressed: state.refreshCatalogue,
              child: const Text('Retry'),
            ),
          ),
          const SectionHeader('Stremio add-ons'),
          const StremioSourcesPanel(),
        ],
      );
    }

    final rawCatalogue = _catalogueForTab(state, _sourceTab);
    final catalogue = _moduleQuery.trim().isEmpty
        ? rawCatalogue
        : rawCatalogue
            .where((m) => _matchesModuleQuery(
                  '${m.title} ${m.version}',
                  _moduleQuery,
                ))
            .toList(growable: false);
    final updatable = _updatableModules(state)
        .where((m) => _moduleMatchesTab(m, _sourceTab, state))
        .toList(growable: false);
    final rawInstalled = _installedForTab(state, _sourceTab);
    final installed = _moduleQuery.trim().isEmpty
        ? rawInstalled
        : rawInstalled
            .where((m) => _matchesModuleQuery(
                  '${m.name} ${m.version}',
                  _moduleQuery,
                ))
            .toList(growable: false);
    final children = <Widget>[
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
            child: SegmentedButton<String>(
              segments: const [
                ButtonSegment<String>(value: 'primary', label: Text('Primary')),
                ButtonSegment<String>(value: 'secondary', label: Text('Secondary')),
              ],
              selected: <String>{_sourceTab},
              onSelectionChanged: (value) =>
                  setState(() => _sourceTab = value.first),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
            child: Text(
              _sourceTab == 'primary'
                  ? 'Primary link: ${_primarySource(state)?.url ?? state.snapshot?.repositoryUrl ?? ''}'
                  : 'Secondary link: ${_secondarySources(state).map((s) => s.url).join(', ')}',
              style: const TextStyle(color: Colors.white54, fontSize: 11.5),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
            child: TextField(
              decoration: InputDecoration(
                hintText: 'Search modules',
                prefixIcon: const Icon(Icons.search, size: 18),
                suffixIcon: _moduleQuery.isEmpty
                    ? null
                    : IconButton(
                        icon: const Icon(Icons.clear, size: 18),
                        onPressed: () => setState(() => _moduleQuery = ''),
                      ),
                isDense: true,
              ),
              onChanged: (v) => setState(() => _moduleQuery = v),
            ),
          ),
          if (_sourceTab == 'secondary' && _secondarySources(state).isEmpty)
            const Padding(
              padding: EdgeInsets.all(16),
              child: EmptyState(
                icon: Icons.link_off,
                title: 'No secondary repository',
                body: 'Add a secondary repository in Settings, then come back here.',
              ),
            ),
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 8, 16, 4),
            child: Text(
              'Vesper shows movies, series, anime and live TV modules only.',
              style: TextStyle(color: Colors.white54, fontSize: 12),
            ),
          ),
          if (_updatingAll)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
              child: Text(
                'Updating $_updateAllCurrent of $_updateAllTotal, $_updateAllName',
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
            )
          else if (updatable.length >= 1)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
              child: FilledButton.icon(
                onPressed: () => _updateAll(state, updatable),
                icon: const Icon(Icons.system_update_alt),
                label: Text('Update all (${updatable.length})'),
              ),
            ),
          if (!_updatingAll && _updateAllFailures.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '${_updateAllFailures.length} modules failed: ${_updateAllFailures.join(', ')}',
                    style: const TextStyle(color: Colors.redAccent),
                  ),
                  const SizedBox(height: 4),
                  OutlinedButton(
                    onPressed: () => _updateAll(state, _failedUpdateModules),
                    child: const Text('Retry'),
                  ),
                ],
              ),
            ),
          if (_updateAllMessage != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
              child: Text(
                _updateAllMessage!,
                style: const TextStyle(color: Color(0xFF39D2A4)),
              ),
            ),
          SectionHeader(
            'Catalogue',
            trailing: Text(
              '${catalogue.length} modules  ·  bundle ${snapshot.bundleVersion}',
              style: const TextStyle(color: Colors.white38, fontSize: 11.5),
            ),
          ),
          if (catalogue.isEmpty && _moduleQuery.trim().isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
              child: Text(
                'No module matches $_moduleQuery',
                style: const TextStyle(color: Colors.white54),
              ),
            ),
          for (final module in catalogue)
            ListTile(
              leading: _ModuleIcon(
                iconUrl: module.iconUrl,
                siteUrl: module.siteUrl,
              ),
              title: Text(
                moduleDisplayName(module.title, version: module.version),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(
                '${module.category}  ·  v${module.version}'
                '${module.sourceLabel.isEmpty ? '' : '  ·  ${module.sourceLabel}'}'
                '${module.purpose.isEmpty ? '' : '  ·  ${module.purpose}'}'
                '${isAccountGatedName(module.title, id: module.moduleId) ? '  ·  needs an account' : ''}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              trailing: _installing == module.moduleId
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: const VesperLoader(size: 24),
                    )
                  : () {
                      if (isAccountGatedName(module.title, id: module.moduleId)) {
                        return const Icon(Icons.lock_outline, color: Colors.white38);
                      }
                      final installed = _installedForModule(state, module);
                      final needsUpdate = installed != null &&
                          installed.pinnedVersion == null &&
                          compareVersions(module.version, installed.version) > 0;
                      if (needsUpdate) {
                        return IconButton(
                          tooltip: 'Update',
                          icon: const Icon(Icons.system_update_alt),
                          onPressed: module.checksum == null
                              ? null
                              : () => _install(state, module),
                        );
                      }
                      if (_installedForModule(state, module) != null) {
                        return const Icon(Icons.check_circle, color: Color(0xFF39D2A4));
                      }
                      return IconButton(
                        tooltip: 'Install',
                        icon: const Icon(Icons.add_circle_outline),
                        onPressed: module.checksum == null
                            ? null
                            : () => _install(state, module),
                      );
                    }(),
            ),
          if (installed.isNotEmpty) ...[
            const SectionHeader('Installed'),
            for (final module in installed)
              ListTile(
                leading: _ModuleIcon(
                iconUrl: module.iconUrl,
                siteUrl: module.siteUrl,
              ),
                title: Text(
                  moduleDisplayName(module.name, version: module.version),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text(
                  'v${module.version}  ·  '
                  '${module.enabled ? 'enabled' : 'disabled'}'
                  '${module.pinnedVersion != null ? '  ·  pinned to v${module.pinnedVersion}' : ''}'
                  '${module.rollbackVersion != null ? '  ·  rollback: v${module.rollbackVersion}' : ''}'
                  '${_healthSuffix(state, module)}',
                ),
                onTap: () => _inspect(module),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _sourceTagForModule(state, module),
                    const SizedBox(width: 4),
                    Switch(
                      value: module.enabled,
                      onChanged: (value) =>
                          state.setModuleEnabled(module, value),
                    ),
                    PopupMenuButton<String>(
                      tooltip: 'Module actions',
                      icon: const Icon(Icons.more_vert),
                      onSelected: (action) async {
                        switch (action) {
                          case 'health':
                            await _showHealth(module);
                            break;
                          case 'rollback':
                            try {
                              await state.rollbackModule(module);
                              if (!context.mounted) return;
                              showSnack(context, 'Rolled back to v${module.rollbackVersion}.');
                            } on Object catch (error) {
                              if (!context.mounted) return;
                              showSnack(context, error.toString());
                            }
                            break;
                          case 'pinVersion':
                            try {
                              if (module.pinnedVersion != null) {
                                await state.unpinModuleVersion(module);
                              } else {
                                await state.pinModuleVersion(module);
                              }
                              if (!context.mounted) return;
                              showSnack(
                                context,
                                module.pinnedVersion != null
                                    ? 'Version unpinned.'
                                    : 'Pinned to v${module.version}.',
                              );
                            } on Object catch (error) {
                              if (!context.mounted) return;
                              showSnack(context, error.toString());
                            }
                            break;
                          case 'pin':
                            await state.setModulePinned(module, !module.pinned);
                            break;
                          case 'remove':
                            await state.uninstallModule(module);
                            break;
                        }
                      },
                      itemBuilder: (context) => [
                        const PopupMenuItem(
                          value: 'health',
                          child: Text('Module health'),
                        ),
                        if (module.rollbackVersion != null)
                          PopupMenuItem(
                            value: 'rollback',
                            child: Text(
                              'Roll back to v${module.rollbackVersion}',
                            ),
                          ),
                        PopupMenuItem(
                          value: 'pinVersion',
                          child: Text(
                            module.pinnedVersion != null
                                ? 'Unpin version'
                                : 'Pin current version',
                          ),
                        ),
                        PopupMenuItem(
                          value: 'pin',
                          child: Text(
                            module.pinned ? 'Unpin from Home' : 'Pin to Home',
                          ),
                        ),
                        const PopupMenuItem(
                          value: 'remove',
                          child: Text('Remove module'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
          ],
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 22, 16, 8),
            child: Text(
              'Source: ${snapshot.repository.name} '
              '(${snapshot.repositoryUrl})\n'
              'Checksums come from SHA256SUMS. Module signatures are verified '
              'against the pinned catalogue key before install.',
              style: const TextStyle(
                fontSize: 11,
                color: Colors.white30,
                height: 1.5,
              ),
            ),
          ),
    ];
    if (widget.embedded) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: children,
      );
    }
    return RefreshIndicator(
      onRefresh: state.refreshCatalogue,
      child: ListView(
        padding: const EdgeInsets.only(bottom: 24),
        children: children,
      ),
    );
  }

  // Icons are resolved asynchronously (published URL or site fallback) and
  // cached on the phone, so the list never blocks on the network.
}

class _ModuleIcon extends StatefulWidget {
  const _ModuleIcon({required this.iconUrl, this.siteUrl = ''});

  final String iconUrl;
  final String siteUrl;

  @override
  State<_ModuleIcon> createState() => _ModuleIconState();
}

class _ModuleIconState extends State<_ModuleIcon> {
  late Future<String?> _future;

  @override
  void initState() {
    super.initState();
    _future = ModuleIconResolver.resolve(
      iconUrl: widget.iconUrl,
      siteUrl: widget.siteUrl,
    );
  }

  @override
  void didUpdateWidget(covariant _ModuleIcon oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.iconUrl != widget.iconUrl ||
        oldWidget.siteUrl != widget.siteUrl) {
      _future = ModuleIconResolver.resolve(
        iconUrl: widget.iconUrl,
        siteUrl: widget.siteUrl,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<String?>(
      future: _future,
      builder: (context, snap) {
        final url = snap.data;
        if (url == null || url.isEmpty) {
          return const CircleAvatar(
            backgroundColor: Color(0xFF1C1E27),
            child: Icon(Icons.extension, size: 18),
          );
        }
        return CircleAvatar(
          backgroundColor: const Color(0xFF1C1E27),
          backgroundImage: NetworkImage(url),
          onBackgroundImageError: (_, __) {},
        );
      },
    );
  }
}

class _ModuleHealthDialog extends StatefulWidget {
  const _ModuleHealthDialog({required this.module});

  final InstalledModule module;

  @override
  State<_ModuleHealthDialog> createState() => _ModuleHealthDialogState();
}

class _ModuleHealthDialogState extends State<_ModuleHealthDialog> {
  bool _running = false;
  PluginSourceDiagnostics? _result;
  String? _error;

  @override
  void initState() {
    super.initState();
    final cached =
        context.read<AppState>().moduleHealth[widget.module.moduleId];
    if (cached != null) {
      _result = cached;
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) => _run());
    }
  }

  Future<void> _run() async {
    if (_running) return;
    setState(() {
      _running = true;
      _error = null;
    });
    try {
      final result = await context.read<AppState>().checkModuleHealth(widget.module);
      if (!mounted) return;
      setState(() {
        _result = result;
        _running = false;
      });
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.toString();
        _running = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text('${widget.module.name} health'),
      content: SizedBox(
        width: double.maxFinite,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (_running) const LinearProgressIndicator(),
            if (_running)
              const Padding(
                padding: EdgeInsets.only(top: 12),
                child: Text('Probing…'),
              ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(_error!, style: const TextStyle(color: Colors.redAccent)),
              ),
            if (!_running && _result != null) ...[
              const SizedBox(height: 8),
              PluginDiagnosticsCard(result: _result!),
            ],
            if (!_running && _result == null && _error == null)
              const Padding(
                padding: EdgeInsets.only(top: 12),
                child: Text('No health data yet.'),
              ),
          ],
        ),
      ),
      actions: [
        if (!_running &&
            _result != null &&
            (_result!.error.isNotEmpty || _result!.hasFailure) &&
            widget.module.rollbackVersion != null)
          TextButton(
            onPressed: () async {
              try {
                await context.read<AppState>().rollbackModule(widget.module);
                if (!context.mounted) return;
                Navigator.of(context).pop();
                showSnack(
                  context,
                  'Rolled back to v${widget.module.rollbackVersion}.',
                );
              } on Object catch (error) {
                if (!context.mounted) return;
                showSnack(context, error.toString());
              }
            },
            child: const Text('Roll back'),
          ),
        TextButton(
          onPressed: _running ? null : _run,
          child: const Text('Re-run'),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Close'),
        ),
      ],
    );
  }
}
