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
