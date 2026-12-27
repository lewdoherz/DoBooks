import 'dart:convert';
import 'dart:typed_data';

/// Editable presentation data. No package IDs, media paths or credentials.
class BookDetails {
  static const maxBytes = 512 * 1024;
  static const maxCover = 320 * 1024;
  final String? title, author, editionGroup;
  final String narrator, series;
  final double? number;
  final bool favorite;
  final List<String> collections;
  final Uint8List? cover;
  const BookDetails({
    this.editionGroup,
    this.title,
    this.author,
    this.narrator = '',
    this.series = '',
    this.number,
    this.collections = const [],
    this.favorite = false,
    this.cover,
  });

  static String? label(Object? input, int limit, {bool empty = false}) {
    if (input == null) return null;
    if (input is! String ||
        (!empty && input.trim().isEmpty) ||
        input.length > limit ||
        RegExp(r'[\x00-\x1F\x7F]').hasMatch(input)) {
      throw const FormatException('Invalid book details.');
    }
    return input.trim();
  }

  static bool validCover(Uint8List bytes) {
    if (bytes.length < 33 || bytes.length > maxCover) return false;
    final data = ByteData.sublistView(bytes);
    return data.getUint32(0) == 0x89504e47 &&
        data.getUint32(4) == 0x0d0a1a0a &&
        data.getUint32(8) == 13 &&
        data.getUint32(12) == 0x49484452 &&
        data.getUint32(16) > 0 &&
        data.getUint32(16) <= 480 &&
        data.getUint32(20) > 0 &&
        data.getUint32(20) <= 720;
  }

  factory BookDetails.parse(Object? value) {
    const invalid = FormatException('Invalid book details.');
    if (value is! Map<String, dynamic>) throw invalid;
    final group = value['editionGroup'];
    if (group != null &&
        (group is! String ||
            group.length != 43 ||
            !RegExp(r'^[A-Za-z0-9_-]{43}$').hasMatch(group))) {
      throw invalid;
    }
    final series = label(value['series'], 160, empty: true) ?? '';
    final number = value['number'];
    if (number != null &&
        (number is! num ||
            !number.isFinite ||
            number < 0 ||
            number > 99999 ||
            series.isEmpty)) {
      throw invalid;
    }
    final favorite = value['favorite'] ?? false;
    final names = value['collections'] ?? [];
    if (favorite is! bool || names is! List || names.length > 64) throw invalid;
    final groups = <String, String>{};
    for (final raw in names) {
      final name = label(raw, 64);
      if (name == null) throw invalid;
      groups[name.toLowerCase()] = name;
    }
    final image = value['cover'];
    Uint8List? cover;
    if (image != null) {
      if (image is! String || image.length > maxBytes) throw invalid;
      cover = base64Decode(image);
      if (!validCover(cover)) throw invalid;
    }
    return BookDetails(
      editionGroup: group as String?,
      title: label(value['title'], 512),
      author: label(value['author'], 512, empty: true),
      narrator: label(value['narrator'], 256, empty: true) ?? '',
      series: series,
      number: (number as num?)?.toDouble(),
      collections: List.unmodifiable(groups.values),
      favorite: favorite,
      cover: cover,
    );
  }

  String get seriesLabel => number == null
      ? series
      : '$series · #${number == number!.truncateToDouble() ? number!.toInt() : number}';
  bool contains(String group) =>
      collections.any((n) => n.toLowerCase() == group.toLowerCase());
  BookDetails organize({bool? favorite, List<String>? collections}) =>
      _copy(editionGroup, favorite, collections);
  BookDetails linked(String? group) => _copy(group, null, null);
  BookDetails _copy(String? group, bool? favorite, List<String>? collections) =>
      BookDetails(
        editionGroup: group,
        title: title,
        author: author,
        narrator: narrator,
        series: series,
        number: number,
        favorite: favorite ?? this.favorite,
        collections: collections ?? this.collections,
        cover: cover,
      );
  Map<String, dynamic> toJson() => {
    if (editionGroup != null) 'editionGroup': editionGroup,
    if (title != null) 'title': title,
    if (author != null) 'author': author,
    if (narrator.isNotEmpty) 'narrator': narrator,
    if (series.isNotEmpty) 'series': series,
    if (number != null) 'number': number,
    if (favorite) 'favorite': true,
    if (collections.isNotEmpty) 'collections': collections,
    if (cover != null) 'cover': base64Encode(cover!),
  };
  bool same(BookDetails other) =>
      identical(this, other) || jsonEncode(this) == jsonEncode(other);
}

class EditionDetails {
  final int version;
  final BookDetails value;
  const EditionDetails(this.version, this.value);
  const EditionDetails.empty() : this(0, const BookDetails());
  factory EditionDetails.parse(Object? data) {
    if (data is! Map<String, dynamic>) {
      throw const FormatException('Invalid saved details.');
    }
    final n = data['version'];
    if (n is! int || n < 0 || n >= 0x1fffffffffffff) {
      throw const FormatException('Invalid details version.');
    }
    return EditionDetails(n, BookDetails.parse(data['value']));
  }
  Map<String, dynamic> toJson() => {
    'version': version,
    'value': value.toJson(),
  };
}
