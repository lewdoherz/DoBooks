import 'dart:io';

import 'book.dart';
import 'book_details.dart';
import 'book_names.dart';
import 'editions.dart';
import 'remote_library.dart';
import 'unified_shelf.dart';

/// A preparation is bound to two installed manifests. Nothing in either
/// source is moved, including notes and positions.
class LinkedPreparation {
  LinkedPreparation._(
    this.text,
    this.sound,
    this.group,
    this.textHash,
    this.audioHash,
  );
  final ShelfItem text, sound;
  final String group, textHash, audioHash;

  static bool available(ShelfItem b) =>
      b.canLink && b.local != null && !b.local!.isRemote;
  static Future<LinkedPreparation> select(
    ShelfItem text,
    ShelfItem sound,
  ) async {
    if (!text.related(sound) ||
        text.id == sound.id ||
        text.format != BookFormat.ebook ||
        sound.format != BookFormat.audiobook ||
        !available(text) ||
        !available(sound)) {
      throw const FormatException(
        'Download both linked editions in full and resolve any details conflicts.',
      );
    }
    final pair = LinkedPreparation._(
      text,
      sound,
      text.group!,
      await RemoteLibrary.manifestHash(text.local!),
      await RemoteLibrary.manifestHash(sound.local!),
    );
    for (final path in pair.recordings) {
      if (!await File(path).exists()) {
        throw const FormatException(
          'A recording is missing. Download the full audiobook again.',
        );
      }
    }
    return pair;
  }

  String get ebook => text.local!.resolve('book.json');
  List<String> get recordings => [
    for (final track in sound.local!.tracks) sound.local!.resolve(track.path),
  ];
  String get author =>
      const {'', 'unknown', 'unknown author'}.contains(catalogName(text.author))
      ? sound.author
      : text.author;
  Map<String, dynamic> get request => {
    'audioManifest': sound.local!.resolve('book.json'),
    'textHash': textHash,
    'audioHash': audioHash,
    'title': text.title,
    'author': author,
  };
  String get filename {
    final name = String.fromCharCodes(
      text.title
          .replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), ' ')
          .runes
          .take(60),
    ).trim();
    return 'DoBooks - ${name.isEmpty ? "Synchronized" : name}';
  }

  Future<void> attach(UnifiedShelf shelf, ShelfItem result) async {
    final a = shelf.live(text), b = shelf.live(sound);
    if (a == null ||
        b == null ||
        a.group != group ||
        b.group != group ||
        !available(a) ||
        !available(b) ||
        result.format != BookFormat.paired ||
        !result.canLink ||
        result.group != null ||
        !result.details.same(const BookDetails()) ||
        await RemoteLibrary.manifestHash(a.local!) != textHash ||
        await RemoteLibrary.manifestHash(b.local!) != audioHash) {
      throw const FormatException(
        'The library changed. Link the new edition in Editions.',
      );
    }
    final series = a.details.series.isEmpty ? b.details : a.details;
    await shelf.saveDetails(
      result,
      BookDetails(
        editionGroup: group,
        narrator: b.details.narrator,
        series: series.series,
        number: series.number,
        cover: a.details.cover ?? b.details.cover,
      ),
    );
  }
}
