import 'package:material_ui/material_ui.dart';

import '../core/models.dart';

/// A scrollable list of episodes or live channels shown in the player.
class PlayerQueueSheet extends StatefulWidget {
  const PlayerQueueSheet({
    super.key,
    this.episodes = const <Episode>[],
    this.channels = const <MediaItem>[],
    this.items,
    this.currentIndex = 0,
    this.current,
    this.selectedIndex,
    this.isLive = false,
    this.onSelected,
    this.onTap,
    this.onEpisodeSelected,
    this.onEpisodeChange,
    this.title,
    this.favoriteIds = const <String>{},
    this.onToggleFavorite,
  });

  final List<Episode> episodes;
  final List<MediaItem> channels;
  final List<Object>? items;
  final int currentIndex;
  final int? current;
  final int? selectedIndex;
  final bool isLive;
  final ValueChanged<int>? onSelected;
  final ValueChanged<int>? onTap;
  final ValueChanged<int>? onEpisodeSelected;
  final ValueChanged<int>? onEpisodeChange;
  final String? title;
  final Set<String> favoriteIds;
  final ValueChanged<String>? onToggleFavorite;

  @override
  State<PlayerQueueSheet> createState() => _PlayerQueueSheetState();
}

typedef QueueSheet = PlayerQueueSheet;
typedef EpisodeQueueSheet = PlayerQueueSheet;

class _QueueEntry {
  const _QueueEntry({
    required this.index,
    required this.id,
    required this.title,
    this.number = 0,
    this.imageUrl,
    this.isLive = false,
  });

  final int index;
  final String id;
  final String title;
  final int number;
  final String? imageUrl;
  final bool isLive;
}

class _PlayerQueueSheetState extends State<PlayerQueueSheet> {
  final ScrollController _controller = ScrollController();
  String _query = '';
  bool _favoritesOnly = false;
  late Set<String> _favorites;

  int get _currentIndex =>
      widget.selectedIndex ?? widget.current ?? widget.currentIndex;

  ValueChanged<int>? get _callback =>
      widget.onSelected ?? widget.onTap ?? widget.onEpisodeSelected ?? widget.onEpisodeChange;

  List<_QueueEntry> get _entries {
    if (widget.items != null && widget.items!.isNotEmpty) {
      final out = <_QueueEntry>[];
      for (var i = 0; i < widget.items!.length; i++) {
        final item = widget.items![i];
        if (item is Episode) {
          out.add(_QueueEntry(
            index: i,
            id: item.id,
            title: item.title,
            number: item.number,
            imageUrl: item.thumbnail,
            isLive: widget.isLive,
          ));
        } else if (item is MediaItem) {
          out.add(_QueueEntry(
            index: i,
            id: item.id,
            title: item.title,
            imageUrl: item.poster,
            isLive: widget.isLive,
          ));
        } else {
          out.add(_QueueEntry(index: i, id: item.toString(), title: item.toString(), isLive: widget.isLive));
        }
      }
      return out;
    }
    if (widget.channels.isNotEmpty) {
      return widget.channels
          .asMap()
          .entries
          .map((e) => _QueueEntry(
                index: e.key,
                id: e.value.id,
                title: e.value.title,
                imageUrl: e.value.poster,
                isLive: widget.isLive,
              ))
          .toList(growable: false);
    }
    return widget.episodes
        .asMap()
        .entries
        .map((e) => _QueueEntry(
              index: e.key,
              id: e.value.id,
              title: e.value.title,
              number: e.value.number,
              imageUrl: e.value.thumbnail,
              isLive: widget.isLive,
            ))
        .toList(growable: false);
  }

  @override
  void initState() {
    super.initState();
    _favorites = Set<String>.from(widget.favoriteIds);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_controller.hasClients || _entries.isEmpty) return;
      final index = _currentIndex.clamp(0, _entries.length - 1);
      final offset = (index * 72.0).clamp(0.0, _controller.position.maxScrollExtent);
      _controller.jumpTo(offset);
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  List<_QueueEntry> get _filteredEntries {
    var out = _entries;
    if (_favoritesOnly) {
      out = out.where((e) => _favorites.contains(e.id)).toList();
    }
    if (_query.trim().isNotEmpty) {
      final q = _query.trim().toLowerCase();
      out = out.where((e) => e.title.toLowerCase().contains(q)).toList();
    }
    return out;
  }

  void _scrollToCurrent() {
    if (!_controller.hasClients || _entries.isEmpty) return;
    final index = widget.selectedIndex ?? widget.current ?? widget.currentIndex;
    final offset = (index * 72.0).clamp(0.0, _controller.position.maxScrollExtent);
    _controller.animateTo(offset, duration: const Duration(milliseconds: 250), curve: Curves.easeOut);
  }

  @override
  Widget build(BuildContext context) {
    final entries = _filteredEntries;
    final isLive = widget.isLive || _entries.any((e) => e.isLive);
    return SafeArea(
      child: SizedBox(
        height: MediaQuery.sizeOf(context).height * 0.6,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 4),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      widget.title ?? (isLive ? 'Channels' : 'Queue'),
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.my_location),
                    tooltip: 'Jump to current',
                    onPressed: _scrollToCurrent,
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
              child: TextField(
                decoration: const InputDecoration(
                  hintText: 'Search',
                  prefixIcon: Icon(Icons.search),
                  isDense: true,
                ),
                onChanged: (v) => setState(() => _query = v),
              ),
            ),
            if (widget.onToggleFavorite != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
                child: FilterChip(
                  label: const Text('Favorites'),
                  selected: _favoritesOnly,
                  onSelected: (v) => setState(() => _favoritesOnly = v),
                ),
              ),
            Expanded(
              child: entries.isEmpty
                  ? const Center(
                      child: Text('Empty: no episodes or channels.'),
                    )
                  : ListView.builder(
                      controller: _controller,
                      itemCount: entries.length,
                      itemBuilder: (context, i) {
                        final entry = entries[i];
                        final current = i == _currentIndex;
                        return ListTile(
                          selected: current,
                          selectedTileColor: const Color(0xFF4C8DFF).withValues(alpha: 0.18),
                          leading: entry.imageUrl == null || entry.imageUrl!.isEmpty
                              ? (entry.isLive
                                  ? const Icon(Icons.live_tv)
                                  : (entry.number > 0
                                      ? Text('${entry.number}')
                                      : const Icon(Icons.play_circle_outline)))
                              : CircleAvatar(
                                  backgroundImage: NetworkImage(entry.imageUrl!),
                                  onBackgroundImageError: (_, __) {},
                                ),
                          title: Text(entry.title),
                          subtitle: entry.isLive
                              ? null
                              : (entry.number > 0 ? Text('Episode ${entry.number}') : null),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (widget.onToggleFavorite != null)
                                IconButton(
                                  icon: Icon(
                                    _favorites.contains(entry.id)
                                        ? Icons.star
                                        : Icons.star_border,
                                    size: 20,
                                  ),
                                  onPressed: () {
                                    widget.onToggleFavorite?.call(entry.id);
                                    setState(() {
                                      if (_favorites.contains(entry.id)) {
                                        _favorites.remove(entry.id);
                                      } else {
                                        _favorites.add(entry.id);
                                      }
                                    });
                                  },
                                ),
                              if (current) const Icon(Icons.check, color: Color(0xFF4C8DFF)),
                            ],
                          ),
                          onTap: () => _callback?.call(i),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
