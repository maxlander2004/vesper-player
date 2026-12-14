import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vesper_player/core/models.dart';
import 'package:vesper_player/ui/player_queue_sheet.dart';

void main() {
  testWidgets('series queue highlights the current episode', (tester) async {
    final episodes = [
      const Episode(id: '1', title: 'First', number: 1),
      const Episode(id: '2', title: 'Second', number: 2),
      const Episode(id: '3', title: 'Third', number: 3),
    ];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PlayerQueueSheet(
            episodes: episodes,
            currentIndex: 1,
            isLive: false,
            onSelected: (_) {},
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('Second'), findsOneWidget);
    expect(find.text('Episode 2'), findsOneWidget);
  });

  testWidgets('live queue shows channel names without episode fields',
      (tester) async {
    final channels = [
      const MediaItem(id: 'a', title: 'Channel A'),
      const MediaItem(id: 'b', title: 'Channel B'),
    ];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PlayerQueueSheet(
            channels: channels,
            currentIndex: 0,
            isLive: true,
            onSelected: (_) {},
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('Channel A'), findsOneWidget);
    expect(find.textContaining('Episode'), findsNothing);
  });

  testWidgets('empty queue shows an empty state', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PlayerQueueSheet(
            episodes: const [],
            currentIndex: 0,
            isLive: false,
            onSelected: (_) {},
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.textContaining('Empty'), findsOneWidget);
  });
}
