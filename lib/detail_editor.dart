import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import 'book_details.dart';
import 'bookshelf.dart';
import 'cover_import.dart';
import 'unified_shelf.dart';

List<String> shelfNames(Iterable<ShelfItem> books, {bool series = false}) {
  final names = <String, String>{};
  for (final item in books) {
    for (final name
        in series ? [item.details.series] : item.details.collections) {
      if (name.isNotEmpty) names.putIfAbsent(name.toLowerCase(), () => name);
    }
  }
  return names.values.toList()
    ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
}

class BookEditor extends StatefulWidget {
  const BookEditor({super.key, required this.book, required this.books});
  final ShelfItem book;
  final List<ShelfItem> books;
  @override
  State<BookEditor> createState() => _BookEditorState();
}

class _BookEditorState extends State<BookEditor> {
  ShelfItem get book => widget.book;
  final form = GlobalKey<FormState>();
  late final title = TextEditingController(text: book.title);
  late final author = TextEditingController(text: book.author);
  late final narrator = TextEditingController(text: book.details.narrator);
  late final series = TextEditingController(text: book.details.series);
  late final volume = TextEditingController(
    text:
        book.details.number?.toString().replaceFirst(RegExp(r'\.0$'), '') ?? '',
  );
  final newGroup = TextEditingController();
  late final groups = shelfNames(widget.books);
  late final selected = book.details.collections
      .map((g) => g.toLowerCase())
      .toSet();
  late bool favorite = book.details.favorite;
  late Uint8List? cover = book.details.cover;
  String? error;
  bool picking = false;
  @override
  void dispose() {
    for (final c in [title, author, narrator, series, volume, newGroup]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> pick() async {
    setState(() {
      picking = true;
      error = null;
    });
    try {
      final file = await FilePicker.pickFile(
        dialogTitle: 'Choose a cover',
        type: Platform.isAndroid ? FileType.image : FileType.custom,
        allowedExtensions: Platform.isAndroid
            ? null
            : ['png', 'jpg', 'jpeg', 'webp'],
      );
      if (file == null || !mounted) return;
      final bytes = await prepareCover(
        file.readAsByteStream().cast<List<int>>(),
      );
      if (mounted) cover = bytes;
    } on FormatException catch (e) {
      error = e.message;
    } catch (_) {
      error = 'Cannot open this image. Try a JPEG, PNG or WebP file.';
    } finally {
      if (mounted) setState(() => picking = false);
    }
  }

  bool add() {
    final name = newGroup.text.trim();
    if (name.isEmpty) return true;
    if (name.length > 64 ||
        selected.length >= 64 && !selected.contains(name.toLowerCase())) {
      setState(
        () => error = 'Use up to 64 collections and 64 characters per name.',
      );
      return false;
    }
    setState(() {
      if (!groups.any((g) => g.toLowerCase() == name.toLowerCase())) {
        groups.add(name);
      }
      selected.add(name.toLowerCase());
      newGroup.clear();
      error = null;
    });
    return true;
  }

  double? get number =>
      double.tryParse(volume.text.trim().replaceAll(',', '.'));
  void save() {
    if (!form.currentState!.validate() || !add()) return;
    try {
      final value = BookDetails(
        editionGroup: book.details.editionGroup,
        title: title.text.trim() == book.originalTitle
            ? null
            : title.text.trim(),
        author: author.text.trim() == book.originalAuthor
            ? null
            : author.text.trim(),
        narrator: narrator.text.trim(),
        series: series.text.trim(),
        number: number,
        collections: groups
            .where((g) => selected.contains(g.toLowerCase()))
            .toList(),
        favorite: favorite,
        cover: cover,
      );
      Navigator.pop(context, BookDetails.parse(value.toJson()));
    } on FormatException {
      setState(() => error = 'Check the names and lengths of your entries.');
    }
  }

  Widget field(
    TextEditingController c,
    String label,
    int limit, {
    Widget? suffix,
  }) => Padding(
    padding: const EdgeInsets.only(bottom: 14),
    child: TextFormField(
      controller: c,
      maxLength: limit,
      keyboardType: c == volume
          ? const TextInputType.numberWithOptions(decimal: true)
          : TextInputType.text,
      textInputAction: TextInputAction.next,
      decoration: InputDecoration(
        labelText: label,
        counterText: '',
        border: const OutlineInputBorder(),
        suffixIcon: suffix,
        errorMaxLines: 3,
      ),
      validator: (text) {
        if (c == title && title.text.trim().isEmpty) return 'Enter a title';
        if (c == series &&
            series.text.trim().isEmpty &&
            volume.text.trim().isNotEmpty) {
          return 'Enter a series';
        }
        if (c == volume &&
            volume.text.trim().isNotEmpty &&
            (number == null ||
                !number!.isFinite ||
                number! < 0 ||
                number! > 99999)) {
          return '0 to 99999';
        }
        return null;
      },
    ),
  );

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final names = shelfNames(widget.books, series: true);
    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 18),
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 540),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 12, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      'Edit book details',
                      style: theme.textTheme.titleLarge,
                    ),
                  ),
                  IconButton(
                    tooltip: favorite
                        ? 'Remove from favorites'
                        : 'Add to favorites',
                    onPressed: () => setState(() => favorite = !favorite),
                    icon: Icon(
                      favorite
                          ? Icons.star_rounded
                          : Icons.star_outline_rounded,
                      color: theme.colorScheme.primary,
                    ),
                  ),
                ],
              ),
            ),
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(20, 6, 20, 16),
                child: Form(
                  key: form,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          if (cover == null)
                            ShelfCover(book: book, original: true)
                          else
                            ClipRRect(
                              borderRadius: BorderRadius.circular(6),
                              child: Image.memory(
                                cover!,
                                width: 76,
                                height: 108,
                                fit: BoxFit.cover,
                                errorBuilder: (_, _, _) =>
                                    ShelfCover(book: book, original: true),
                              ),
                            ),
                          const SizedBox(width: 16),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                OutlinedButton(
                                  onPressed: picking ? null : pick,
                                  child: Text(
                                    picking ? 'Preparing…' : 'Choose cover',
                                  ),
                                ),
                                if (cover != null)
                                  TextButton(
                                    onPressed: picking
                                        ? null
                                        : () => setState(() => cover = null),
                                    child: const Text('Use original cover'),
                                  )
                                else
                                  Text(
                                    'JPEG, PNG or WebP',
                                    style: theme.textTheme.bodySmall,
                                  ),
                              ],
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 22),
                      field(title, 'Title', 512),
                      field(author, 'Author', 512),
                      field(narrator, 'Narrator', 256),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: field(
                              series,
                              'Series',
                              160,
                              suffix: names.isEmpty
                                  ? null
                                  : PopupMenuButton<String>(
                                      tooltip: 'Choose existing series',
                                      icon: const Icon(
                                        Icons.expand_more_rounded,
                                      ),
                                      onSelected: (s) => series.text = s,
                                      itemBuilder: (_) => [
                                        for (final s in names)
                                          PopupMenuItem(
                                            value: s,
                                            child: Text(
                                              s,
                                              maxLines: 2,
                                              overflow: TextOverflow.ellipsis,
                                            ),
                                          ),
                                      ],
                                    ),
                            ),
                          ),
                          const SizedBox(width: 10),
                          SizedBox(
                            width: 95,
                            child: field(volume, 'Volume', 12),
                          ),
                        ],
                      ),
                      Text('Collections', style: theme.textTheme.titleMedium),
                      if (groups.isNotEmpty)
                        Wrap(
                          spacing: 6,
                          children: [
                            for (final g in groups)
                              FilterChip(
                                showCheckmark: true,
                                selectedColor:
                                    theme.colorScheme.primaryContainer,
                                checkmarkColor:
                                    theme.colorScheme.onPrimaryContainer,
                                label: Text(g, overflow: TextOverflow.ellipsis),
                                selected: selected.contains(g.toLowerCase()),
                                onSelected: (yes) => setState(() {
                                  if (yes) {
                                    selected.add(g.toLowerCase());
                                  } else {
                                    selected.remove(g.toLowerCase());
                                  }
                                }),
                              ),
                          ],
                        ),
                      const SizedBox(height: 8),
                      TextField(
                        controller: newGroup,
                        maxLength: 64,
                        onSubmitted: (_) => add(),
                        decoration: InputDecoration(
                          labelText: 'New collection',
                          counterText: '',
                          border: const OutlineInputBorder(),
                          suffixIcon: IconButton(
                            tooltip: 'Add collection',
                            onPressed: add,
                            icon: const Icon(Icons.add_rounded),
                          ),
                        ),
                      ),
                      const SizedBox(height: 12),
                      Align(
                        alignment: Alignment.centerLeft,
                        child: TextButton(
                          onPressed: () {
                            title.text = book.originalTitle;
                            author.text = book.originalAuthor;
                            narrator.clear();
                            series.clear();
                            volume.clear();
                          },
                          child: const Text('Reset text to original'),
                        ),
                      ),
                      Text(
                        book.syncDetails
                            ? 'Changes sync with your online library.'
                            : book.canSync &&
                                  book.source!.entry.detailsVersion == null
                            ? 'Saved here until the library server supports these edits.'
                            : 'Saved on this device.',
                        style: theme.textTheme.bodySmall,
                      ),
                    ],
                  ),
                ),
              ),
            ),
            if (error != null)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                child: Text(
                  error!,
                  style: TextStyle(color: theme.colorScheme.error),
                ),
              ),
            const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 10, 18, 12),
              child: Wrap(
                alignment: WrapAlignment.end,
                spacing: 10,
                children: [
                  TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('Cancel'),
                  ),
                  FilledButton(
                    onPressed: picking ? null : save,
                    child: const Text('Save changes'),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

typedef CollectionChange = ({
  String? original,
  String? name,
  Set<ShelfItem> members,
});

class CollectionEditor extends StatefulWidget {
  const CollectionEditor({super.key, required this.books, this.name});
  final List<ShelfItem> books;
  final String? name;
  @override
  State<CollectionEditor> createState() => _CollectionEditorState();
}

class _CollectionEditorState extends State<CollectionEditor> {
  late final name = TextEditingController(text: widget.name);
  late final selected = {
    for (final book in widget.books)
      if (widget.name != null && book.details.contains(widget.name!)) book,
  };
  late final existing = shelfNames(widget.books);
  String? error;
  @override
  void dispose() {
    name.dispose();
    super.dispose();
  }

  void save() {
    final value = name.text.trim();
    final duplicate =
        value.toLowerCase() != widget.name?.toLowerCase() &&
        existing.any((g) => g.toLowerCase() == value.toLowerCase());
    if (value.isEmpty || duplicate || selected.isEmpty) {
      setState(
        () => error = value.isEmpty
            ? 'Give this collection a name'
            : duplicate
            ? 'This collection already exists'
            : 'Select at least one book',
      );
      return;
    }
    Navigator.pop<CollectionChange>(context, (
      original: widget.name,
      name: value,
      members: selected,
    ));
  }

  Future<void> remove() async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Remove collection?'),
        content: Text(
          'Remove “${widget.name}” from the shelf? All books will stay in your library.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (yes == true && mounted) {
      Navigator.pop<CollectionChange>(context, (
        original: widget.name,
        name: null,
        members: <ShelfItem>{},
      ));
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AlertDialog(
      insetPadding: const EdgeInsets.all(12),
      title: Text(widget.name == null ? 'New collection' : 'Edit collection'),
      content: SizedBox(
        width: 420,
        height: 430,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              controller: name,
              maxLength: 64,
              decoration: const InputDecoration(
                labelText: 'Collection name',
                counterText: '',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            Text(
              error ?? '${selected.length} selected',
              style: theme.textTheme.labelMedium?.copyWith(
                color: error == null
                    ? theme.colorScheme.primary
                    : theme.colorScheme.error,
              ),
            ),
            const SizedBox(height: 8),
            Expanded(
              child: ListView.builder(
                itemCount: widget.books.length,
                itemBuilder: (context, i) {
                  final book = widget.books[i];
                  return CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(
                      book.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    subtitle: Text(
                      [
                        book.author,
                        book.location,
                      ].where((s) => s.isNotEmpty).join(' · '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    value: selected.contains(book),
                    onChanged: (yes) => setState(() {
                      error = null;
                      if (yes == true) {
                        selected.add(book);
                      } else {
                        selected.remove(book);
                      }
                    }),
                  );
                },
              ),
            ),
          ],
        ),
      ),
      actions: [
        if (widget.name != null)
          IconButton(
            onPressed: remove,
            tooltip: 'Remove collection',
            icon: Icon(
              Icons.delete_outline_rounded,
              color: theme.colorScheme.error,
            ),
          ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(onPressed: save, child: const Text('Save')),
      ],
    );
  }
}

typedef GroupChoice = ({bool edit, String? name});

class ShelfGroups extends StatelessWidget {
  const ShelfGroups({super.key, required this.books, required this.series});
  final List<ShelfItem> books;
  final bool series;
  @override
  Widget build(BuildContext context) {
    final groups = shelfNames(books, series: series);
    final theme = Theme.of(context);
    void choose(String? name, {bool edit = false}) =>
        Navigator.pop<GroupChoice>(context, (edit: edit, name: name));
    final grouped = <String, List<ShelfItem>>{};
    for (final book in books) {
      for (final name
          in series ? [book.details.series] : book.details.collections) {
        (grouped[name.toLowerCase()] ??= []).add(book);
      }
    }
    return AlertDialog(
      insetPadding: const EdgeInsets.all(12),
      title: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(series ? 'Series' : 'Collections'),
          if (!series)
            TextButton.icon(
              onPressed: () => choose(null),
              icon: const Icon(Icons.auto_awesome_outlined),
              label: const Text('Smart collections'),
            ),
        ],
      ),
      content: groups.isEmpty
          ? Text(
              series
                  ? 'Edit a book and enter its series and volume. Books in each series appear in volume order.'
                  : 'Create a collection to keep related books together. A book can belong to several collections.',
            )
          : SizedBox(
              width: 420,
              height: (groups.length * 80.0).clamp(80, 420),
              child: ListView.builder(
                itemCount: groups.length,
                itemBuilder: (context, i) {
                  final name = groups[i],
                      members = grouped[name.toLowerCase()]!;
                  return ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: SizedBox(
                      width: 38,
                      height: 54,
                      child: FittedBox(child: ShelfCover(book: members.first)),
                    ),
                    title: Text(
                      name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    subtitle: Text(
                      '${members.length} ${members.length == 1 ? 'book' : 'books'}',
                      style: theme.textTheme.bodySmall,
                    ),
                    trailing: series
                        ? const Icon(Icons.chevron_right_rounded)
                        : IconButton(
                            tooltip: 'Edit collection',
                            onPressed: () => choose(name, edit: true),
                            icon: const Icon(Icons.edit_outlined, size: 20),
                          ),
                    onTap: () => choose(name),
                  );
                },
              ),
            ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Close'),
        ),
        if (!series)
          FilledButton(
            onPressed: () => choose(null, edit: true),
            child: const Text('New collection'),
          ),
      ],
    );
  }
}

Future<bool?> chooseDetails(BuildContext context, ShelfItem book) {
  Widget summary(String label, BookDetails value) => Padding(
    padding: const EdgeInsets.only(top: 16),
    child: Row(
      children: [
        SizedBox(
          width: 52,
          height: 74,
          child: value.cover == null
              ? FittedBox(child: ShelfCover(book: book, original: true))
              : Image.memory(
                  value.cover!,
                  fit: BoxFit.cover,
                  errorBuilder: (_, _, _) =>
                      const Icon(Icons.broken_image_outlined),
                ),
        ),
        const SizedBox(width: 14),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label, style: Theme.of(context).textTheme.labelLarge),
              Text(
                [
                  value.title ?? book.originalTitle,
                  value.author ?? book.originalAuthor,
                  value.narrator,
                  value.seriesLabel,
                  if (value.favorite) 'Favorite',
                  ...value.collections,
                ].where((s) => s.isNotEmpty).join(' · '),
              ),
            ],
          ),
        ),
      ],
    ),
  );
  return showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Choose book details'),
      scrollable: true,
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Both copies changed. Which details and cover should all devices use?',
          ),
          summary('This device', book.details),
          summary('Online library', book.detailsConflict!.value),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Later'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: const Text('Use online'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, true),
          child: const Text('Keep this device'),
        ),
      ],
    ),
  );
}
