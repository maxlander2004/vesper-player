import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../core/app_state.dart';
import '../core/db/app_database.dart';
import '../core/models.dart';
import 'detail_screen.dart';
import 'widgets.dart';

class LibraryScreen extends StatelessWidget {
  const LibraryScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final items = state.library;

    if (items.isEmpty) {
      return const EmptyState(
        icon: Icons.bookmark_border,
        title: 'Nothing saved yet',
        body: 'Open a title and tap the bookmark to keep it here. Saved titles '
            'stay on this device; there is no account and no sync.',
      );
    }

    return ListView.separated(
      padding: const EdgeInsets.symmetric(vertical: 8),
      itemCount: items.length,
      separatorBuilder: (_, __) => const Divider(height: 1, indent: 76),
      itemBuilder: (context, index) {
        final saved = items[index];
        final module = _moduleFor(state, saved.moduleId);
        return ListTile(
          onTap: () {
            final module = _moduleFor(state, saved.moduleId);
            if (module == null) {
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('Plugin not installed for this title.')),
              );
              return;
            }
            MediaItem item;
            try {
              item = MediaItem.fromJson(
                  jsonDecode(saved.payload) as Map<String, dynamic>);
            } on Exception catch (error) { debugPrint('library_screen: decode saved payload: $error');
              item = MediaItem(id: saved.key, title: saved.title, poster: saved.poster);
            }
            Navigator.of(context).push(
              MaterialPageRoute(
                builder: (_) => DetailScreen(module: module, item: item),
              ),
            );
          },
          leading: SizedBox(
            width: 44,
            height: 66,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: PosterThumb(url: saved.poster, title: saved.title),
            ),
          ),
          title: Text(saved.title, maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: Text(module?.name ?? 'Module not installed'),
          trailing: IconButton(
            tooltip: 'Remove',
            icon: const Icon(Icons.delete_outline),
            onPressed: () => state.removeFromLibrary(saved),
          ),
        );
      },
    );
  }

  InstalledModule? _moduleFor(AppState state, String moduleId) {
    for (final module in state.installed) {
      if (module.moduleId == moduleId) return module;
    }
    return null;
  }
}

/// Small fixed-size poster used in list rows.
class PosterThumb extends StatelessWidget {
  const PosterThumb({super.key, this.url, required this.title});

  final String? url;
  final String title;

  @override
  Widget build(BuildContext context) {
    final fallback = Container(
      color: const Color(0xFF1C1E27),
      alignment: Alignment.center,
      child: Text(
        title.isEmpty ? '?' : title.characters.first.toUpperCase(),
        style: const TextStyle(color: Colors.white38, fontSize: 16),
      ),
    );
    final source = url;
    if (source == null || source.isEmpty) return fallback;
    return Image.network(
      source,
      fit: BoxFit.cover,
      errorBuilder: (_, __, ___) => fallback,
    );
  }
}
