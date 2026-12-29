import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../core/app_state.dart';
import '../core/db/app_database.dart';
import '../core/models.dart';
import 'detail_screen.dart';
import 'widgets.dart';

class LibraryScreen extends StatefulWidget {
  const LibraryScreen({super.key});

  @override
  State<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends State<LibraryScreen> {
  final TextEditingController _searchController = TextEditingController();
  String _query = '';
  String _filter = 'all';
  String _sort = 'lastWatched';

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final items = state.library;

    // Group saved entries by title so a title with several saved episodes
    // shows one card with a "+N" chip.
    final groups = <String, List<SavedItem>>{};
    for (final saved in items) {
      groups.putIfAbsent(saved.title, () => <SavedItem>[]).add(saved);
    }

    var titles = groups.keys.toList();
    if (_query.trim().isNotEmpty) {
      final q = _query.toLowerCase();
      titles = titles.where((t) => t.toLowerCase().contains(q)).toList();
    }
    // Filter by type from payload (best effort).
    titles = titles.where((title) {
      final saved = groups[title]!.first;
      String type = '';
      try {
        final decoded = jsonDecode(saved.payload);
        if (decoded is Map) type = (decoded['type'] ?? '').toString().toLowerCase();
      } on Object {
        // ignore
      }
      switch (_filter) {
        case 'movies':
          return type == 'movie';
        case 'series':
          return type == 'series' || type == 'tv';
        case 'anime':
          return type == 'anime';
        default:
          return true;
      }
    }).toList();

    // Sort.
    switch (_sort) {
      case 'title':
        titles.sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
        break;
      case 'added':
        titles.sort((a, b) {
          final da = groups[a]!.first.addedAt;
          final db = groups[b]!.first.addedAt;
          return db.compareTo(da);
        });
        break;
      default:
        titles.sort((a, b) {
          final da = groups[a]!.first.addedAt;
          final db = groups[b]!.first.addedAt;
          return db.compareTo(da);
        });
    }

    if (items.isEmpty) {
      return const EmptyState(
        icon: Icons.bookmark_border,
        title: 'Nothing saved yet',
        body: 'Open a title and tap the bookmark to keep it here.',
      );
    }

    return SafeArea(
      top: true,
      bottom: false,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: Row(
            children: [
              Container(
                width: 32,
                height: 32,
                decoration: BoxDecoration(
                  color: const Color(0xFF2979FF),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: const Icon(Icons.play_arrow, color: Colors.white, size: 18),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Container(
                  height: 44,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  decoration: BoxDecoration(
                    color: const Color(0xFF1C1E27),
                    borderRadius: BorderRadius.circular(22),
                  ),
                  child: TextField(
                    controller: _searchController,
                    onChanged: (v) => setState(() => _query = v),
                    decoration: const InputDecoration(
                      border: InputBorder.none,
                      hintText: 'You can search anything...',
                      hintStyle: TextStyle(color: Colors.white54),
                      suffixIcon: Icon(Icons.search, color: Colors.white54),
                      contentPadding: EdgeInsets.symmetric(vertical: 10),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
          child: Row(
            children: [
              PopupMenuButton<String>(
                initialValue: _filter,
                onSelected: (v) => setState(() => _filter = v),
                itemBuilder: (context) => const [
                  PopupMenuItem(value: 'all', child: Text('All')),
                  PopupMenuItem(value: 'movies', child: Text('Movies')),
                  PopupMenuItem(value: 'series', child: Text('Series')),
                  PopupMenuItem(value: 'anime', child: Text('Anime')),
                  PopupMenuItem(value: 'downloaded', child: Text('Downloaded')),
                  PopupMenuItem(value: 'watchlist', child: Text('Watchlist')),
                ],
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(
                    border: Border.all(color: Colors.white24),
                    borderRadius: BorderRadius.circular(20),
                    color: const Color(0xFF1C1E27),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(_filterLabel(_filter), style: const TextStyle(color: Colors.white)),
                      const SizedBox(width: 4),
                      const Icon(Icons.arrow_drop_down, color: Colors.white70, size: 18),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 8),
              PopupMenuButton<String>(
                initialValue: _sort,
                onSelected: (v) => setState(() => _sort = v),
                itemBuilder: (context) => const [
                  PopupMenuItem(value: 'lastWatched', child: Text('By Last Watched')),
                  PopupMenuItem(value: 'added', child: Text('By Added')),
                  PopupMenuItem(value: 'title', child: Text('A to Z')),
                ],
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(
                    color: const Color(0xFF2979FF),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(_sortLabel(_sort), style: const TextStyle(color: Colors.white)),
                      const SizedBox(width: 4),
                      const Icon(Icons.arrow_drop_down, color: Colors.white, size: 18),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: titles.isEmpty
              ? const Center(child: Text('No matches', style: TextStyle(color: Colors.white54)))
              : GridView.builder(
                  padding: const EdgeInsets.all(12),
                  gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 3,
                    mainAxisSpacing: 10,
                    crossAxisSpacing: 10,
                    childAspectRatio: 0.62,
                  ),
                  itemCount: titles.length,
                  itemBuilder: (context, index) {
                    final title = titles[index];
                    final group = groups[title]!;
                    final saved = group.first;
                    return _LibraryCard(
                      saved: saved,
                      extra: group.length - 1,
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
                          item = MediaItem.fromJson(jsonDecode(saved.payload) as Map<String, dynamic>);
                        } on Object {
                          item = MediaItem(id: saved.key, title: saved.title, poster: saved.poster);
                        }
                        Navigator.of(context).push(
                          MaterialPageRoute(builder: (_) => DetailScreen(module: module, item: item)),
                        );
                      },
                    );
                  },
                ),
        ),
      ],
      ),
    );
  }

  InstalledModule? _moduleFor(AppState state, String moduleId) {
    for (final module in state.installed) {
      if (module.moduleId == moduleId) return module;
    }
    return null;
  }

  String _filterLabel(String f) {
    switch (f) {
      case 'movies':
        return 'Movies';
      case 'series':
        return 'Series';
      case 'anime':
        return 'Anime';
      case 'downloaded':
        return 'Downloaded';
      case 'watchlist':
        return 'Watchlist';
      default:
        return 'All';
    }
  }

  String _sortLabel(String s) {
    switch (s) {
      case 'title':
        return 'A to Z';
      case 'added':
        return 'By Added';
      default:
        return 'By Last Watched';
    }
  }
}

class _LibraryCard extends StatelessWidget {
  const _LibraryCard({required this.saved, required this.extra, required this.onTap});
  final SavedItem saved;
  final int extra;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: Stack(
          fit: StackFit.expand,
          children: [
            saved.poster != null && saved.poster!.isNotEmpty
                ? Image.network(saved.poster!, fit: BoxFit.cover,
                    errorBuilder: (_, __, ___) => _placeholder(saved.title))
                : _placeholder(saved.title),
            if (extra > 0)
              Positioned(
                top: 6,
                right: 6,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    '+$extra',
                    style: const TextStyle(color: Colors.black, fontSize: 11, fontWeight: FontWeight.w700),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _placeholder(String title) {
    final letter = title.trim().isEmpty ? '?' : title.trim()[0].toUpperCase();
    return Container(
      color: const Color(0xFF1C1E27),
      alignment: Alignment.center,
      child: Text(letter, style: const TextStyle(color: Colors.white70, fontSize: 28, fontWeight: FontWeight.w700)),
    );
  }
}
