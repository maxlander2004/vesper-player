import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vesper_player/core/models.dart';
import 'package:vesper_player/ui/search_screen.dart';

void main() {
  testWidgets('search source sections keep 16px gap and full titles',
      (tester) async {
    tester.view.physicalSize = const Size(420, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final items = <MediaItem>[
      const MediaItem(
        id: '1',
        title: 'Continuum (2026) The Very Long Title That Wraps',
        poster: 'https://example.com/p1.png',
      ),
      const MediaItem(
        id: '2',
        title: 'Another Long Movie Title For Testing',
        poster: 'https://example.com/p2.png',
      ),
    ];

    await tester.pumpWidget(
      MaterialApp(
        home: Material(
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SourceResultSection(
                  name: 'MEOWTV',
                  items: items,
                  onHeaderTap: () {},
                  onRetry: () {},
                  onItemTap: (_) {},
                ),
                SourceResultSection(
                  name: 'MOVIEZZ',
                  items: items,
                  onHeaderTap: () {},
                  onRetry: () {},
                  onItemTap: (_) {},
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);

    final firstTitle = find.text('Continuum (2026) The Very Long Title That Wraps');
    final secondHeading = find.text('MOVIEZZ');
    expect(firstTitle, findsWidgets);
    expect(secondHeading, findsWidgets);

    final titleRect = tester.getRect(firstTitle.first);
    final headingRect = tester.getRect(secondHeading.first);
    expect(headingRect.top - titleRect.bottom, greaterThanOrEqualTo(16.0));

    expect(titleRect.height, greaterThan(0));
  });
}