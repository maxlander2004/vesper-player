import 'package:flutter_test/flutter_test.dart';

import 'package:vesper_player/core/module/module_kind.dart';
import 'package:vesper_player/core/module/module_update_queue.dart';

void main() {
  group('module kind filter', () {
    test('allowed module passes', () {
      expect(isAllowedModuleKind({'type': 'anime'}), isTrue);
      expect(isAllowedModuleKind({'contentType': 'tv'}), isTrue);
      expect(isAllowedModuleKind({'category': 'Movies'}), isTrue);
    });

    test('hidden kind is dropped', () {
      expect(isAllowedModuleKind({'type': 'manga'}), isFalse);
      expect(isAllowedModuleKind({'supports': ['music', 'video']}), isFalse);
      expect(isAllowedModuleKind({'contentType': 'game'}), isFalse);
    });

    test('live tv module is detected and still allowed', () {
      expect(isLiveModuleKind({'type': 'live'}), isTrue);
      expect(isLiveModuleKind({'contentType': 'live_tv'}), isTrue);
      expect(isLiveModuleKind({'category': 'Live TV'}), isTrue);
      expect(isLiveModuleKind({'supports': ['live']}), isTrue);
      expect(isAllowedModuleKind({'type': 'live'}), isTrue);
      expect(isLiveModuleKind({'type': 'anime'}), isFalse);
      expect(isLiveModuleKind({'type': 'movie'}), isFalse);
    });
  });

  group('module update queue', () {
    test('builds the list', () {
      final queue = buildModuleUpdateQueue(
        [
          {'id': 'a', 'title': 'Alpha', 'version': '1.2.0'},
          {'id': 'b', 'title': 'Beta', 'version': '1.0.0'},
        ],
        {'a': '1.1.0', 'b': '1.0.0'},
      );
      expect(queue, ['Alpha']);
    });

    test('MovieDB updates from beta.28 to beta.29', () {
      final queue = buildModuleUpdateQueue(
        [
          {
            'id': 'moviedb-wiki-v1',
            'title': 'MovieDB',
            'version': '0.1.0-beta.29',
          },
        ],
        {'moviedb-wiki-v1': '0.1.0-beta.28'},
      );
      expect(queue, ['MovieDB']);
    });

    test('X Stream updates from beta.8 to beta.9', () {
      final queue = buildModuleUpdateQueue(
        [
          {
            'id': 'xstream-v1',
            'title': 'X-Stream',
            'version': '1.3.5-beta.9',
          },
        ],
        {'xstream-v1': '1.3.5-beta.8'},
      );
      expect(queue, ['X-Stream']);
    });

    test('Movy updates from beta.10 to beta.11', () {
      final queue = buildModuleUpdateQueue(
        [
          {
            'id': 'movy-v1',
            'title': 'Movy',
            'version': '0.1.0-beta.11',
          },
        ],
        {'movy-v1': '0.1.0-beta.10'},
      );
      expect(queue, ['Movy']);
    });

    test('counts progress', () {
      expect(moduleUpdateProgressLine(3, 7, 'MangaKIO'), 'Updating 3 of 7, MangaKIO');
    });

    test('records failures', () {
      expect(
        moduleUpdateFailureSummary(['One', 'Two']),
        '2 modules failed: One, Two',
      );
      expect(moduleUpdateFailureSummary([]), 'All modules updated');
    });
  });
}
