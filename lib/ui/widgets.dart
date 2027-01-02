import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'cached_image.dart';
export 'vesper_loader.dart';

/// A poster tile with a title underneath and an optional badge for state
/// (downloaded, installed, conflicted).
class PosterCard extends StatelessWidget {
  const PosterCard({
    super.key,
    required this.title,
    this.imageUrl,
    this.subtitle,
    this.badge,
    this.onTap,
    this.width = 120,
  });

  final String title;
  final String? imageUrl;
  final String? subtitle;
  final String? badge;
  final VoidCallback? onTap;
  final double width;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SizedBox(
      width: width,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            AspectRatio(
              aspectRatio: 2 / 3,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(14),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    _PosterImage(url: imageUrl, title: title),
                    if (badge != null)
                      Positioned(
                        left: 6,
                        top: 6,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: theme.colorScheme.secondary,
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            badge!,
                            style: const TextStyle(
                              fontSize: 10,
                              color: Colors.black,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 6),
            Text(
              title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            if (subtitle != null)
              Text(
                subtitle!,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: Colors.white54,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _PosterImage extends StatelessWidget {
  const _PosterImage({this.url, required this.title});

  final String? url;
  final String title;

  @override
  Widget build(BuildContext context) {
    final fallback = Container(
      color: const Color(0xFF242033),
      alignment: Alignment.center,
      padding: const EdgeInsets.all(6),
      child: Text(
        title,
        textAlign: TextAlign.center,
        maxLines: 3,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(fontSize: 11, color: Colors.white38),
      ),
    );
    final source = url;
    if (source == null || source.isEmpty) return fallback;
    return CachedPosterImage(
      url: source,
      title: title,
      fit: BoxFit.cover,
      cacheWidth: 360,
    );
  }
}

class SectionHeader extends StatelessWidget {
  const SectionHeader(this.text, {super.key, this.trailing});

  final String text;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 22, 16, 10),
      child: Row(
        children: [
          Expanded(
            child: Text(
              text,
              style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                  ),
            ),
          ),
          if (trailing != null) trailing!,
        ],
      ),
    );
  }
}

class EmptyState extends StatelessWidget {
  const EmptyState({
    super.key,
    required this.icon,
    required this.title,
    required this.body,
    this.action,
  });

  final IconData icon;
  final String title;
  final String body;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 76,
              height: 76,
              decoration: const BoxDecoration(
                color: Color(0xFF242033),
                shape: BoxShape.circle,
              ),
              child: Icon(icon, size: 34, color: const Color(0xFFFFB454)),
            ),
            const SizedBox(height: 16),
            Text(
              title,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 8),
            Text(
              body,
              textAlign: TextAlign.center,
              style: const TextStyle(color: Colors.white54, height: 1.4),
            ),
            if (action != null) ...[
              const SizedBox(height: 18),
              action!,
            ],
          ],
        ),
      ),
    );
  }
}

/// Shown wherever the honest answer is "this build cannot do that yet".
class NoticeCard extends StatelessWidget {
  const NoticeCard({
    super.key,
    required this.title,
    required this.body,
    this.trailing,
  });

  final String title;
  final String body;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Icon(Icons.info_outline, size: 18, color: Colors.white54),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    body,
                    style: const TextStyle(
                      color: Colors.white60,
                      fontSize: 12.5,
                      height: 1.4,
                    ),
                  ),
                ],
              ),
            ),
            if (trailing != null) trailing!,
          ],
        ),
      ),
    );
  }
}

/// True when a plugin belongs in the Secondary list.
///
/// Modules from the secondary repository carry a `@` suffix. Stremio add-ons
/// are Secondary only when their role is Secondary Home.
bool isSecondaryPluginId(String pluginId, {String? stremioRole}) {
  if (pluginId.startsWith('@stremio/')) {
    return stremioRole == 'secondaryHome';
  }
  return pluginId.contains('@');
}

/// Two-part segmented switch: Primary | Secondary.
class PluginSourceSwitch extends StatelessWidget {
  const PluginSourceSwitch({
    super.key,
    required this.showSecondary,
    required this.onChanged,
  });

  final bool showSecondary;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: const Color(0xFF111318),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.white12),
      ),
      padding: const EdgeInsets.all(3),
      child: Row(
        children: [
          Expanded(
            child: _PluginSourceHalf(
              label: 'Primary',
              active: !showSecondary,
              onTap: () => onChanged(false),
            ),
          ),
          const SizedBox(width: 4),
          Expanded(
            child: _PluginSourceHalf(
              label: 'Secondary',
              active: showSecondary,
              onTap: () => onChanged(true),
            ),
          ),
        ],
      ),
    );
  }
}

class _PluginSourceHalf extends StatelessWidget {
  const _PluginSourceHalf({
    required this.label,
    required this.active,
    required this.onTap,
  });

  final String label;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        padding: const EdgeInsets.symmetric(vertical: 10),
        decoration: BoxDecoration(
          color: active ? const Color(0xFFFFB454) : Colors.transparent,
          borderRadius: BorderRadius.circular(9),
        ),
        alignment: Alignment.center,
        child: Text(
          label,
          style: TextStyle(
            color: active ? const Color(0xFF0F0D17) : Colors.white60,
            fontWeight: FontWeight.w700,
            fontSize: 13,
          ),
        ),
      ),
    );
  }
}

void showSnack(BuildContext context, String message) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(message)));
}

/// Shows an Undo snack bar that always disappears after 5 seconds, even when
/// accessibility navigation is on (which makes Flutter ignore the SnackBar's
/// own duration). [onUndo] is invoked when the user taps Undo; the message is
/// hidden immediately in that case.
void showUndoSnack(
  BuildContext context,
  String message,
  VoidCallback onUndo, {
  Duration duration = const Duration(seconds: 5),
}) {
  final messenger = ScaffoldMessenger.of(context);
  messenger.hideCurrentSnackBar();
  Timer? timer;
  final action = SnackBarAction(
    label: 'Undo',
    onPressed: () {
      timer?.cancel();
      onUndo();
      messenger.hideCurrentSnackBar();
    },
  );
  messenger.showSnackBar(
    SnackBar(
      content: Text(message),
      // A very long duration keeps Flutter from auto-hiding; our timer below
      // is the single source of truth for when the message leaves.
      duration: const Duration(days: 365),
      action: action,
    ),
  );
  timer = Timer(duration, () {
    messenger.hideCurrentSnackBar();
  });
}

