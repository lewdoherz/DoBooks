import 'dart:io';

import 'package:audiosubs_reader/annotations.dart';
import 'package:audiosubs_reader/book.dart';
import 'package:audiosubs_reader/correction_upgrade.dart';
import 'package:audiosubs_reader/editions.dart';
import 'package:audiosubs_reader/library.dart';
import 'package:audiosubs_reader/passage_store.dart';
import 'package:audiosubs_reader/reading_plan.dart';
import 'package:audiosubs_reader/timing_draft.dart';
import 'package:audiosubs_reader/unified_shelf.dart';
import 'package:flutter_test/flutter_test.dart';

import 'server_fixtures.dart';

void main() {
  late BookLibrary lib;
  late Editions model;
  late ShelfItem parent, child;
  late ReaderBook original, revision;
  late String id;

  setUp(() async {
    final temp = await Directory.systemTemp.createTemp('edition-upgrade-');
    addTearDown(() => temp.delete(recursive: true));
    lib = BookLibrary(
      await Directory('${temp.path}/books').create(),
      freeSpaceProvider: () async => 1 << 32,
    );
    original = await lib.importPackage((await serverPackage(temp)).path);
    final draft = TimingDraft(original);
    await draft.open(lib);
    draft.shift(0, 0, TimingScope.word, 125);
    revision = await draft.install(lib);
    await lib.savePosition(original.id, const ReadingProgress(positionMs: 600));
    final shelf = UnifiedShelf(lib);
    await shelf.merge([original, revision], null);
    model = Editions(shelf);
    parent = shelf.items.firstWhere((i) => i.id == original.id);
    child = shelf.items.firstWhere((i) => i.id == revision.id);
    await model.link(parent, child);
    await shelf.changePlan(parent, (p) => p.atText(const TextPlace(0, 1)));
    final notes = await PassageStore.open(lib, original, null);
    id = await notes.save(
      notes.page(0, 1)!.withNote('Keep this'),
      ebook: true,
      pin: true,
    );
    await notes.close();
  });

  test(
    'review verified revision, retry safely, respect deletions and original',
    () async {
      final review = await CorrectionUpgrade.review(model, parent, child);
      expect(review.reading!.reading, const TextPlace(0, 1));
      expect(review.listening!.listening!.positionMs, 600);
      expect(review.passages.keys, [id]);
      expect(child.started, false);
      expect(child.plan.textPlace, isNull);
      await review.apply(read: true, listen: true, notebook: true);
      expect(child.plan.textPlace, parent.plan.textPlace);
      expect((await lib.savedPosition(child.id)).positionMs, 600);
      expect(
        (await CorrectionUpgrade.review(model, parent, child)).empty,
        true,
      );
      final notes = await PassageStore.open(lib, revision, null);
      expect(notes.entries.single.key, id);
      expect(notes.isBookmark(notes.entries.single.value), true);
      expect(PassageId.pinned(id), true);
      await notes.remove(id);
      await notes.close();
      expect(
        (await CorrectionUpgrade.review(model, parent, child)).empty,
        true,
      );
      final old = await PassageStore.open(lib, original, null);
      expect(old.entries.single.value.note, 'Keep this');
      await old.close();
      expect((await lib.savedPosition(original.id)).positionMs, 600);
    },
  );

  test('keep existing positions and notes, decline a stale review', () async {
    await model.shelf.changePlan(child, (p) => p.atText(const TextPlace(0, 2)));
    final notes = await PassageStore.open(lib, revision, null);
    await notes.save(const Passage(track: 0, ms: 100, note: 'Already here'));
    await notes.close();
    final review = await CorrectionUpgrade.review(model, parent, child);
    expect(review.reading, isNull);
    final old = await PassageStore.open(lib, original, null);
    await old.remove(id);
    await old.close();
    await expectLater(
      review.apply(read: true, listen: true, notebook: true),
      throwsFormatException,
    );
    expect(child.started, false);
    expect(child.plan.textPlace, const TextPlace(0, 2));
    final after = await PassageStore.open(lib, revision, null);
    expect(after.entries.single.value.note, 'Already here');
    await after.close();
  });

  test(
    'reject modified audio and a replaced parent with the same ID',
    () async {
      final track = File(revision.resolve(revision.tracks.first.path));
      final bytes = await track.readAsBytes();
      await track.writeAsBytes([...bytes]..[0] ^= 1);
      await expectLater(
        CorrectionUpgrade.review(model, parent, child),
        throwsFormatException,
      );
      await track.writeAsBytes(bytes);
      await File(original.resolve('book.json'))
          .writeAsString(' ', mode: FileMode.append);
      await expectLater(
        CorrectionUpgrade.review(model, parent, child),
        throwsFormatException,
      );
    },
  );
  test('manifest-bound shelf defaults survive restart and yield to an explicit selection', () async {
    await model.toggleDefault(child);
    expect(model.preferred(child), true);
    final next = UnifiedShelf(lib);
    await next.merge([original, revision], null);
    next.recent = parent.key;
    final restored = Editions(next);
    expect(restored.fold(next.items, null).single.id, child.id);
    expect(restored.fold(next.items, parent.key).single.id, parent.id);
    final item = next.items.firstWhere((b) => b.id == child.id);
    await restored.unlink(item);
    expect(restored.fold(next.items, null), hasLength(2));
    await restored.link(next.items.firstWhere((b) => b.id == parent.id), item);
    expect(restored.preferred(item), false);
  });
}
