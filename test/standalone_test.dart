import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:audiosubs_reader/book.dart';
import 'package:audiosubs_reader/library.dart';
import 'package:audiosubs_reader/passage_store.dart';
import 'package:audiosubs_reader/reading_sync.dart';
import 'package:audiosubs_reader/unified_shelf.dart';
import 'package:audiosubs_reader/reading_plan.dart';
import 'package:audiosubs_reader/standalone.dart';
import 'package:audiosubs_reader/remote_library.dart';
import 'package:audiosubs_reader/server/library_server.dart';
import 'package:flutter_test/flutter_test.dart';

import 'server_fixtures.dart';

void main() {
  late Directory tmp, source;
  late BookLibrary library;
  late File epub;
  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('standalone-');
    source = await Directory('${tmp.path}/catalog').create();
    library = BookLibrary(
      await Directory('${tmp.path}/device/books').create(recursive: true),
      freeSpaceProvider: () async => 1 << 34,
    );
    epub = File('${tmp.path}/test.epub');
    final zip = Archive();
    void member(String name, String text) =>
        zip.addFile(ArchiveFile.bytes(name, utf8.encode(text)));
    member('mimetype', 'application/epub+zip');
    member(
      'META-INF/container.xml',
      '<container xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OPS/book.opf"/></rootfiles></container>',
    );
    member('OPS/book.opf', '''<package xmlns="http://www.idpf.org/2007/opf" xmlns:dc="http://purl.org/dc/elements/1.1/">
    <metadata><dc:title>Seasons</dc:title><dc:creator>April</dc:creator></metadata>
    <manifest><item id="two" href="x/two.xhtml"/><item id="one" href="x/one.xhtml"/><item id="art" href="art%201.png" properties="cover-image"/><item id="nav" href="toc.xhtml" properties="nav"/></manifest>
    <spine><itemref idref="one"/><itemref idref="two"/></spine></package>''');
    member('OPS/toc.xhtml', '<nav><a href="x/one.xhtml">Dawn</a></nav>');
    member(
      'OPS/x/one.xhtml',
      '<body><img src="../art%201.png"><p>The <em>first</em> morning. 🌏</p><script>hidden</script></body>',
    );
    member(
      'OPS/x/two.xhtml',
      '<body><h1>Dusk</h1><p><code>Another</code> <s style="font-weight:700;text-decoration:underline">day.</s><span style="display:none">hidden</span></p><img src="https://example.invalid/a.png"/></body>',
    );
    member('OPS/art 1.png', 'illustration');
    await epub.writeAsBytes(ZipEncoder().encode(zip));
  });
  tearDown(() async => tmp.delete(recursive: true));

  Future<ReaderBook> audio() async {
    final files = <BookInput>[];
    for (final n in [2, 10]) {
      final file = File('${tmp.path}/Track $n.mp3');
      await file.writeAsBytes([
        for (int i = 0; i < 116; i++) ...[
          255,
          251,
          144,
          100,
          ...List<int>.filled(413, 0),
        ],
      ]);
      files.add(BookInput.drop(file.path));
    }
    return importStandalone(
      library,
      files,
      publish: (path) async {
        await File(path).copy('${source.path}/sound.abook');
      },
    );
  }

  test('EPUB spine, illustration, navigation, inline formatting and duplicate identity', () async {
    final b = await importStandalone(library, [BookInput.drop(epub.path)]);
    expect(b.format, BookFormat.ebook);
    expect(b.title, 'Seasons');
    expect(b.author, 'April');
    expect(b.blocks.length, 4);
    expect(b.blocks[1].chapter, 'Dawn');
    expect(b.blocks[1].text, 'The first morning. 🌏');
    expect(b.blocks[1].runs[1].italic, isTrue);
    expect(b.blocks.last.chapter, 'Dusk');
    expect(b.blocks.last.text, 'Another day.');
    expect(b.blocks.last.runs.first.monospace, isTrue);
    expect(b.blocks.last.runs.last.strike, isTrue);
    expect(b.blocks.last.runs.last.underline, isTrue);
    expect(b.blocks.last.runs.last.bold, isTrue);
    expect(
      await File(b.resolve(b.blocks.first.image!)).readAsString(),
      'illustration',
    );
    final again = await importStandalone(library, [BookInput.drop(epub.path)]);
    expect(again.id, b.id);
    expect(await library.books(), hasLength(1));
  });
  test('Recordings remain independent and ordered, playback position survives restart', () async {
    expect(naturalFileOrder('Part 2', 'Part 10'), isNegative);
    final b = await audio();
    expect(b.format, BookFormat.audiobook);
    expect(b.tracks.map((t) => t.title), ['Track 2', 'Track 10']);
    expect(b.tracks.first.durationMs, closeTo(3000, 100));
    await library.saveProgress(
      b,
      const ReadingProgress(track: 1, positionMs: 1300),
    );
    final again = BookLibrary(library.root);
    final pos = await again.progress((await again.books()).single);
    expect(pos.track, 1);
    expect(pos.positionMs, 1300);
  });
  test('Missing formats are rejected unless explicitly declared, bad input leaves no book', () async {
    expect(
      () => ReaderBook.fromJson({
        ...serverManifest(),
        'tracks': [],
        'cues': [],
      }, ''),
      throwsFormatException,
    );
    expect(
      () =>
          ReaderBook.fromJson({...serverManifest(), 'format': 'audiobook'}, ''),
      throwsFormatException,
    );
    await epub.writeAsString('not a book');
    await expectLater(
      importStandalone(library, [BookInput.drop(epub.path)]),
      throwsFormatException,
    );
    expect(await library.books(), isEmpty);
  });
  test('VPS serves standalone books to capable readers and keeps the legacy catalog playable', () async {
    await serverPackage(source);
    final b = await importStandalone(library, [BookInput.drop(epub.path)]);
    final exported = File('${tmp.path}/text.abook');
    await exportStandalone(b, exported);
    final a = await audio();
    final server = await LibraryServer.start(
      LibraryServerOptions(
        libraryDirectory: source,
        configurationDirectory: Directory('${tmp.path}/cfg'),
        syncProgress: true,
        allowUploads: true,
        port: 0,
      ),
    );
    addTearDown(server.stop);
    final other = BookLibrary(
      await Directory('${tmp.path}/second/books').create(recursive: true),
      freeSpaceProvider: () async => 1 << 34,
    );
    final client = await RemoteLibrary.open(other);
    addTearDown(client.close);
    final s = await client.pair(
      name: 'second',
      baseUrl: 'http://127.0.0.1:${server.port}',
      code: server.generatePairingCode().code,
      allowHttp: true,
    );
    final http = serverTestClient();
    addTearDown(() => http.close(force: true));
    final legacy = await wire(http, server.port, '/v1/books', token: s.token);
    expect(legacy.json['books'], hasLength(1));
    await client.refresh(s);
    expect(await client.uploadBook(s, exported), isTrue);
    final records = await client.refresh(s);
    expect(records, hasLength(3));
    final ebook = records.singleWhere((r) => r.id == b.id),
        recording = records.singleWhere((r) => r.id == a.id);
    expect(ebook.format, BookFormat.ebook);
    expect(recording.format, BookFormat.audiobook);
    final edition = await client.indexBook(s, ebook);
    final notes = await PassageStore.open(other, edition, (
      server: s,
      entry: ebook,
    ));
    await notes.save(notes.page(1, 4)!);
    await notes.sync();
    expect(notes.status, PassageStatus.connected);
    await notes.close();
    final desktop = await RemoteLibrary.open(library);
    addTearDown(desktop.close);
    final pc = await desktop.pair(
      name: 'PC',
      baseUrl: 'http://127.0.0.1:${server.port}',
      code: server.generatePairingCode().code,
      allowHttp: true,
    );
    await desktop.refresh(pc);
    final restored = await PassageStore.open(library, b, (
      server: pc,
      entry: ebook,
    ));
    await restored.sync();
    expect(restored.entries.single.value.start, 4);
    await restored.close();
    final streamed = await client.openBook(s, recording);
    expect(streamed.mediaUris.length, 2);
    final sync = (await ReadingSync.find(other, streamed))!;
    await sync.resolve(const ReadingProgress(), (a, b) async => true);
    const next = ReadingProgress(track: 1, positionMs: 1100);
    await other.saveProgress(streamed, next);
    sync.schedule(next);
    await sync.flush();
    await client.releasePlayback(streamed);
    final tab = UnifiedShelf(other), desk = UnifiedShelf(library);
    await tab.refresh(client, [], () {});
    final reading = tab.items.singleWhere((e) => e.id == b.id);
    const place = TextPlace(1, 4, percent: 21);
    await tab.saveTextPlace(reading, place, null);
    await tab.refresh(client, [], () {});
    expect(tab.offline, isFalse);
    await desk.refresh(desktop, await library.books(), () {});
    expect(desk.offline, isFalse);
    expect(desk.items.singleWhere((i) => i.id == b.id).plan.textPlace, place);
    expect(
      desk.items.singleWhere((i) => i.id == a.id).progress.positionMs,
      1100,
    );
    await client.setKeepEbooks(true);
    await client.prepareReading();
    expect(client.hasEbook(s, ebook), isTrue);
    expect(client.hasEbook(s, recording), isFalse);
    await server.stop();
    expect((await client.openBook(s, ebook)).blocks.last.text, 'Another day.');
  });
}
