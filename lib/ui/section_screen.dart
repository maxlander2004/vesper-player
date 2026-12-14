import 'package:material_ui/material_ui.dart';

import '../core/plugin/plugin.dart';
import 'widgets.dart';

/// Everything a single Home row holds, in one scrollable grid.
///
/// The arrow next to a row used to do nothing; it opens this, so a row such as
/// "All Anime" or "Horror" can be browsed in full instead of being swiped
/// through sideways a few tiles at a time.
class SectionScreen extends StatelessWidget {
  const SectionScreen({
    super.key,
    required this.title,
    required this.items,
    required this.onItemTap,
  });

  final String title;
  final List<ContentItem> items;
  final void Function(ContentItem) onItemTap;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
            Text(
              '${items.length} title${items.length == 1 ? '' : 's'}',
              style: const TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w400,
                color: Colors.white54,
              ),
            ),
          ],
        ),
      ),
      body: items.isEmpty
          ? const EmptyState(
              icon: Icons.grid_view,
              title: 'Nothing here',
              body: 'This row is empty right now.',
            )
          : GridView.builder(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
              gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: 132,
                mainAxisSpacing: 16,
                crossAxisSpacing: 10,
                childAspectRatio: 0.48,
              ),
              itemCount: items.length,
              itemBuilder: (context, index) {
                final item = items[index];
                return PosterCard(
                  title: item.title,
                  imageUrl: item.poster,
                  width: double.infinity,
                  onTap: () => onItemTap(item),
                );
              },
            ),
    );
  }
}
