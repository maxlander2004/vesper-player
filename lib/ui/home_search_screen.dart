import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import '../core/app_state.dart';
import '../core/cloudflare_clearance.dart';
import '../core/plugin/stremio_addon.dart';
import 'cloudflare_check_sheet.dart';
import '../core/models.dart';
import '../core/plugin/plugin.dart';
import '../core/search/home_search.dart';
import 'widgets.dart';

class HomeSearchScreen extends StatefulWidget {
  const HomeSearchScreen({
    super.key,
    required this.plugin,
    required this.sourceName,
    required this.onOpen,
  });

  final Plugin plugin;
  final String sourceName;
  final void Function(ContentItem item) onOpen;

  @override
  State<HomeSearchScreen> createState() => _HomeSearchScreenState();
}

class _HomeSearchScreenState extends State<HomeSearchScreen> {
  final TextEditingController _controller = TextEditingController();
  Timer? _debounce;
  bool _searching = false;
  List<MediaItem> _results = const <MediaItem>[];
  String? _error;
  String? _query;

  @override
  void initState() {
    super.initState();
    CloudflareClearanceManager.shared.onPrompt = (url) async {
      if (!mounted) return null;
      return showCloudflareCheck(context, url);
    };
  }

  @override
  void dispose() {
    CloudflareClearanceManager.shared.onPrompt = null;
    _debounce?.cancel();
    _controller.dispose();
    super.dispose();
  }

  void _run(String raw) {
    final query = raw.trim();
    _debounce?.cancel();
    if (query.isEmpty) {
      setState(() {
        _results = const <MediaItem>[];
        _query = null;
        _error = null;
        _searching = false;
      });
      return;
    }
    _debounce = Timer(const Duration(milliseconds: 350), () async {
      if (!mounted || _controller.text.trim() != query) return;
      setState(() {
        _searching = true;
        _error = null;
        _query = query;
      });
      final state = context.read<AppState>();
      final addonId = StremioRef.addonIdFromModuleId(widget.plugin.id);
      final url = addonId == null ? null : state.stremioSourceById(addonId)?.url;
      if (url != null) {
        final host = Uri.tryParse(url)?.host;
        if (host != null) {
          state.beginCloudflareVisit(host);
          final clearance = await state.ensureCloudflareClearance(url, userAction: true);
          if (clearance == null && state.cloudflare.needsCheck(host)) {
            if (!mounted) return;
            setState(() {
              _error = '1 module needs a check, tap to solve';
              _searching = false;
            });
            return;
          }
        }
      }
      try {
        final items = await searchHomeSource(widget.plugin, query);
        if (!mounted || _controller.text.trim() != query) return;
        setState(() {
          _results = items;
          _searching = false;
        });
      } on Object catch (error) {
        if (!mounted) return;
        setState(() {
          _error = error.toString();
          _searching = false;
        });
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final results = _results;
    return Scaffold(
      appBar: AppBar(title: Text('Search in ${widget.sourceName}')),
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
              child: TextField(
                controller: _controller,
                textInputAction: TextInputAction.search,
                onChanged: _run,
                onSubmitted: (_) => _run(_controller.text),
                decoration: const InputDecoration(
                  hintText: 'Search this source',
                  prefixIcon: Icon(Icons.search),
                  border: OutlineInputBorder(),
                ),
              ),
            ),
            if (_searching) const LinearProgressIndicator(minHeight: 2),
            Expanded(
              child: _query == null
                  ? const EmptyState(
                      icon: Icons.search,
                      title: 'Search only this source',
                      body: 'Results stay inside this repository.',
                    )
                  : results.isEmpty && !_searching
                      ? EmptyState(
                          icon: Icons.search_off,
                          title: 'No results for "$_query"',
                          body: _error == null
                              ? 'Try another word.'
                              : 'Source did not answer. Tap to retry.',
                          action: _error == null
                              ? null
                              : FilledButton(
                                  onPressed: () => _run(_query!),
                                  child: const Text('Tap to retry'),
                                ),
                        )
                      : GridView.builder(
                          padding: const EdgeInsets.fromLTRB(12, 8, 12, 96),
                          gridDelegate:
                              const SliverGridDelegateWithFixedCrossAxisCount(
                            crossAxisCount: 3,
                            childAspectRatio: 0.52,
                            crossAxisSpacing: 10,
                            mainAxisSpacing: 14,
                          ),
                          itemCount: results.length,
                          itemBuilder: (context, index) {
                            final item = results[index];
                            return _ResultTile(
                              item: item,
                              onTap: () => widget.onOpen(contentFromMedia(item)),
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

class _ResultTile extends StatelessWidget {
  const _ResultTile({required this.item, required this.onTap});

  final MediaItem item;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final poster = item.poster ?? '';
    return InkWell(
      onTap: onTap,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: poster.isEmpty
                  ? const ColoredBox(
                      color: Color(0xFF1C1E27),
                      child: Icon(Icons.movie_outlined, color: Colors.white24),
                    )
                  : Image.network(
                      poster,
                      fit: BoxFit.cover,
                      errorBuilder: (_, __, ___) => const ColoredBox(
                        color: Color(0xFF1C1E27),
                        child: Icon(Icons.movie_outlined, color: Colors.white24),
                      ),
                    ),
            ),
          ),
          const SizedBox(height: 5),
          Text(
            item.title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
          ),
        ],
      ),
    );
  }
}
