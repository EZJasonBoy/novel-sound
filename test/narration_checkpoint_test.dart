import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/narration_checkpoint.dart';
import 'package:fqapp/services/narration_restore.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late NarrationCheckpointStore store;
  Map<String, dynamic> snapshot(String book) => {
    'bookId': book,
    'chapterId': 'c',
    'offset': 2,
    'time': 1,
    'title': 'book',
    'content': '第一句。第二句。',
    'chapters': [
      {'id': 'c', 'title': '', 'volume': ''},
    ],
  };
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('narration-checkpoint-');
    store = NarrationCheckpointStore(directory: () async => directory);
  });
  tearDown(() async => directory.delete(recursive: true));

  test(
    'newer audio for the same book and deleted history do not revive old narration',
    () {
      final saved = snapshot('book');
      expect(NarrationCheckpointStore.shouldOffer(saved, []), isFalse);
      expect(
        NarrationCheckpointStore.shouldOffer(saved, [
          {'bookId': 'book', 'kind': 'audio', 'time': 2},
        ]),
        isFalse,
      );
      expect(
        NarrationCheckpointStore.shouldOffer(saved, [
          {'bookId': 'book', 'kind': 'book', 'time': 2},
        ]),
        isTrue,
      );
      expect(
        NarrationCheckpointStore.shouldOffer(saved, [
          {'bookId': 'other', 'kind': 'book', 'time': 3},
          {'bookId': 'book', 'kind': 'book', 'time': 1},
        ]),
        isFalse,
      );
    },
  );

  test(
    'checkpoint survives a new store and preserves a stable chapter ID',
    () async {
      await store.save(store.claim(), snapshot('book'));
      final reopened = NarrationCheckpointStore(
        directory: () async => directory,
      );
      final saved = (await reopened.load())!;
      final book = restoreNarrationBook(saved);
      expect(book.bookId, 'book');
      expect(book.initialChapterId, 'c');
      expect(book.startOffset, 2);
    },
  );

  test(
    'late retired owner cannot overwrite replacement or explicit removal',
    () async {
      final previous = store.claim();
      final current = store.claim();
      await store.save(current, snapshot('new'));
      await store.save(previous, snapshot('old'));
      expect((await store.load())?['bookId'], 'new');
      await store.clear();
      await store.save(current, snapshot('late'));
      expect(await store.load(), isNull);
    },
  );

  test(
    'replacement during disk preparation discards the old pending write',
    () async {
      final gate = Completer<Directory>();
      final delayed = NarrationCheckpointStore(directory: () => gate.future);
      final write = delayed.save(delayed.claim(), snapshot('old'));
      await Future<void>.delayed(Duration.zero);
      final current = delayed.claim();
      gate.complete(directory);
      await write;
      expect(await delayed.load(), isNull);
      await delayed.save(current, snapshot('new'));
      expect((await delayed.load())?['bookId'], 'new');
    },
  );

  test(
    'partial or incompatible checkpoints are ignored without losing a good file',
    () async {
      await store.save(store.claim(), snapshot('good'));
      await File('${directory.path}/session.tmp').writeAsString('{');
      expect((await store.load())?['bookId'], 'good');
      await File('${directory.path}/session.json').writeAsString('{');
      expect(await store.load(), isNull);
      await File(
        '${directory.path}/session.json',
      ).writeAsString('{"version":99}');
      expect(await store.load(), isNull);
    },
  );
}
