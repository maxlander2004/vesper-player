import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../core/app_state.dart';
import '../core/plugin/stremio_addon.dart';
import 'widgets.dart';

/// Per-source toggles for Stremio JSON add-ons, shared by Modules and Settings.
///
/// Shows the fixed source hierarchy (Primary Home, Secondary Home, stream-only,
/// optional/paid, direct HTTP) and the quality window each source gives in its
/// name, e.g. `TorrentClaw 480p-1080p`.
class StremioSourcesPanel extends StatelessWidget {
  const StremioSourcesPanel({super.key});

  static const List<String> _roleOrder = <String>[
    StremioRoles.primaryHome,
    StremioRoles.secondaryHome,
    StremioRoles.directHttp,
  ];

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final sources = state.stremioSources;
    final children = <Widget>[
      const Padding(
        padding: EdgeInsets.fromLTRB(16, 8, 16, 4),
        child: Text(
          'Stremio add-ons use the JSON manifest protocol and do not touch '
          'signed .zip module verification.',
          style: TextStyle(color: Colors.white54, fontSize: 12),
        ),
      ),
    ];
    for (final role in _roleOrder) {
      final group =
          sources.where((s) => s.role == role).toList(growable: false);
      if (group.isEmpty) continue;
      children.add(SectionHeader(StremioRoles.label(role)));
      if (role == StremioRoles.directHttp) {
        children.add(
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Text(
              'Free direct HTTP/HLS sources — no debrid, no seeders/peers. '
              'Supports streaming and downloading.',
              style: TextStyle(color: Colors.white54, fontSize: 12),
            ),
          ),
        );
      }
      if (role == StremioRoles.secondaryHome) {
        children.add(
          SwitchListTile(
            title: const Text('Show Secondary Home rows'),
            subtitle: const Text(
              'Turn off to hide Streaming Catalogs and TMDB rows from Home '
              'without disabling the source.',
            ),
            value: state.showStremioSecondaryHome,
            onChanged: state.setShowStremioSecondaryHome,
          ),
        );
      }
      for (final source in group) {
        children.add(_SourceTile(source: source));
      }
    }
    children.addAll(<Widget>[
      SwitchListTile(
        title: const Text('Show qualities below 480p and above 1080p'),
        subtitle: const Text(
          'Off: keep 480p–1080p. On: also list 360p, 4K and other qualities.',
        ),
        value: state.showStremioAllQualities,
        onChanged: state.setShowStremioAllQualities,
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 20),
        child: OutlinedButton.icon(
          onPressed: () => _editSource(context, state, null),
          icon: const Icon(Icons.add),
          label: const Text('Add Stremio add-on'),
        ),
      ),
    ]);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: children,
    );
  }
}

class _SourceTile extends StatelessWidget {
  const _SourceTile({required this.source});

  final StremioAddonSource source;

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final label = state.stremioLabel(source);
    return ListTile(
      leading: Icon(
        switch (source.role) {
          StremioRoles.primaryHome => Icons.home_outlined,
          StremioRoles.secondaryHome => Icons.layers_outlined,
          StremioRoles.streamOnly => Icons.stream,
          StremioRoles.optional => Icons.lock_outline,
          _ => Icons.link,
        },
        size: 20,
      ),
      title: Text(
        label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Text(
        source.id == 'penguplay'
            ? 'Needs a free PenguPlay account.\n${source.hasUrl ? source.url : 'Set manifest URL'}'
            : (source.hasUrl ? source.url : 'Set manifest URL'),
        maxLines: 3,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: 11.5,
          color: source.hasUrl ? Colors.white54 : Colors.orangeAccent,
        ),
      ),
      onTap: () => _editSource(context, state, source),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Switch(
            value: source.enabled,
            onChanged: (value) => state.setStremioSourceEnabled(source.id, value),
          ),
          IconButton(
            tooltip: 'Edit manifest URL',
            icon: const Icon(Icons.edit_outlined, size: 18),
            onPressed: () => _editSource(context, state, source),
          ),
        ],
      ),
    );
  }
}

Future<void> _editSource(
  BuildContext context,
  AppState state,
  StremioAddonSource? source,
) async {
  final nameController = TextEditingController(text: source?.name ?? '');
  final urlController = TextEditingController(text: source?.url ?? '');
  var role = source?.role ?? StremioRoles.primaryHome;
  final builtin = source?.builtin ?? false;
  final saved = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => StatefulBuilder(
      builder: (dialogContext, setState) => AlertDialog(
        title: Text(source == null ? 'Add Stremio add-on' : 'Stremio add-on'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (!builtin)
                TextField(
                  controller: nameController,
                  decoration: const InputDecoration(
                    labelText: 'Name',
                    hintText: 'TorrentClaw',
                  ),
                ),
              TextField(
                controller: urlController,
                autofocus: true,
                keyboardType: TextInputType.url,
                decoration: const InputDecoration(
                  labelText: 'Manifest URL',
                  hintText: 'https://addon.example.com/manifest.json',
                ),
              ),
              if (source == null) ...<Widget>[
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  initialValue: role,
                  decoration: const InputDecoration(labelText: 'Role'),
                  items: [
                    for (final r in <String>[
                      StremioRoles.primaryHome,
                      StremioRoles.secondaryHome,
                      StremioRoles.directHttp,
                    ])
                      DropdownMenuItem(
                        value: r,
                        child: Text(StremioRoles.label(r)),
                      ),
                  ],
                  onChanged: (value) {
                    if (value != null) setState(() => role = value);
                  },
                ),
              ] else
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      'Role: ${StremioRoles.label(source.role)}  ·  '
                      '${state.stremioLabel(source)}',
                      style: const TextStyle(color: Colors.white60, fontSize: 12),
                    ),
                  ),
                ),
            ],
          ),
        ),
        actions: [
          if (source != null && !builtin)
            TextButton(
              onPressed: () async {
                await state.removeStremioSource(source.id);
                if (dialogContext.mounted) Navigator.of(dialogContext).pop(true);
              },
              child: const Text('Remove'),
            ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () async {
              final url = urlController.text.trim();
              if (!isValidAddonUrl(url)) {
                showSnack(dialogContext, 'Enter a valid http(s) manifest URL.');
                return;
              }
              final name = builtin
                  ? source!.name
                  : (nameController.text.trim().isEmpty
                      ? Uri.tryParse(normalizeAddonBaseUrl(url))?.host ?? 'Add-on'
                      : nameController.text.trim());
              if (source == null) {
                final id = 'custom_${DateTime.now().microsecondsSinceEpoch}';
                await state.upsertStremioSource(StremioAddonSource(
                  id: id,
                  name: name,
                  url: url,
                  role: role,
                  enabled: true,
                ));
              } else {
                await state.upsertStremioSource(
                  source.copyWith(name: name, url: url),
                );
              }
              if (dialogContext.mounted) Navigator.of(dialogContext).pop(true);
            },
            child: const Text('Save'),
          ),
        ],
      ),
    ),
  );
  nameController.dispose();
  urlController.dispose();
  if (saved == true && context.mounted) {
    showSnack(context, 'Stremio add-on saved.');
  }
}

class StremioAddonsScreen extends StatelessWidget {
  const StremioAddonsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Stremio add-ons')),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 24),
        children: [
          const StremioSourcesPanel(),
        ],
      ),
    );
  }
}
