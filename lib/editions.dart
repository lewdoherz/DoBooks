import 'book.dart';
import 'book_details.dart';
import 'book_names.dart';
import 'chapters.dart';
import 'pagination.dart';
import 'reading_plan.dart';
import 'reading_sync.dart';
import 'remote_media.dart';
import 'unified_shelf.dart';

extension Edition on ShelfItem {
  String? get group => details.editionGroup;
  bool related(ShelfItem other) => group != null && group == other.group;
  bool get canLink =>
      !ambiguous &&
      !differentEdition &&
      !detailsError &&
      detailsConflict == null &&
      (source == null || canSync);
  String get editionInfo => [
    format.label,
    if (local?.alignment['engine'] == 'corrected') 'Corrected timing',
    location,
    if (details.narrator.isNotEmpty) details.narrator,
  ].join('  ·  ');
}

/// The catalog owns each edition separately. Only the unfiltered shelf folds
/// linked titles together. Filters and bulk actions must see the real records.
class Editions {
  final UnifiedShelf shelf;
  Editions(this.shelf);

  List<ShelfItem> members(ShelfItem item) => [
    item,
    ...shelf.items.where((b) => b != item && item.related(b)),
  ];

  bool preferred(ShelfItem item) =>
      item.canLink && shelf.defaults.matches(item.group, item.detailsKey);

  Future<void> toggleDefault(ShelfItem item) async {
    _check(item);
    final group = item.group;
    final key = item.detailsKey;
    if (group == null || key == null) {
      throw const FormatException('Link and verify this edition first.');
    }
    await shelf.defaults.set(group, preferred(item) ? null : key);
  }

  List<ShelfItem> fold(List<ShelfItem> books, String? selected) {
    final keep = <String, ShelfItem>{};
    for (final b in books) {
      final group = b.group;
      if (group == null) continue;
      final was = keep[group];
      if (was == null ||
          b.key == selected ||
          (was.key != selected &&
              (preferred(b) || (!preferred(was) && b.key == shelf.recent)))) {
        keep[group] = b;
      }
    }
    final seen = <String>{};
    return [
      for (final b in books)
        if (b.group == null) b else if (seen.add(b.group!)) keep[b.group]!,
    ];
  }

  static bool suggested(ShelfItem a, ShelfItem b) {
    final title = catalogName(a.title);
    if (title.isEmpty || title == 'untitled' || title == 'unknown') {
      return false;
    }
    if (title != catalogName(b.title)) {
      final key = editionFamily(a.title, a.author);
      return key != null && key == editionFamily(b.title, b.author);
    }
    final author = catalogName(a.author), other = catalogName(b.author);
    return author == other || author.isEmpty || other.isEmpty;
  }

  void _check(ShelfItem item) {
    if (!shelf.items.contains(item) || !item.canLink) {
      throw const FormatException(
        'Review the edition and any changes in Details first.',
      );
    }
  }

  Future<void> link(ShelfItem a, ShelfItem b) async {
    _check(a);
    _check(b);
    if (a.id == b.id || a.group != null && b.group != null) {
      throw const FormatException('Choose a separate, unlinked edition.');
    }
    final group = a.group ?? b.group ?? remoteNonce();
    final before = a.record;
    if (a.group == null) await shelf.saveDetails(a, a.details.linked(group));
    try {
      if (b.group == null) await shelf.saveDetails(b, b.details.linked(group));
    } catch (_) {
      if (before.value.editionGroup == null) {
        await shelf.saveDetails(a, before.value);
      }
      rethrow;
    }
  }

  // Remove one membership only. Another device can still have more editions
  // in this group, even when just one other book is installed here.
  Future<void> unlink(ShelfItem item) async {
    _check(item);
    final clear = preferred(item), group = item.group;
    await shelf.saveDetails(item, item.details.linked(null));
    if (clear) await shelf.defaults.set(group!, null);
  }

  Future<void> fill(EditionSuggestions edits, Set<String> selected) async {
    _check(edits.from);
    _check(edits.to);
    if (!edits.from.related(edits.to) ||
        edits.from == edits.to ||
        edits.from.details != edits.original ||
        edits.to.details != edits.before) {
      throw const FormatException('Review the linked details again.');
    }
    await shelf.saveDetails(edits.to, edits.filled(selected));
  }

  Future<ReaderBook> _load(ShelfItem item) async =>
      item.local ??
      await item.remote!.indexBook(item.source!.server, item.source!.entry);

  void _ready(ShelfItem from, ShelfItem to, bool text) {
    _check(from);
    _check(to);
    if (!from.related(to) || from.id == to.id) {
      throw const FormatException('Link these editions first.');
    }
    for (final item in [from, to]) {
      if (text
          ? !item.canPlan || item.planRecord.conflict != null
          : item.status == SyncState.conflict) {
        throw const FormatException(
          'Review the position conflict on the shelf first.',
        );
      }
    }
  }

  Future<PlaceCopy> preview(
    ShelfItem from,
    ShelfItem to, {
    required bool text,
  }) async {
    _ready(from, to, text);
    final source = await _load(from), target = await _load(to);
    final copy = PlaceCopy(from, to, target);
    if (text) {
      copy.reading = matchText(source, target, from.plan.textPlace);
    } else {
      copy.listening = matchAudio(
        source,
        target,
        from.progress,
        to.progress.speed,
      );
    }
    return copy;
  }

  Future<void> apply(PlaceCopy copy) async {
    final from = copy.from, to = copy.to;
    _ready(from, to, copy.reading != null);
    const stale = FormatException(
      'The position changed. Preview the copy again.',
    );
    if (copy.reading != null) {
      if (from.plan.textPlace != copy.sourceText ||
          to.plan.textPlace != copy.targetText) {
        throw stale;
      }
      await shelf.changePlan(to, (p) {
        if (p.textPlace != copy.targetText) throw stale;
        return p.atText(copy.reading);
      });
      return;
    }
    final next = copy.listening!;
    if (from.progress != copy.sourceAudio || to.progress != copy.targetAudio) {
      throw stale;
    }
    var saved = await shelf.library.savedPosition(to.id);
    PositionSync? sync;
    if (to.canSync) {
      sync = PositionSync(shelf.library, to.source!, copy.target.tracks);
      saved = await sync.resolve(saved, null);
      await sync.flush();
      to.status = sync.status.value;
      if (to.status != SyncState.synced) {
        throw const FormatException(
          'Sync the destination recording before copying.',
        );
      }
    }
    to.progress = saved;
    if (saved.track != copy.targetAudio.track ||
        saved.positionMs != copy.targetAudio.positionMs ||
        saved.speed != copy.targetAudio.speed) {
      throw stale;
    }
    await shelf.library.savePosition(to.id, next);
    to.progress = next;
    if (sync != null) {
      sync.schedule(next);
      await sync.flush();
      to.status = sync.status.value;
    }
  }
}

class PlaceCopy {
  final ShelfItem from, to;
  final ReaderBook target;
  final TextPlace? sourceText, targetText;
  final ReadingProgress sourceAudio, targetAudio;
  TextPlace? reading;
  ReadingProgress? listening;
  PlaceCopy(this.from, this.to, this.target)
    : sourceText = from.plan.textPlace,
      targetText = to.plan.textPlace,
      sourceAudio = from.progress,
      targetAudio = to.progress;
}

/// Match the actual paragraph and preserve the UTF-16 location. Repeated
/// passages require matching context. Never interpolate between translations.
TextPlace matchText(ReaderBook source, ReaderBook target, TextPlace? place) {
  const mismatch = FormatException(
    'No unique matching passage. Open the other edition and find the passage manually.',
  );
  if (place == null || place.block >= source.blocks.length) throw mismatch;
  final original = source.blocks[place.block].text;
  if (original.trim().isEmpty || place.offset > original.length) throw mismatch;
  final spaces = RegExp(r'\s+');
  String clean(String s) => s.trim().replaceAll(spaces, ' ');
  final value = clean(original);
  var hits = [
    for (final (i, b) in target.blocks.indexed)
      if (clean(b.text) == value) i,
  ];
  if (hits.length > 1) {
    hits = hits.where((i) {
      for (final step in [-1, 1]) {
        final s = place.block + step, t = i + step;
        if (s < 0 ||
            s >= source.blocks.length ||
            t < 0 ||
            t >= target.blocks.length) {
          continue;
        }
        final neighbor = clean(source.blocks[s].text);
        if (neighbor.isNotEmpty && neighbor == clean(target.blocks[t].text)) {
          return true;
        }
      }
      return false;
    }).toList();
  }
  if (hits.length != 1) throw mismatch;
  final text = target.blocks[hits.single].text;
  var offset = place.offset;
  if (text != original) {
    final chars = RegExp(r'\S');
    final count = chars.allMatches(original.substring(0, offset)).length;
    offset =
        chars.allMatches(text).skip(count).firstOrNull?.start ?? text.length;
  }
  if (offset > 0 &&
      offset < text.length &&
      (text.codeUnitAt(offset) & 0xfc00) == 0xdc00) {
    offset--;
  }
  return TextLocations(target, ChapterIndex(target)).at(hits.single, offset);
}

ReadingProgress matchAudio(
  ReaderBook a,
  ReaderBook b,
  ReadingProgress place,
  double speed,
) {
  const mismatch = FormatException(
    'The recording lengths or track order differ. Choose the listening position manually.',
  );
  if (place.track >= a.tracks.length ||
      a.tracks.length != b.tracks.length ||
      place.positionMs > a.tracks[place.track].durationMs) {
    throw mismatch;
  }
  for (var i = 0; i < a.tracks.length; i++) {
    final x = a.tracks[i], y = b.tracks[i];
    if (x.durationMs <= 0 ||
        y.durationMs <= 0 ||
        (x.durationMs - y.durationMs).abs() > 1000 ||
        (a.tracks.length > 1 && catalogName(x.title) != catalogName(y.title))) {
      throw mismatch;
    }
  }
  return ReadingProgress(
    track: place.track,
    positionMs: place.positionMs.clamp(0, b.tracks[place.track].durationMs),
    speed: speed,
  );
}

String recordingPlace(ReadingProgress value) =>
    'Track ${value.track + 1} · ${Duration(milliseconds: value.positionMs).toString().split('.').first}';

/// Enrich a companion from known library data without disclosing a title to
/// an external service. Narrator and collection membership stay edition-specific.
class EditionSuggestions {
  final ShelfItem from, to;
  final BookDetails before, original;
  EditionSuggestions(this.from, this.to)
    : before = to.details,
      original = from.details;
  bool _unknown(String value) =>
      const {'', 'unknown', 'unknown author'}.contains(catalogName(value));
  Map<String, String> get fields => {
    if (before.author == null &&
        _unknown(to.author) &&
        !_unknown(from.author) &&
        from.author.length <= 512)
      'Author': from.author,
    if (before.series.isEmpty && original.series.isNotEmpty)
      'Series': original.seriesLabel,
    if (before.cover == null && original.cover != null)
      'Cover': 'Use this custom cover. The original stays in the book.',
  };
  BookDetails filled(Set<String> selected) {
    final keys = selected.intersection(fields.keys.toSet());
    return BookDetails(
      title: before.title,
      author: keys.contains('Author') ? from.author : before.author,
      series: keys.contains('Series') ? original.series : before.series,
      number: keys.contains('Series') ? original.number : before.number,
      cover: keys.contains('Cover') ? original.cover : before.cover,
      narrator: before.narrator,
      editionGroup: before.editionGroup,
      collections: before.collections,
      favorite: before.favorite,
    );
  }
}
