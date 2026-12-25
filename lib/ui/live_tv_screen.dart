import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:provider/provider.dart';

import '../core/app_state.dart';
import '../core/db/app_database.dart';
import '../core/live_tv.dart';
import '../core/models.dart';
import 'player_screen.dart';

const List<String> _liveCategories = <String>[
  'News',
  'Sports',
  'Movies',
  'Music',
  'Kids',
  'Documentary',
  'Religious',
  'Entertainment',
];

class LiveTvScreen extends StatefulWidget {
  const LiveTvScreen({super.key});

  @override
  State<LiveTvScreen> createState() => _LiveTvScreenState();
}

class _LiveTvScreenState extends State<LiveTvScreen> {
  List<LiveChannel> _channels = const <LiveChannel>[];
  bool _loading = false;
  String? _error;
  String _query = '';
  String? _country;
  String? _category;
  DateTime? _lastFetch;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<File> _cacheFile() async {
    final dir = await getApplicationDocumentsDirectory();
    return File('${dir.path}/live_channels_cache.json');
  }

  Future<void> _load({bool force = false}) async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final file = await _cacheFile();
      if (!force && await file.exists()) {
        final raw = await file.readAsString();
        final decoded = jsonDecode(raw);
        if (decoded is Map && decoded['channels'] is List) {
          _channels = (decoded['channels'] as List)
              .whereType<Map>()
              .map((m) => LiveChannel.fromJson(Map<String, dynamic>.from(m)))
              .toList(growable: false);
          _lastFetch = DateTime.tryParse(decoded['fetchedAt']?.toString() ?? '');
        }
      }
      final stale = _lastFetch == null ||
          DateTime.now().difference(_lastFetch!) > const Duration(days: 1);
      if (force || stale || _channels.isEmpty) {
        await _fetch();
      }
    } catch (e) {
      if (_channels.isEmpty) {
        _error = 'Could not load channels. Check your connection.';
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _fetch() async {
    try {
      final dio = Dio();
      final channelsResp = await dio.get(
        'https://iptv-org.github.io/api/channels.json',
      );
      final streamsResp = await dio.get(
        'https://iptv-org.github.io/api/streams.json',
      );
      final channels = channelsResp.data is List ? channelsResp.data as List : const [];
      final streams = streamsResp.data is List ? streamsResp.data as List : const [];
      final mapped = mapIptvChannels(channels, streams);
      _channels = mapped;
      _lastFetch = DateTime.now();
      final file = await _cacheFile();
      await file.writeAsString(jsonEncode({
        'fetchedAt': _lastFetch!.toIso8601String(),
        'channels': mapped.map((c) => c.toJson()).toList(),
      }));
      _error = null;
    } catch (e) {
      if (_channels.isEmpty) {
        _error = 'No connection. Try again when online.';
      } else {
        _error = 'Offline. Showing saved channels.';
      }
    }
  }

  Set<String> _favourites(BuildContext context) {
    final state = context.watch<AppState>();
    final raw = state.settings['liveFavourites'];
    if (raw == null || raw.trim().isEmpty) return <String>{};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is List) return decoded.map((e) => e.toString()).toSet();
    } catch (_) {}
    return <String>{};
  }

  Future<void> _toggleFavourite(BuildContext context, String id) async {
    final state = context.read<AppState>();
    final set = _favourites(context);
    if (set.contains(id)) {
      set.remove(id);
    } else {
      set.add(id);
    }
    await state.setSetting('liveFavourites', jsonEncode(set.toList()));
  }

  Future<void> _playChannel(BuildContext context, LiveChannel channel) async {
    final state = context.read<AppState>();
    if (channel.streamUrl != null && channel.streamUrl!.isNotEmpty) {
      final module = InstalledModule(
        moduleId: 'live',
        name: 'Live TV',
        installPath: '',
        installedAt: DateTime.now(),
      );
      final item = MediaItem(
        id: channel.id,
        title: channel.name,
        poster: channel.logo,
        isLive: true,
      );
      final source = StreamSource(
        url: channel.streamUrl!,
        type: 'hls',
        quality: 'auto',
      );
      if (!mounted) return;
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => PlayerScreen(
            module: module,
            item: item,
            source: source,
          ),
        ),
      );
      return;
    }
    // Module-provided live channels: resolve through the module runtime.
    final module = state.installed.firstWhere(
      (m) => m.moduleId == channel.source,
      orElse: () => state.installed.isNotEmpty
          ? state.installed.first
          : InstalledModule(
              moduleId: 'live',
              name: 'Live TV',
              installPath: '',
              installedAt: DateTime.now(),
            ),
    );
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);
    try {
      final runtime = await state.runtimeFor(module);
      final item = MediaItem(id: channel.id, title: channel.name, isLive: true);
      final sources = await runtime.sources(item);
      if (sources.isEmpty || !mounted) return;
      await navigator.push(
        MaterialPageRoute<void>(
          builder: (_) => PlayerScreen(
            module: module,
            item: item,
            source: sources.first,
            sources: sources,
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      messenger.showSnackBar(
        SnackBar(content: Text(e.toString())),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final favourites = _favourites(context);
    final countries = _channels.map((c) => c.country).toSet().toList()..sort();
    final filtered = filterLiveChannels(
      _channels,
      country: _country,
      category: _category,
      query: _query,
    );
    final favChannels =
        _channels.where((c) => favourites.contains(c.id)).toList();

    return RefreshIndicator(
      onRefresh: () => _load(force: true),
      child: ListView(
        padding: const EdgeInsets.all(12),
        children: [
          TextField(
            decoration: const InputDecoration(
              prefixIcon: Icon(Icons.search),
              hintText: 'Search channels',
              border: OutlineInputBorder(),
            ),
            onChanged: (v) => setState(() => _query = v),
          ),
          const SizedBox(height: 8),
          if (favChannels.isNotEmpty) ...[
            const Text('Favourites',
                style: TextStyle(fontWeight: FontWeight.w600)),
            const SizedBox(height: 4),
            SizedBox(
              height: 90,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: favChannels.length,
                separatorBuilder: (_, __) => const SizedBox(width: 8),
                itemBuilder: (context, i) {
                  final c = favChannels[i];
                  return _ChannelTile(
                    channel: c,
                    favourite: true,
                    onTap: () => _playChannel(context, c),
                    onFavourite: () => _toggleFavourite(context, c.id),
                  );
                },
              ),
            ),
            const SizedBox(height: 8),
          ],
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              ChoiceChip(
                label: const Text('All countries'),
                selected: _country == null,
                onSelected: (_) => setState(() => _country = null),
              ),
              ...countries.take(30).map((c) => ChoiceChip(
                    label: Text(c),
                    selected: _country == c,
                    onSelected: (_) => setState(() => _country = c),
                  )),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              ChoiceChip(
                label: const Text('All'),
                selected: _category == null,
                onSelected: (_) => setState(() => _category = null),
              ),
              ..._liveCategories.map((c) => ChoiceChip(
                    label: Text(c),
                    selected: _category == c,
                    onSelected: (_) => setState(() => _category = c),
                  )),
            ],
          ),
          const SizedBox(height: 8),
          if (_loading && _channels.isEmpty)
            const Center(child: CircularProgressIndicator())
          else if (_error != null && _channels.isEmpty)
            Center(child: Text(_error!))
          else if (filtered.isEmpty)
            const Center(child: Text('No channels found.'))
          else
            GridView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 2,
                childAspectRatio: 1.4,
                crossAxisSpacing: 8,
                mainAxisSpacing: 8,
              ),
              itemCount: filtered.length,
              itemBuilder: (context, i) {
                final c = filtered[i];
                return _ChannelTile(
                  channel: c,
                  favourite: favourites.contains(c.id),
                  onTap: () => _playChannel(context, c),
                  onFavourite: () => _toggleFavourite(context, c.id),
                );
              },
            ),
          if (_error != null && _channels.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(_error!, style: const TextStyle(color: Colors.orange)),
            ),
        ],
      ),
    );
  }
}

class _ChannelTile extends StatelessWidget {
  const _ChannelTile({
    required this.channel,
    required this.favourite,
    required this.onTap,
    required this.onFavourite,
  });

  final LiveChannel channel;
  final bool favourite;
  final VoidCallback onTap;
  final VoidCallback onFavourite;

  @override
  Widget build(BuildContext context) {
    final letter = channel.name.trim().isEmpty
        ? '?'
        : channel.name.trim()[0].toUpperCase();
    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  if (channel.logo != null && channel.logo!.isNotEmpty)
                    Image.network(
                      channel.logo!,
                      width: 32,
                      height: 32,
                      errorBuilder: (_, __, ___) => _letter(letter),
                    )
                  else
                    _letter(letter),
                  const Spacer(),
                  IconButton(
                    icon: Icon(favourite ? Icons.star : Icons.star_border),
                    onPressed: onFavourite,
                    iconSize: 18,
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                channel.name,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 12),
              ),
              Text(
                '${channel.country} · ${channel.categories.take(1).join()}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 10, color: Colors.white54),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _letter(String letter) => Container(
        width: 32,
        height: 32,
        alignment: Alignment.center,
        color: const Color(0xFF1a1a2e),
        child: Text(letter,
            style: const TextStyle(fontWeight: FontWeight.w700)),
      );
}
