import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:audiosubs_reader/automatic_metadata.dart';
import 'package:audiosubs_reader/book.dart';
import 'package:audiosubs_reader/book_details.dart';
import 'package:audiosubs_reader/catalog_search.dart';
import 'package:audiosubs_reader/editions.dart';
import 'package:audiosubs_reader/library.dart';
import 'package:audiosubs_reader/linked_preparation.dart';
import 'package:audiosubs_reader/metadata.dart';
import 'package:audiosubs_reader/metadata_page.dart';
import 'package:audiosubs_reader/unified_shelf.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory root;
  late UnifiedShelf shelf;
  late ShelfItem text, sound;
  late List<Uri> requests;
  final png = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
  );
  OpenLibrary client({
    int count = 1,
    int returned = 1,
    bool art = false,
    String author = 'Test Writer',
  }) => OpenLibrary(
    fetch: (uri, limit) async {
      requests.add(uri);
      if (uri.host == 'covers.openlibrary.org') return png;
      return Uint8List.fromList(
        utf8.encode(
          jsonEncode({
            'numFound': count,
            'docs': [
              for (var i = 0; i < returned; i++)
                {
                  'title': 'Some Journey',
                  'author_name': [author],
                  'key': '/works/OL${i + 1}W',
                  if (art) 'cover_i': 123,
                },
            ],
          }),
        ),
      );
    },
  );

  setUp(() async {
    requests = [];
    root = await Directory.systemTemp.createTemp('metadata-');
    final lib = BookLibrary(
      await Directory(p.join(root.path, 'books')).create(),
    );
    shelf = UnifiedShelf(lib);
    final books = <ReaderBook>[];
    for (final id in ['text', 'sound', 'paired']) {
      final dir = await Directory(p.join(lib.root.path, id)).create();
      await File(p.join(dir.path, 'book.json')).writeAsString(
        jsonEncode({
          'schemaVersion': 1,
          'id': id,
          if (id != 'paired') 'format': id == 'text' ? 'ebook' : 'audiobook',
          'title': 'Some Journey',
          'author': id == 'sound' ? 'Test Writer' : '',
          'blocks': [
            if (id != 'sound')
              {
                'id': 'a',
                'chapter': 'One',
                'kind': 'p',
                'runs': [
                  {'text': 'A word'},
                ],
              },
          ],
          'tracks': [
            if (id != 'text')
              for (final i in [2, 1])
                {
                  'path': 'audio/$i.wav',
                  'title': 'Part $i',
                  'durationMs': 5000,
                },
          ],
          'cues': [],
          'alignment': {},
        }),
      );
      final b = await ReaderBook.load(dir.path);
      for (final t in b.tracks) {
        await File(b.resolve(t.path)).create(recursive: true);
      }
      books.add(b);
    }
    await shelf.merge(books, null);
    text = shelf.items.first;
    sound = shelf.items[1];
  });
  tearDown(() async {
    await root.delete(recursive: true);
  });

  test(
    'cover filenames reject collisions, allow exact ids and unique names',
    () {
      expect(matchCoverFiles([text, sound], ['Some Journey.jpg']), isEmpty);
      expect(
        matchCoverFiles([text], ['Some Journey.jpg', 'Some-Journey.png']),
        isEmpty,
      );
      expect(
        matchCoverFiles(
          [text, sound],
          ['text.png', 'Some Journey – Test Writer.jpg'],
        ),
        {text: 0, sound: 1},
      );
      expect(matchCoverFiles([text], ['some–Journey.jpeg']), {text: 0});
    },
  );

  test(
    'only one exact complete result qualifies and custom details survive undo',
    () async {
      await shelf.saveDetails(
        text,
        BookDetails(
          title: 'Some Journey',
          favorite: true,
          cover: png,
          collections: const ['History'],
        ),
      );
      for (final c in [client(count: 2, returned: 2), client(count: 20)]) {
        expect(await enrichBook(text, [text], catalog: c), isNull);
        c.close();
      }
      final c = client(art: true);
      addTearDown(c.close);
      final change = await enrichBook(text, [text], catalog: c);
      expect(change!.after.author, 'Test Writer');
      expect(change.after.cover, png);
      expect(change.after.favorite, isTrue);
      expect(change.after.collections, ['History']);
      expect(
        requests,
        everyElement(
          predicate<Uri>(
            (url) =>
                url.host == 'openlibrary.org' &&
                url.queryParameters['title'] == 'Some Journey' &&
                !url.queryParameters.containsKey('author'),
          ),
        ),
      );
      final undo = await change.apply(shelf);
      expect(text.author, 'Test Writer');
      await undo.apply(shelf);
      expect(text.author, '');
      await shelf.saveDetails(text, text.details.organize(favorite: false));
      await expectLater(change.apply(shelf), throwsFormatException);
      expect(text.details.favorite, isFalse);
    },
  );

  test(
    'a wrong author, edited blank or conflict cannot be filled online',
    () async {
      final c = client(author: 'Someone Else', art: true);
      addTearDown(c.close);
      expect(await enrichBook(sound, [sound], catalog: c), isNull);
      expect(requests.single.queryParameters['author'], 'Test Writer');
      await shelf.saveDetails(text, BookDetails(author: '', cover: png));
      expect(await enrichBook(text, [text], catalog: c), isNull);
      text.detailsConflict = const EditionDetails.empty();
      await expectLater(
        enrichBook(text, [text], catalog: c),
        throwsFormatException,
      );
      expect(requests.length, 1);
    },
  );

  test('linked series, author and cover are local. Restoring a jacket keeps the group', () async {
    await shelf.saveDetails(
      sound,
      BookDetails(series: 'Northern', number: 2, cover: png, narrator: 'Voice'),
    );
    await Editions(shelf).link(text, sound);
    final c = client();
    addTearDown(c.close);
    final change = await enrichBook(text, shelf.items, catalog: c);
    await change!.apply(shelf);
    expect(requests, isEmpty);
    expect(text.details.seriesLabel, 'Northern · #2');
    expect(text.author, 'Test Writer');
    expect(text.details.narrator, isEmpty);
    expect(text.details.cover, png);
    final undo = await MetadataChange.cover(text, null, 'Restore').apply(shelf);
    expect(text.details.cover, isNull);
    expect(text.related(sound), isTrue);
    await undo.apply(shelf);
    expect(text.details.cover, png);
  });

  test(
    'imports opt in separately, de-duplicate IDs and wait for a free shelf',
    () async {
      var idle = false;
      final completed = Completer<void>();
      final queue = AutomaticMetadata(
        shelf,
        idle: () => idle,
        save: (c) async {
          await c.apply(shelf);
          completed.complete();
        },
        open: () => client(),
        delay: const Duration(milliseconds: 10),
      );
      addTearDown(queue.dispose);
      await queue.load();
      expect(queue.enabled, isFalse);
      queue.added('sound');
      await queue.enable(true);
      expect(await LookupSetting(shelf.library.root).read(), isFalse);
      queue.added('text');
      queue.added('text');
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(requests, isEmpty);
      idle = true;
      await completed.future.timeout(const Duration(seconds: 3));
      await queue.enable(false);
      expect(requests, hasLength(1));
      expect(text.author, 'Test Writer');
    },
  );

  test('only installed linked standalone sources prepare, retaining order and leaving places alone', () async {
    await expectLater(
      LinkedPreparation.select(text, sound),
      throwsFormatException,
    );
    await shelf.saveDetails(sound, const BookDetails(narrator: 'Jane'));
    await shelf.saveDetails(
      text,
      const BookDetails(series: 'Clouds', number: 1),
    );
    await Editions(shelf).link(text, sound);
    final pair = await LinkedPreparation.select(text, sound);
    expect(pair.recordings.map(p.basename), ['2.wav', '1.wav']);
    expect(pair.author, 'Test Writer');
    expect(pair.request['textHash'], hasLength(64));
    sound.progress = const ReadingProgress(positionMs: 123);
    final result = shelf.items.last;
    await pair.attach(shelf, result);
    expect(result.related(sound), isTrue);
    expect(result.details.narrator, 'Jane');
    expect(result.details.series, 'Clouds');
    expect(result.progress.positionMs, 0);
    expect(sound.progress.positionMs, 123);
    await expectLater(
      LinkedPreparation.select(result, sound),
      throwsFormatException,
    );
    await Editions(shelf).unlink(result);
    await File(pair.ebook).writeAsString('changed');
    await expectLater(pair.attach(shelf, result), throwsFormatException);
  });

  test(
    'cover lookup decodes one thumbnail and refuses stale background writes',
    () async {
      final clientWithImage = client(art: true);
      addTearDown(clientWithImage.close);
      final change = await enrichBook(
        text,
        shelf.items,
        catalog: clientWithImage,
      );
      expect(requests.last.host, 'covers.openlibrary.org');
      expect(BookDetails.validCover(change!.after.cover!), isTrue);
      await shelf.saveDetails(text, const BookDetails(author: 'Custom author'));
      await shelf.saveImportedDetails(text, change.before, change.after);
      expect(text.author, 'Custom author');
      expect(text.details.cover, isNull);
    },
  );

  test(
    'two linked series disagree and automatic lookup can be cancelled',
    () async {
      final ed = Editions(shelf);
      await shelf.saveDetails(sound, const BookDetails(series: 'Morning'));
      final other = shelf.items.last;
      await shelf.saveDetails(other, const BookDetails(series: 'Dusk'));
      await ed.link(text, sound);
      await ed.link(text, other);
      final change = await enrichBook(text, shelf.items);
      expect(change!.after.series, isEmpty);
      expect(change.after.author, 'Test Writer');
      final started = Completer<void>(), pending = Completer<Uint8List>();
      var applied = false;
      final queue = AutomaticMetadata(
        shelf,
        idle: () => true,
        save: (c) async {
          applied = true;
        },
        open: () => OpenLibrary(
          fetch: (_, _) async {
            started.complete();
            return pending.future;
          },
        ),
        delay: const Duration(milliseconds: 10),
      );
      addTearDown(queue.dispose);
      await queue.enable(true);
      queue.added('text');
      await started.future.timeout(const Duration(seconds: 3));
      await queue.enable(false);
      pending.complete(
        Uint8List.fromList(utf8.encode('{"numFound":0,"docs":[]}')),
      );
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(applied, isFalse);
    },
  );
  for (final width in [320.0, 1230.0]) {
    testWidgets('review and deselect on $width without writing before Apply', (
      t,
    ) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = Size(width, 900);
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      await t.pumpWidget(
        MaterialApp(
          home: MetadataPage(
            shelf,
            initial: {text.key},
            automatic: false,
            setAutomatic: (_) async {},
            client: () => client(),
          ),
        ),
      );
      await t.pumpAndSettle();
      await t.tap(find.text('Find missing'));
      await t.pumpAndSettle();
      expect(find.text('Review changes'), findsOneWidget);
      expect(text.author, isEmpty);
      await t.tap(find.text('Deselect shown'));
      await t.pumpAndSettle();
      expect(find.text('Apply (0)'), findsOneWidget);
      await t.tap(find.text('Discard'));
      await t.pumpAndSettle();
      expect(text.author, isEmpty);
      expect(t.takeException(), isNull);
    });
  }
}
