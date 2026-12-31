import 'dart:io';
import 'vesper_loader.dart';

import 'package:material_ui/material_ui.dart';

import '../core/subtitles/online_subtitles.dart';

const List<({String code, String name})> _languages = <({String code, String name})>[
  (code: 'en', name: 'English'),
  (code: 'es', name: 'Spanish'),
  (code: 'fr', name: 'French'),
  (code: 'de', name: 'German'),
  (code: 'it', name: 'Italian'),
  (code: 'pt', name: 'Portuguese'),
  (code: 'ru', name: 'Russian'),
  (code: 'ja', name: 'Japanese'),
  (code: 'ko', name: 'Korean'),
  (code: 'zh', name: 'Chinese'),
  (code: 'ar', name: 'Arabic'),
  (code: 'hi', name: 'Hindi'),
  (code: 'tr', name: 'Turkish'),
  (code: 'pl', name: 'Polish'),
  (code: 'nl', name: 'Dutch'),
];

class OnlineSubtitleSearchSheet extends StatefulWidget {
  const OnlineSubtitleSearchSheet({
    super.key,
    required this.query,
    required this.storageKey,
    required this.onLoaded,
  });

  final OnlineSubtitleQuery query;
  final String storageKey;
  final Future<void> Function(File file, OnlineSubtitleResult result) onLoaded;

  @override
  State<OnlineSubtitleSearchSheet> createState() =>
      _OnlineSubtitleSearchSheetState();
}

class _OnlineSubtitleSearchSheetState extends State<OnlineSubtitleSearchSheet> {
  late String _language = widget.query.language;
  List<OnlineSubtitleResult> _results = const <OnlineSubtitleResult>[];
  bool _loading = false;
  String? _error;
  int? _downloadingIndex;
  String? _status;

  @override
  void initState() {
    super.initState();
    _runSearch();
  }

  OnlineSubtitleQuery _currentQuery() {
    return OnlineSubtitleQuery(
      title: widget.query.title,
      year: widget.query.year,
      season: widget.query.season,
      episode: widget.query.episode,
      language: _language,
      imdbId: widget.query.imdbId,
      tmdbId: widget.query.tmdbId,
    );
  }

  Future<void> _runSearch() async {
    setState(() {
      _loading = true;
      _error = null;
      _results = const <OnlineSubtitleResult>[];
      _status = null;
    });
    try {
      final service = OnlineSubtitleService();
      final results = await service.search(_currentQuery());
      if (!mounted) return;
      setState(() {
        _results = results;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Search failed. Check your connection.';
      });
    }
  }

  Future<void> _download(int index) async {
    final result = _results[index];
    setState(() {
      _downloadingIndex = index;
      _status = 'Downloading…';
    });
    try {
      final service = OnlineSubtitleService();
      final file = await service.download(result, widget.storageKey);
      if (!mounted) return;
      await widget.onLoaded(file, result);
      if (!mounted) return;
      setState(() {
        _downloadingIndex = null;
        _status = 'Subtitle loaded';
      });
      await Future<void>.delayed(const Duration(milliseconds: 600));
      if (mounted) Navigator.of(context).maybePop();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _downloadingIndex = null;
        _status = 'Download failed';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const Expanded(
                  child: Text(
                    'Search online subtitles',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.close),
                  onPressed: () => Navigator.of(context).maybePop(),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: DropdownButtonFormField<String>(
                    // ignore: deprecated_member_use
                    value: _languages.any((l) => l.code == _language)
                        ? _language
                        : 'en',
                    decoration: const InputDecoration(
                      labelText: 'Language',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                    items: _languages
                        .map(
                          (l) => DropdownMenuItem<String>(
                            value: l.code,
                            child: Text(l.name),
                          ),
                        )
                        .toList(growable: false),
                    onChanged: (v) {
                      if (v == null) return;
                      setState(() => _language = v);
                    },
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: _loading ? null : _runSearch,
                  child: const Text('Search'),
                ),
              ],
            ),
            const SizedBox(height: 12),
            if (_status != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(_status!, style: const TextStyle(fontSize: 12)),
              ),
            Flexible(
              child: _buildBody(),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildBody() {
    if (_loading) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: const VesperLoader(size: 72),
        ),
      );
    }
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(_error!, textAlign: TextAlign.center),
        ),
      );
    }
    if (_results.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(_emptyMessage()),
        ),
      );
    }
    return ListView.builder(
      shrinkWrap: true,
      itemCount: _results.length,
      itemBuilder: (context, index) {
        final r = _results[index];
        final downloads = r.downloads;
        final rating = r.rating;
        final metric = downloads != null
            ? '$downloads downloads'
            : (rating != null ? 'rating ${rating.toStringAsFixed(0)}' : '');
        return ListTile(
          title: Text('${_languageName(r.language)} · ${r.name}'),
          subtitle: Text(
            '${r.source} · ${r.format.toUpperCase()}'
            '${metric.isEmpty ? '' : ' · $metric'}',
          ),
          trailing: _downloadingIndex == index
              ? const SizedBox(
                  width: 20,
                  height: 20,
                  child: const VesperLoader(size: 24),
                )
              : const Icon(Icons.download),
          onTap: _downloadingIndex == null ? () => _download(index) : null,
        );
      },
    );
  }

  String _languageName(String code) {
    for (final l in _languages) {
      if (l.code == code) return l.name;
    }
    return code.toUpperCase();
  }

  String _emptyMessage() {
    final q = widget.query;
    var text = q.title.trim();
    if (q.year != null) text += ' (${q.year})';
    if (q.season != null && q.season! > 0 &&
        q.episode != null && q.episode! > 0) {
      text +=
          ' S${q.season}E${q.episode.toString().padLeft(2, '0')}';
    } else if (q.episode != null && q.episode! > 0) {
      text += ' E${q.episode.toString().padLeft(2, '0')}';
    }
    return 'No subtitles found for $text';
  }
}
